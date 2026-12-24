-- Planning only: no game API, so test.lua can run it.
-- The search changes one state in place and undoes it, so trying options makes no garbage.
-- recipe = { name, prof, out = itemID|nil, made = n, chance = 0..1, mats = { { id, count }, ... },
--            once = its cooldown|nil: a plan makes one craft per cooldown }
local _, ns = ...

ns.CHANCE = { optimal = 1, medium = 0.75, easy = 0.25, trivial = 0 } -- orange, yellow, green, grey

-- Recipes with a cooldown, by spell ID, from the 3.3.5 client's Spell.dbc. The same value means a
-- shared cooldown. The game only tells while one is running.
ns.ONCE = {
	[28027] = "sphere", [28028] = "sphere", -- Prismatic, Void
	[47280] = 47280, -- Brilliant Glass
	[56005] = 56005, -- Glacial Bag
	[60893] = 60893, -- Northrend Alchemy Research
	[61177] = 61177, -- Northrend Inscription Research
	[61288] = 61288, -- Minor Inscription Research
	[62242] = 62242, -- Icy Prism
}
for _, id in ipairs({ 11479, 11480, 17559, 17560, 17561, 17562, 17563, 17564, 17565, 17566,
	28566, 28567, 28568, 28569, 28580, 28581, 28582, 28583, 28584, 28585,
	53771, 53773, 53774, 53775, 53776, 53777, 53779, 53780, 53781, 53782, 53783, 53784, 54020,
	66658, 66659, 66660, 66662, 66663, 66664 }) do
	ns.ONCE[id] = "transmute"
end

-- What common reagents cost at vendors with unlimited supply, copper per unit, from a 3.3.5 server
-- database. Opening a vendor replaces them with its own prices.
ns.VENDOR = {
	[2320] = 10, [2321] = 100, [4291] = 500, [8343] = 2000, [14341] = 5000, [38426] = 30000, -- threads
	[2604] = 50, [2605] = 100, [6260] = 50, [4340] = 350, [4341] = 500, [4342] = 2500, -- dyes
	[2325] = 1000, [6261] = 1000, [10290] = 2500, [2324] = 25, -- dyes, bleach
	[2880] = 100, [3466] = 2000, [18567] = 150000, [3857] = 500, -- fluxes, coal
	[3371] = 4, [3372] = 40, [8925] = 500, [18256] = 4000, [40411] = 10000, -- vials
	[10648] = 125, [39354] = 15, [39501] = 1250, [39502] = 5000, -- parchments
	[4399] = 200, [4400] = 2000, [40533] = 50000, [39684] = 9000, [10647] = 2000, -- engineering
	[6530] = 100, [2901] = 81, [7005] = 82, [5956] = 18, -- nightcrawlers, mining pick, skinning knife, hammer (engineering)
	[4289] = 50, [4470] = 38, [11291] = 4500, [6217] = 124, -- salt, woods, copper rod
	[2678] = 2, [30817] = 5, [159] = 5, [1179] = 25, -- spices, flour, water, milk
	[2593] = 150, [2594] = 1500, [2595] = 2000, [2596] = 120, -- drinks
}

local EMPTY = {}
local floor = math.floor -- ns.Cost is most of the planning time

