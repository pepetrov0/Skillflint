--[[ Skillflint - cheapest way to level a profession to 450, WotLK 3.3.5
     A panel beside the profession window says what to buy and craft next,
     using only recipes you know. Materials in your bags, bank and guild bank are
     worth what they would sell for; "Grab" lists what to take out of the bank and guild bank. Prices come from the auction house (only the
     items that matter are searched) and from vendors you have visited. They are
     kept until you log out or /reload, never saved.

     /sf mult 3   your server gives 3 skill points per skill-up (saved per realm)
     /sf scan   at the auction house, search all prices again and pick a new target
]]

local ADDON_NAME, ns = ...
local GOAL = 450
local STEP = 10 -- skill points per target

local db, char
-- this session only, by itemID: ah = auction lots (see ns.Cost), false if none; vendor = unit price
local ah, vendor = {}, {}
local guild -- [tab] = { [itemID] = count }, once the guild bank has been opened
local panel, text
local dirty
local active = {} -- [profession] = the locked target
local lastCraft
local announced = {} -- last price message per item, so an unchanged price is not repeated
local cache = {} -- [profession] = lists derived from the recipes; emptied when a recipe changes
local subRecipes -- likewise: every known recipe without a cooldown
local stale = true -- the profession window's recipes need reading again
local shown -- the text on the panel
local EMPTY = {}

local function LinkID(link) return link and tonumber(link:match("item:(%d+)")) end

local function Log(msg) DEFAULT_CHAT_FRAME:AddMessage("|cffd9a441Skillflint|r " .. msg) end

local function ItemName(id) return db.names[id] or GetItemInfo(id) or ("item " .. id) end

local function Cost(id, n) return ns.Cost(ah[id], vendor[id], n) end

local function Fresh(id)
	return vendor[id] or ah[id] ~= nil
end

local function Money(c) return GetCoinTextureString(math.floor(c + 0.5)) end

local function Bags(id) return GetItemCount(id) end
local function Bank(id) return GetItemCount(id, true) - GetItemCount(id) end
local function Guild(id)
	local n = 0
	for _, items in pairs(guild or EMPTY) do n = n + (items[id] or 0) end
	return n
end

-- what one unit would fetch: the cheapest buyout less the 5% auction cut, else the vendor's price
local function SellValue(id)
	local lot = ah[id] and ah[id][1]
	if lot then return lot / ah[id][2] * 0.95 end
	return select(11, GetItemInfo(id)) or 0
end
local function Have(id) return GetItemCount(id, true) + Guild(id) end

-- only tabs you may withdraw from count
-- shortcut: ignores the daily withdrawal limit beyond "none left"
local tabs, kinds = {}, {} -- reused: the guild bank changes often
local told, settled = {}, nil -- items arrive in batches: report once the counts stop changing
local function ReportGuildBank()
	if not settled or time() < settled then return end
	settled = nil
	for tab, found in pairs(kinds) do
		if found ~= (told[tab] or 0) then Log("guild bank tab " .. tab .. ": " .. found .. " kinds of items.") end
		told[tab] = found
	end
end

local function ReadGuildBank()
	guild = guild or {}
	for tab = 1, GetNumGuildBankTabs() do
		local _, _, viewable, _, _, left = GetGuildBankTabInfo(tab)
		if viewable and left ~= 0 then
			local items = tabs[tab] or {}
			tabs[tab], guild[tab] = items, items
			wipe(items)
			local found = 0
			for slot = 1, 98 do
				local id = LinkID(GetGuildBankItemLink(tab, slot))
				if id then
					local _, count = GetGuildBankItemInfo(tab, slot)
					if not items[id] then found = found + 1 end
					items[id] = (items[id] or 0) + count
				end
			end
			if found ~= (kinds[tab] or 0) then settled = time() + 2 end
			kinds[tab] = found
		else
			guild[tab], kinds[tab] = nil, nil
		end
	end
end

