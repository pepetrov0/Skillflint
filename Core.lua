-- Planning only: no game API, so test.lua can run it.
-- The search changes one state in place and undoes it, so trying options makes no garbage.
-- recipe = { name, prof, out = itemID|nil, made = n, chance = 0..1, mats = { { id, count }, ... } }
local _, ns = ...

ns.CHANCE = { optimal = 1, medium = 0.75, easy = 0.25, trivial = 0 } -- orange, yellow, green, grey

local EMPTY = {}

-- Cost of getting n units. lots = flat { buyout, stack size, how many auctions, ... },
-- cheapest per unit first; vendor = unit price with unlimited supply, or nil.
-- Returns copper, the units actually received (stacks can't be split) and how many of those are the
-- vendor's, or nil if too few are for sale.
-- shortcut: greedy with a "one last stack" check, not an exact knapsack
function ns.Cost(lots, vendor, n)
	local best, got
	local spent, have = 0, 0
	for i = 1, lots and #lots or 0, 3 do
		local price, size, count = lots[i], lots[i + 1], lots[i + 2]
		if vendor and price / size >= vendor then break end
		if have < n then
			-- every stack that still leaves something missing
			local k = math.min(count, math.floor((n - have - 1) / size))
			if k > 0 then spent, have, count = spent + k * price, have + k * size, count - k end
			if count > 0 and size >= n - have then
				if not best or spent + price < best then best, got = spent + price, have + size end
				-- a stack bigger than what is needed is only ever the last one
				if size == n - have then spent, have = spent + price, have + size end
			end
		end
	end
	local sold = 0
	if have >= n then
		if not best or spent < best then best, got = spent, have end
	elseif vendor then
		local cost = spent + (n - have) * vendor
		if not best or cost < best then best, got, sold = cost, n, n - have end
	end
	if not best then return end
	return best, got, sold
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

-- ctx = { makers = { [itemID] = { recipe, ... } }, cost = fn(id, n) -> copper|nil, have = fn(id) -> count,
--         value = fn(id) -> what selling one owned unit would fetch }
-- st = { used, took, buy, order = recipes in the order first planned, stepTimes = { [recipe] = n }, cost, value }
local function craft(ctx, st, r, times, seen)
	for _, m in ipairs(r.mats) do
		if not acquire(ctx, st, m[1], m[2] * times, seen) then return false end
	end
	local planned = st.stepTimes[r]
	if not planned then set(st.order, #st.order + 1, r) end
	set(st.stepTimes, r, (planned or 0) + times)
	return true
end

-- n new units, bought or crafted, whichever is cheaper
local function obtain(ctx, st, id, n, seen)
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
		seen[id] = true
		for _, r in ipairs(ctx.makers[id] or EMPTY) do
			local times = math.ceil(n / r.made)
			if craft(ctx, st, r, times, seen) and (not best or st.cost < best) then
				set(st.used, id, (st.used[id] or 0) - (times * r.made - n))
				best, saved = st.cost, keep(mark, saved)
			end
			undo(mark)
		end
		seen[id] = nil
	end
	if not best then return false end
	redo(saved)
	return true
end

local function takeOwned(ctx, st, id, n, owned, used, value, seen)
	set(st.used, id, used + owned)
	set(st.took, id, (st.took[id] or 0) + owned)
	set(st, "cost", st.cost + value)
	set(st, "value", st.value + value)
	return n == owned or obtain(ctx, st, id, n - owned, seen)
end

-- n units the cheapest way. Using an owned one gives up what it would sell for, so it competes
-- with getting a new one. Left-overs of earlier sub-crafts are free.
function acquire(ctx, st, id, n, seen)
	local used = st.used[id] or 0 -- negative: left over
	local spare = math.min(n, math.max(-used, 0))
	used, n = used + spare, n - spare
	set(st.used, id, used)
	if n == 0 then return true end

	local owned = math.min(n, math.max(ctx.have(id) - used, 0))
	if owned == 0 then return obtain(ctx, st, id, n, seen) end
	local value = owned * (ctx.value and ctx.value(id) or 0)
	if value <= 0 then return takeOwned(ctx, st, id, n, owned, used, value, seen) end
	local mark, mine, saved = top, nil, nil
	if takeOwned(ctx, st, id, n, owned, used, value, seen) then mine, saved = st.cost, keep(mark) end
	undo(mark)
	if obtain(ctx, st, id, n, seen) then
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

local function makers(subRecipes)
	local t = {}
	for _, r in ipairs(subRecipes) do
		if r.out then
			t[r.out] = t[r.out] or {}
			table.insert(t[r.out], r)
		end
	end
	return t
end

-- Every item whose price matters for leveling with `recipes`, nested ones included.
function ns.Items(recipes, subRecipes, out)
	local by = makers(subRecipes)
	out = out or {}
	local function add(r)
		for _, m in ipairs(r.mats) do
			local id = m[1]
			if not out[id] then
				out[id] = true
				for _, sub in ipairs(by[id] or {}) do add(sub) end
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

-- the recipes tried, four slots each: recipe, crafts, chance, cost per expected skill-up
local options, seen = {}, {}

-- The recipe with the lowest cost per expected skill-up, planned as one batch of crafts expected
-- to give `batch` skill-ups (so more crafts the lower the chance; fewer if `ups` or supply run out). Within 5% the surer recipe wins.
-- `current` (a recipe name) is kept unless the other one really is cheaper.
-- Returns { recipe, times, steps, buy, took = owned used, value = their sale value,
-- cost = gold to spend + value, perUp }.
function ns.Pick(recipes, subRecipes, batch, ups, cost, have, value, current)
	local ctx = { makers = makers(subRecipes), cost = cost, have = have, value = value }
	local st = { used = {}, took = {}, buy = {}, order = {}, stepTimes = {}, cost = 0, value = 0 }
	local count, min, kept = 0, nil, nil
	for _, r in ipairs(recipes) do
		if r.chance > 0 then
			if r.out then seen[r.out] = true end
			for k = math.ceil(math.min(batch, ups) / r.chance), 1, -1 do
				local ok = craft(ctx, st, r, k, seen)
				local per = st.cost / (k * r.chance)
				undo(0)
				if ok then
					options[count + 1], options[count + 2], options[count + 3], options[count + 4] = r, k, r.chance, per
					if r.name == current then kept = count + 1 end
					count = count + 4
					if not min or per < min then min = per end
					break
				end
			end
			if r.out then seen[r.out] = nil end
		end
	end
	local pick
	for i = 1, count, 4 do
		if options[i + 3] <= min * 1.05 and (not pick or options[i + 2] > options[pick + 2]) then pick = i end
	end
	if not pick then return end
	if kept and options[kept + 3] <= options[pick + 3] then pick = kept end
	local recipe, times, per = options[pick], options[pick + 1], options[pick + 3]
	if recipe.out then seen[recipe.out] = true end
	craft(ctx, st, recipe, times, seen) -- again, this time to stay
	if recipe.out then seen[recipe.out] = nil end
	forget()
	for i = #options, 1, -1 do options[i] = nil end
	st.recipe, st.times, st.perUp = recipe, times, per
	st.steps = ordered(st.order, st.stepTimes)
	st.used, st.order, st.stepTimes = nil, nil, nil
	return st
end