-- Cost of getting n units. lots = flat { buyout, stack size, how many auctions, ... },
-- cheapest per unit first; vendor = unit price with unlimited supply, or nil.
-- Returns copper (stacks can't be split, so it may pay for more than n) and how many units are the
-- vendor's; copper is nil if too few are for sale.
-- shortcut: greedy with a "one last stack" check, not an exact knapsack
function ns.Cost(lots, vendor, n)
	local best
	local spent, sold = 0, 0
	for i = 1, lots and #lots or 0, 3 do
		local price, size, count = lots[i], lots[i + 1], lots[i + 2]
		local each = price / size
		-- the rest is dearer still: the vendor, or the best so far, can't be beaten
		if vendor and each >= vendor or best and spent + n * each >= best then break end
		if size * count <= n - 1 then -- all of them, and something is still missing
			spent, n = spent + count * price, n - count * size
		else
			local k = floor((n - 1) / size) -- every stack that still leaves something missing
			if k > 0 then spent, n = spent + k * price, n - k * size end -- below 0 when n is a fraction
			-- a stack bigger than what is needed is only ever the last one
			if size >= n then
				if not best or spent + price < best then best = spent + price end
				if size == n then return best, 0 end
			end
		end
	end
	if vendor then
		local cost = spent + n * vendor
		if not best or cost < best then best, sold = cost, n end
	end
	return best, sold
end

-- Undo journal: every change to the planning state goes through set().
local jt, jk, jv, top = {}, {}, {}, 0

local function set(t, k, v)
	top = top + 1
	jt[top], jk[top], jv[top] = t, k, t[k]
	t[k] = v
end

local function undo(mark)
	for i = top, mark + 1, -1 do
		jt[i][jk[i]] = jv[i]
		jt[i], jk[i], jv[i] = nil, nil, nil
	end
	top = mark
end

local function forget()
	for i = 1, top do jt[i], jk[i], jv[i] = nil, nil, nil end
	top = 0
end

-- the best option tried so far, kept aside as the values it changed; reused between calls
local pool = {}

local function keep(mark, saved)
	saved = saved or table.remove(pool) or {}
	local n = 0
	for i = mark + 1, top do
		local t, k = jt[i], jk[i]
		saved[n + 1], saved[n + 2], saved[n + 3] = t, k, t[k]
		n = n + 3
	end
	saved.n = n
	return saved
end

local function redo(saved)
	for i = 1, saved.n, 3 do set(saved[i], saved[i + 1], saved[i + 2]) end
	for i = 1, saved.n do saved[i] = nil end
	pool[#pool + 1] = saved
end

local acquire
local seen = {} -- items being crafted right now: not crafted again for themselves

-- ctx = { makers = { [itemID] = { recipe, ... } }, cost = fn(id, n) -> copper|nil, have = fn(id) -> count,
--         value = fn(id) -> what selling one owned unit would fetch }
-- st = { used, took, buy, order = recipes in the order first planned, stepTimes = { [recipe] = n }, cost }
-- limit: give up once the plan costs this much
local function craft(ctx, st, r, times, limit)
	if r.once then
		if times > 1 or st.stepTimes[r.once] then return false end
		set(st.stepTimes, r.once, true)
	end
	local ok = true
	if r.out then seen[r.out] = true end
	for _, m in ipairs(r.mats) do
		ok = acquire(ctx, st, m[1], m[2] * times) and not (limit and st.cost >= limit)
		if not ok then break end
	end
	if r.out then seen[r.out] = nil end
	if not ok then return false end
	local planned = st.stepTimes[r]
	if not planned then set(st.order, #st.order + 1, r) end
	set(st.stepTimes, r, (planned or 0) + times)
	return true
end

-- n new units, bought or crafted, whichever is cheaper
local function obtain(ctx, st, id, n)
	local mark, best, saved = top, nil, nil
	-- priced together with what the plan already buys: the cheap auctions are gone by then
	local bought = st.buy[id] or 0
	local total = ctx.cost(id, bought + n)
	if total then
		set(st.buy, id, bought + n)
		set(st, "cost", st.cost + total - (bought > 0 and ctx.cost(id, bought) or 0))
		best, saved = st.cost, keep(mark)
		undo(mark)
	end
	if not seen[id] then
		for _, r in ipairs(ctx.makers[id] or EMPTY) do
			local times = math.ceil(n / r.made)
			if craft(ctx, st, r, times, best) and (not best or st.cost < best) then
				set(st.used, id, (st.used[id] or 0) - (times * r.made - n))
				best, saved = st.cost, keep(mark, saved)
			end
			undo(mark)
		end
	end
	if not best then return false end
	redo(saved)
	return true
end

local function takeOwned(ctx, st, id, n, owned, used, value)
	set(st.used, id, used + owned)
	set(st.took, id, (st.took[id] or 0) + owned)
	set(st, "cost", st.cost + value)
	return n == owned or obtain(ctx, st, id, n - owned)
end

-- n units the cheapest way. Using an owned one gives up what it would sell for, so it competes
-- with getting a new one. Left-overs of earlier sub-crafts are free.
function acquire(ctx, st, id, n)
	local used = st.used[id] or 0 -- negative: left over
	local spare = math.min(n, math.max(-used, 0))
	used, n = used + spare, n - spare
	set(st.used, id, used)
	if n == 0 then return true end

	local owned = math.min(n, math.max(ctx.have(id) - used, 0))
	if owned == 0 then return obtain(ctx, st, id, n) end
	local value = owned * (ctx.value and ctx.value(id) or 0)
	if value <= 0 then return takeOwned(ctx, st, id, n, owned, used, value) end
	local mark, mine, saved = top, nil, nil
	if takeOwned(ctx, st, id, n, owned, used, value) then mine, saved = st.cost, keep(mark) end
	undo(mark)
	if obtain(ctx, st, id, n) then
		if not mine or st.cost < mine then
			if saved then pool[#pool + 1] = saved end
			return true
		end
		undo(mark)
	end
	if not mine then return false end
	redo(saved)
	return true
end

-- { [itemID] = { recipe, ... } }
function ns.Makers(recipes)
	local t = {}
	for _, r in ipairs(recipes) do
		if r.out then
			t[r.out] = t[r.out] or {}
			table.insert(t[r.out], r)
		end
	end
	return t
end

-- Every item whose price matters for leveling with `recipes`, nested ones included.
function ns.Items(recipes, makers)
	local out = {}
	local function add(r)
		for _, m in ipairs(r.mats) do
			local id = m[1]
			if not out[id] then
				out[id] = true
				for _, sub in ipairs(makers[id] or EMPTY) do add(sub) end
			end
		end
	end
	for _, r in ipairs(recipes) do
		if r.chance > 0 then add(r) end
	end
	return out
end

-- makers of a material come before whatever uses it
local function ordered(order, times)
	local out, done = {}, {}
	local function emit(r)
		if done[r] then return end
		done[r] = true
		for _, m in ipairs(r.mats) do
			for _, other in ipairs(order) do
				if other.out == m[1] then emit(other) end
			end
		end
		out[#out + 1] = { recipe = r, times = times[r] }
	end
	for _, r in ipairs(order) do emit(r) end
	return out
end

-- a material that can't be had in such numbers, whatever the plan: cheaper to know than to find out
local function short(ctx, r, times)
	for _, m in ipairs(r.mats) do
		local id = m[1]
		if not ctx.makers[id] then
			local n = m[2] * times - ctx.have(id)
			if n > 0 and not ctx.cost(id, n) then return true end
		end
	end
end

-- the recipes tried, three slots each: recipe, crafts, cost per expected skill-up
local options = {}

-- The recipe with the lowest cost per expected skill-up, planned as one batch of crafts expected
-- to give `batch` skill-ups (so more crafts the lower the chance; fewer if `ups` or supply run
-- out). Within 5% the surer recipe wins.
-- `current` (a recipe name) is kept unless the other one really is cheaper.
-- Returns { recipe, times, steps, buy, took = owned used,
-- cost = gold to spend + what the owned ones would sell for, perUp }.
function ns.Pick(recipes, makers, batch, ups, cost, have, value, current)
	local ctx = { makers = makers, cost = cost, have = have, value = value }
	local st = { used = {}, took = {}, buy = {}, order = {}, stepTimes = {}, cost = 0 }
	local count, min, kept = 0, nil, nil
	for _, r in ipairs(recipes) do
		if r.chance > 0 then
			for k = math.ceil(math.min(batch, ups) / r.chance), 1, -1 do
				local ok = not short(ctx, r, k) and craft(ctx, st, r, k)
				local per = st.cost / (k * r.chance)
				undo(0)
				if ok then
					options[count + 1], options[count + 2], options[count + 3] = r, k, per
					if r.name == current then kept = count + 1 end
					count = count + 3
					if not min or per < min then min = per end
					break
				end
			end
		end
	end
	local pick
	for i = 1, count, 3 do
		if options[i + 2] <= min * 1.05 and (not pick or options[i].chance > options[pick].chance) then pick = i end
	end
	if not pick then return end
	if kept and options[kept + 2] <= options[pick + 2] then pick = kept end
	local recipe, times, per = options[pick], options[pick + 1], options[pick + 2]
	craft(ctx, st, recipe, times) -- again, this time to stay
	forget()
	for i = #options, 1, -1 do options[i] = nil end
	st.recipe, st.times, st.perUp = recipe, times, per
	st.steps = ordered(st.order, st.stepTimes)
	st.used, st.order, st.stepTimes = nil, nil, nil
	return st
end