local function Usable(recipes, out)
	for _, r in pairs(recipes) do
		if not r.cooldown then out[#out + 1] = r end
	end
	return out
end

local function SubRecipes()
	if not subRecipes then
		subRecipes = {}
		for _, p in pairs(char) do Usable(p.recipes, subRecipes) end
	end
	return subRecipes
end

-- recipes = what p can level with, items = every price that matters for it
local function Lists(p)
	local l = cache[p]
	if not l then
		l = { recipes = Usable(p.recipes, {}), craftable = {} }
		l.items = ns.Items(l.recipes, SubRecipes())
		for _, r in ipairs(SubRecipes()) do
			if r.out then l.craftable[r.out] = true end
		end
		cache[p] = l
	end
	return l
end

---------------------------------------------------------------------------
-- Recipes
---------------------------------------------------------------------------
local ids, counts = {}, {} -- the reagents being read

local function SameMats(mats, n)
	if #mats ~= n then return false end
	for j = 1, n do
		if mats[j][1] ~= ids[j] or mats[j][2] ~= counts[j] then return false end
	end
	return true
end

local function ReadRecipes(p, prof)
	local cached = true -- false while the client still lacks item data
	-- merged, never replaced: the window's filters hide recipes
	for i = 1, GetNumTradeSkills() do
		local name, kind = GetTradeSkillInfo(i)
		if name and ns.CHANCE[kind] then
			local n, complete = GetTradeSkillNumReagents(i), true
			for j = 1, n do
				local matName, _, count = GetTradeSkillReagentInfo(i, j)
				local id = LinkID(GetTradeSkillReagentItemLink(i, j))
				if id and matName then
					db.names[id] = matName
					ids[j], counts[j] = id, count
				else
					complete, cached = false, false -- another update follows
				end
			end
			if complete then
				local link = GetTradeSkillItemLink(i)
				if not link then cached = false end
				local out = LinkID(link)
				local lo, hi = GetTradeSkillNumMade(i)
				local made = math.max(((lo or 1) + (hi or 1)) / 2, 1)
				-- shortcut: a cooldown is only visible while running, so a ready transmute
				-- can be suggested in bulk; needs a list of cooldown spells to fix
				local cd = GetTradeSkillCooldown(i)
				local cooldown = cd and cd > 0 or nil
				local chance = ns.CHANCE[kind]
				local r = p.recipes[name]
				if not r then Log("new " .. prof .. " recipe: " .. name) end
				-- anything that may open a cheaper way picks the target again
				if not r or (r.cooldown and not cooldown) then active = {} end
				-- colours only get worse, so they matter only to the target using that recipe,
				-- and never interrupt crafting (grey does, see Finished)
				if r and r.chance ~= chance then
					for other, t in pairs(active) do
						for _, m in ipairs(t.plan.mains) do
							if not t.crafting and m.recipe.name == name then active[other] = nil end
						end
					end
				end
				local sameMats = r and SameMats(r.mats, n)
				if not (sameMats and r.out == out and r.made == made and r.chance == chance and r.cooldown == cooldown) then
					wipe(cache)
					subRecipes = nil
					if not r then
						r = { name = name, prof = prof }
						p.recipes[name] = r
					end
					if not sameMats then
						r.mats = {}
						for j = 1, n do r.mats[j] = { ids[j], counts[j] } end
					end
					r.out, r.made, r.chance, r.cooldown = out, made, chance, cooldown
				end
			end
		end
	end
	return cached
end

local function ReadTradeSkill()
	if IsTradeSkillLinked() then return end
	local prof, rank, maxRank = GetTradeSkillLine()
	if not prof or prof == "UNKNOWN" or maxRank <= 1 then return end -- runeforging
	local p = char[prof]
	if not p then
		p = { recipes = {} }
		char[prof], stale = p, true
	end
	if p.max ~= maxRank then active = {} end
	p.rank, p.max = rank, maxRank
	if stale then
		stale = not ReadRecipes(p, prof)
	end
	return p, prof
end

---------------------------------------------------------------------------
-- Panel
---------------------------------------------------------------------------
local scan -- { queue, i, total, page, best, sent, waiting }

---------------------------------------------------------------------------
-- Target: locked until crafted, so buying and grabbing don't move the goal
---------------------------------------------------------------------------
-- What the remaining steps take from outside, sub-crafts counted (steps are makers first).
local need, leftover = {}, {}
local function Needs(steps)
	wipe(need)
	wipe(leftover)
	for _, s in ipairs(steps) do
		for _, m in ipairs(s.recipe.mats) do
			local id, n = m[1], m[2] * s.times
			local own = math.min(leftover[id] or 0, n)
			leftover[id] = (leftover[id] or 0) - own
			if n > own then need[id] = (need[id] or 0) + n - own end
		end
		local out = s.recipe.out
		if out then leftover[out] = (leftover[out] or 0) + math.floor(s.times * s.recipe.made) end
	end
	return need
end

local function CanCraft(r)
	for _, m in ipairs(r.mats) do
		if Bags(m[1]) < m[2] then return false end
	end
	return true
end

local function Step(t, name)
	for _, s in ipairs(t.plan.steps) do
		if s.recipe.name == name then return s end
	end
end

-- materials turned up that the plan neither had nor asked for: loot, mail, the guild bank
local function Gained(t)
	for id, limit in pairs(t.limit) do
		if Have(id) > limit or Guild(id) > t.guild[id] then
			-- only if it lasts: moving a stack can show it in two places for a moment
			t.gained = t.gained or time()
			if time() - t.gained >= 2 then return true end
			dirty = true
			return false
		end
	end
	t.gained = nil
	return false
end

-- done, or nothing left that the bags allow
local function Finished(p, t)
	local left = false
	for _, m in ipairs(t.plan.mains) do
		if Step(t, m.recipe.name).times > 0 then
			local now = p.recipes[m.recipe.name]
			if now and now.chance == 0 then return true end -- grey
			left = true
		end
	end
	if not left then return true end
	if not t.crafting then return p.rank >= t.goal end
	for _, s in ipairs(t.plan.steps) do
		if s.times > 0 and CanCraft(s.recipe) then return false end
	end
	if lastCraft and time() - lastCraft < 2 then -- the last craft may not be in the bags yet
		dirty = true
		return false
	end
	return true
end

local function NewTarget(p)
	local points = math.min(STEP, p.max - p.rank, GOAL - p.rank)
	local lists, subs = Lists(p), SubRecipes()
	local plan = ns.Best(lists.recipes, subs, points, Cost, Have, db.mult[GetRealmName()], SellValue)
	if not plan then return end
	local t = { plan = plan, goal = p.rank + plan.points, perPoint = plan.cost / plan.points, grab = {} }
	for id, n in pairs(plan.took) do
		t.grab[id] = { n = math.max(n - Bags(id), 0), stored = Bank(id) + Guild(id) }
	end
	-- the most of each material that following the plan can leave you owning
	t.limit, t.guild = {}, {}
	for id in pairs(lists.items) do
		local bought = plan.buy[id] and select(2, Cost(id, plan.buy[id])) or 0
		t.limit[id], t.guild[id] = Have(id) + bought, Guild(id)
	end
	for _, s in ipairs(plan.steps) do
		local out = s.recipe.out
		-- made is the average, so twice it covers a lucky craft
		if out and t.limit[out] then t.limit[out] = t.limit[out] + math.ceil(s.times * s.recipe.made * 2) end
	end
	return t
end

-- What the bags still lack, one section per place to get it from
local bank, guildBank = { title = "Grab from bank" }, { title = "Grab from guild bank" }
local auction, merchant = { title = "Buy on auction" }, { title = "Buy from vendor" }
local sections = { bank, guildBank, auction, merchant }

local function Line(section, n, id, rest)
	section[#section + 1] = "  " .. n .. "x " .. ItemName(id) .. (rest or "")
end

local function Buy(section, n, id, cost, note)
	if n == 0 then return end
	section.total = section.total + (cost or 0)
	Line(section, n, id, "  " .. (cost and Money(cost) or "not enough for sale") .. (note or ""))
end

local function Grab(section, n, id, stored)
	local take = math.min(n, stored)
	if take > 0 then Line(section, take, id) end
	return math.max(take, 0)
end

local function Shopping(t)
	for _, s in ipairs(sections) do
		for i = #s, 1, -1 do s[i] = nil end
	end
	auction.total, merchant.total = 0, 0
	for id, wanted in pairs(Needs(t.plan.steps)) do
		local missing = wanted - Bags(id)
		local g = t.grab[id]
		if missing > 0 and g then -- only as many as the plan takes from storage
			local n = math.min(missing, math.max(g.n - (g.stored - Bank(id) - Guild(id)), 0))
			local fromBank = Grab(bank, n, id, Bank(id))
			missing = missing - fromBank - Grab(guildBank, n - fromBank, id, Guild(id))
		end
		if missing > 0 then
			-- priced as the last ones of the planned amount: the cheap auctions are bought first
			local planned = math.max(t.plan.buy[id] or 0, missing)
			local cost, got, sold = Cost(id, planned)
			if cost and planned > missing then
				local before, _, soldBefore = Cost(id, planned - missing)
				cost, sold = cost - (before or 0), sold - (soldBefore or 0)
			end
			sold = math.max(math.min(sold or 0, missing), 0)
			local onAuction, paid = missing - sold, sold > 0 and sold * vendor[id] or 0
			local stacks = planned == missing and got and got - sold > onAuction and " (" .. got - sold .. " in stacks)"
			Buy(auction, onAuction, id, cost and cost - paid, stacks or nil)
			Buy(merchant, sold, id, paid)
		end
	end
	for _, s in ipairs(sections) do
		table.sort(s)
		if s.total and #s > 0 then s[#s + 1] = "Total: " .. Money(s.total) end
	end
	return sections
end

local out, unlisted, upNext, steps = {}, {}, {}, {} -- the panel text, reused

local function Add(s) out[#out + 1] = s end

local function Section(title, lines)
	if #lines == 0 then return end
	Add("\n|cffffd100" .. title .. ":|r")
	for _, line in ipairs(lines) do Add(line) end
end

local function Describe(p, prof)
	if p.rank >= p.max then
		return "Skill is capped at " .. p.max .. ".\nTrain the next rank at a profession trainer."
	end
	local lists = Lists(p)
	local missing = 0
	wipe(out)
	wipe(unlisted)
	for id in pairs(lists.items) do
		if not Fresh(id) then
			missing = missing + 1
		elseif not vendor[id] and not ah[id] and not lists.craftable[id] then
			unlisted[#unlisted + 1] = ItemName(id)
		end
	end

	local t = active[prof]
	if t and (Finished(p, t) or Gained(t)) then t = nil end
	if not t then
		active[prof] = nil
		if missing > 0 then
			return "|cffff8040" .. missing .. " prices are missing.|r\n\n"
				.. (scan and "Searching the auction house..." or "Visit the auction house; they are searched when you open it.")
		end
		t = NewTarget(p)
		active[prof] = t
	end

	if t then
		wipe(upNext)
		for _, m in ipairs(t.plan.mains) do
			local s = Step(t, m.recipe.name)
			if s.times > 0 then upNext[#upNext + 1] = s.times .. "x " .. m.recipe.name end
		end
		Add("|cffffd100Next:|r " .. table.concat(upNext, ", then ") .. " (to " .. t.goal .. ")")
		Add("about " .. Money(t.perPoint) .. " per skill point")

		if not t.crafting then
			Shopping(t)
			t.crafting = true
			for _, s in ipairs(sections) do
				if #s > 0 then t.crafting = false end
			end
		end
		if t.crafting then
			wipe(steps)
			for _, s in ipairs(t.plan.steps) do
				if s.times > 0 then
					local other = s.recipe.prof ~= prof and (" (" .. s.recipe.prof .. ")") or ""
					steps[#steps + 1] = "  " .. (#steps + 1) .. ". " .. s.times .. "x " .. s.recipe.name .. other
				end
			end
			Section("Craft, in order", steps)
		else
			for _, s in ipairs(sections) do Section(s.title, s) end
		end
	else
		Add("No known recipe can raise your skill with what can be bought.\nVisit your trainer for new recipes.")
	end
	if IsInGuild() and not guild then
		Add("\n|cff999999Open the guild bank to count its materials.|r")
	end
	if #unlisted > 0 and not (t and t.crafting) then
		table.sort(unlisted)
		Add("\n|cff999999Not on the auction house (if a vendor sells it, open that vendor once): "
			.. table.concat(unlisted, ", ") .. "|r")
	end
	return table.concat(out, "\n")
end

local function CreatePanel()
	panel = CreateFrame("Frame", "SkillflintPanel", TradeSkillFrame)
	local anchor = TradeSkillFrame.backdrop -- ElvUI's visible edge
	panel:SetWidth(270)
	panel:SetPoint("TOPLEFT", anchor or TradeSkillFrame, "TOPRIGHT", anchor and 2 or -32, anchor and 0 or -12)
	if panel.SetTemplate then
		panel:SetTemplate("Transparent")
	else
		panel:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 32, edgeSize = 16,
			insets = { left = 4, right = 4, top = 4, bottom = 4 },
		})
	end
	panel:EnableMouse(true)
	text = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	text:SetPoint("TOPLEFT", 12, -12)
	text:SetWidth(246)
	text:SetJustifyH("LEFT")
end

local function Refresh()
	if not TradeSkillFrame or not TradeSkillFrame:IsShown() then return end
	local p, prof = ReadTradeSkill()
	if not p or p.rank >= GOAL then
		if panel then panel:Hide() end
		return
	end
	if not panel then CreatePanel() end
	local s = "|cffd9a441Skillflint|r  " .. prof .. " " .. p.rank .. " / " .. GOAL .. "\n\n" .. Describe(p, prof)
	if s ~= shown then -- laying the text out again is the dear part
		shown = s
		text:SetText(s)
		panel:SetHeight(text:GetStringHeight() + 24)
	end
	panel:Show()
end

---------------------------------------------------------------------------
-- Auction house search
---------------------------------------------------------------------------
-- visit: the auction house was just opened, so what was searched before is searched again
local function StartScan(visit)
	if scan or not AuctionFrame or not AuctionFrame:IsShown() then return end
	local queue, queued
	for _, p in pairs(char) do
		if p.rank < GOAL then
			for id in pairs(Lists(p).items) do
				if (visit and not vendor[id]) or not Fresh(id) then
					queue, queued = queue or {}, queued or {}
					if not queued[id] then
						queued[id] = true
						queue[#queue + 1] = id
					end
				end
			end
		end
	end
	if not queue then return end
	scan = { queue = queue, i = 1, page = 0, lots = {} }
	Log("searching " .. #queue .. " prices, keep the auction house open...")
end

local function SendQuery()
	if scan.waiting and time() - scan.sent < 10 then return end -- resend if no answer
	if not CanSendAuctionQuery() then return end
	QueryAuctionItems(ItemName(scan.queue[scan.i]), nil, nil, 0, 0, 0, scan.page, nil, 0)
	scan.waiting, scan.sent = true, time()
end

-- scan.lots counts alike auctions under one number: buyout * KEY + stack size
local KEY = 1000
local function CheaperEach(a, b)
	local sa, sb = a % KEY, b % KEY
	return (a - sa) / KEY / sa < (b - sb) / KEY / sb
end

local function ReadResults()
	if not scan or not scan.waiting then return end
	local id = scan.queue[scan.i]
	local wanted = ItemName(id):lower()
	local count, total = GetNumAuctionItems("list")
	for i = 1, count do
		local name = GetAuctionItemInfo("list", i)
		-- a name without the search text means this is still an older result list
		if not name or not name:lower():find(wanted, 1, true) then return end
	end
	for i = 1, count do
		local _, _, stack, _, _, _, _, _, buyout = GetAuctionItemInfo("list", i)
		if buyout and buyout > 0 and LinkID(GetAuctionItemLink("list", i)) == id then -- bid-only is skipped
			local key = buyout * KEY + stack
			scan.lots[key] = (scan.lots[key] or 0) + 1
		end
	end
	-- shortcut: a late re-send of the previous page would be counted twice; compare pages if seen
	scan.waiting = false
	if (scan.page + 1) * 50 < total then
		scan.page = scan.page + 1
		return
	end
	local keys, lots, units = {}, {}, 0
	for key in pairs(scan.lots) do keys[#keys + 1] = key end
	table.sort(keys, CheaperEach)
	for i, key in ipairs(keys) do
		local size, n = key % KEY, scan.lots[key]
		lots[3 * i - 2], lots[3 * i - 1], lots[3 * i] = (key - size) / KEY, size, n
		units = units + size * n
	end
	ah[id] = lots[1] and lots or false
	local msg = ItemName(id) .. ": " .. (lots[1] and units .. " for sale, from " .. Money(lots[1] / lots[2]) .. " each"
		or "no buyouts on the auction house")
	if announced[id] ~= msg then
		announced[id] = msg
		Log(msg)
	end
	scan.i, scan.page = scan.i + 1, 0
	wipe(scan.lots)
	if scan.i > #scan.queue then
		scan, active = nil, {} -- new prices: pick the target again
		Log("prices updated.")
	end
	dirty = true
end

local function ReadMerchant()
	for i = 1, GetMerchantNumItems() do
		local _, _, price, quantity, available, _, extended = GetMerchantItemInfo(i)
		local link = GetMerchantItemLink(i)
		local id = LinkID(link)
		if id and price > 0 and available == -1 and not extended then
			if vendor[id] ~= price / quantity then
				vendor[id] = price / quantity
				active, dirty = {}, true
				Log("vendor sells " .. (GetMerchantItemInfo(i)) .. " for " .. Money(vendor[id]) .. " each.")
			end
		end
	end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local f = CreateFrame("Frame")
for _, e in ipairs({ "ADDON_LOADED", "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE",
	"BAG_UPDATE", "PLAYERBANKSLOTS_CHANGED", "UNIT_SPELLCAST_SUCCEEDED",
	"GUILDBANKFRAME_OPENED", "GUILDBANKBAGSLOTS_CHANGED", "MERCHANT_SHOW", "MERCHANT_UPDATE", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_ITEM_LIST_UPDATE" }) do
	f:RegisterEvent(e)
end

f:SetScript("OnEvent", function(_, event, arg1, arg2)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON_NAME then return end
		SkillflintDB = SkillflintDB or { names = {} }
		SkillflintDB.mult = SkillflintDB.mult or {} -- by realm
		SkillflintCharDB = SkillflintCharDB or {}
		db, char = SkillflintDB, SkillflintCharDB
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
		if arg1 ~= "player" then return end
		for _, t in pairs(active) do
			local s = Step(t, arg2)
			if s and s.times > 0 then
				s.times = s.times - 1
				lastCraft, dirty = time(), true
			end
		end
	elseif event == "GUILDBANKFRAME_OPENED" then
		for tab = 1, GetNumGuildBankTabs() do
			local _, _, viewable = GetGuildBankTabInfo(tab)
			if viewable then QueryGuildBankTab(tab) end
		end
	elseif event == "GUILDBANKBAGSLOTS_CHANGED" then
		ReadGuildBank()
		dirty = true
	elseif event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then -- update: late item data
		ReadMerchant()
	elseif event == "AUCTION_HOUSE_SHOW" then
		StartScan(true)
	elseif event == "AUCTION_HOUSE_CLOSED" then
		scan = nil
		dirty = true
	elseif event == "AUCTION_ITEM_LIST_UPDATE" then
		ReadResults()
	else
		if event == "TRADE_SKILL_SHOW" then ExpandTradeSkillSubClass(0) end -- collapsed headers hide recipes
		if event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_UPDATE" then stale = true end
		dirty = true
	end
end)

-- one refresh for a burst of events
local wait = 0
f:SetScript("OnUpdate", function(_, elapsed)
	wait = wait + elapsed
	if wait < 0.2 then return end
	wait = 0
	if scan then SendQuery() end
	ReportGuildBank()
	if dirty then
		dirty = false
		Refresh()
		StartScan() -- newly seen recipes while the auction house is open
	end
end)

SLASH_SKILLFLINT1, SLASH_SKILLFLINT2 = "/sf", "/skillflint"
SlashCmdList.SKILLFLINT = function(msg)
	local mult = tonumber(msg:match("^mult%s+(%d+)$"))
	if mult and mult >= 1 then
		db.mult[GetRealmName()] = mult
		active, dirty = {}, true
		Log(mult .. " skill points per skill-up on this realm.")
	elseif msg == "scan" then
		if AuctionFrame and AuctionFrame:IsShown() then
			scan, active, ah = nil, {}, {}
			dirty = true -- the refresh searches everything again
		else Log("open the auction house first.") end
	else
		Log("open a profession window. /sf mult <n> sets your server's skill rate, now "
			.. (db.mult[GetRealmName()] or 1) .. ". /sf scan at the auction house searches all prices again.")
	end
end
