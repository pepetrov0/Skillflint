--[[ Skillflint - cheapest way to level a profession to 450, WotLK 3.3.5
     A panel beside the profession window says what to buy and craft next,
     using only recipes you know: one recipe at a time, the cheapest per
     skill point. Shop for 10 orange, 14 yellow or 40 green crafts, then prepare
     the intermediate materials, then craft. Materials in your bags, bank and guild bank are
     worth what they would sell for; "Grab" lists what to take out of the bank and
     guild bank. Prices come from the auction house (only the items that matter
     are searched) and from vendors you have visited. Only the skill
     rate is saved: prices and recipes are kept until you log out or /reload.

     /sf mult 3   your server gives 3 skill points per skill-up (saved per realm)
     /sf scan   at the auction house, search all prices again
]]

local ADDON_NAME, ns = ...
local GOAL = 450
local BATCH = 10 -- expected skill-ups to shop for: 10 orange, 14 yellow, 40 green crafts

local MAX_AGE = 60 * 60 -- seconds before opening the auction house searches a price again

local db -- saved: { mult = { [realm] = n } }; everything else is this session only
local char = {} -- [profession] = { rank, max, recipes = { [name] = recipe } }, once its window was opened
local last -- the one opened last: the only one whose prices are searched
local names = {} -- [itemID] = name
-- by itemID: ah = auction lots (see ns.Cost), false if none; vendor = unit price
local ah, vendor = {}, {}
local searched = {} -- [itemID] = when ah[itemID] was read
local guild -- [tab] = { [itemID] = count }, once the guild bank has been opened
local panel, text
local dirty
local chosen = {} -- [profession] = the selected recipe's name, kept until another is cheaper
local crafting = {} -- [profession] = the recipe whose materials were all prepared, until they run out
local announced = {} -- last price message per item, so an unchanged price is not repeated
local cache = {} -- [profession] = lists derived from the recipes; emptied when a recipe changes
local subRecipes -- likewise: every known recipe without a cooldown
local stale = true -- the profession window's recipes need reading again
local shown -- the text on the panel
local scan -- the running search: { queue, i, page, lots, sent, waiting, last, same }
local switched -- another profession was opened: search its old prices too
local EMPTY = {}

local function LinkID(link) return link and tonumber(link:match("item:(%d+)")) end

local function Log(msg) DEFAULT_CHAT_FRAME:AddMessage("|cffd9a441Skillflint|r " .. msg) end

local function ItemName(id) return names[id] or GetItemInfo(id) or ("item " .. id) end

local function Mult() return db.mult[GetRealmName()] or 1 end -- skill points per skill-up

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
		l = { recipes = Usable(p.recipes, {}), craftable = ns.Makers(SubRecipes()) }
		l.items = ns.Items(l.recipes, SubRecipes())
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
					names[id] = matName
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
				local recipeLink = GetTradeSkillRecipeLink(i)
				local once = ns.ONCE[recipeLink and tonumber(recipeLink:match("enchant:(%d+)")) or 0]
				local cd = GetTradeSkillCooldown(i)
				local cooldown = cd and cd > 0 or nil
				local chance = ns.CHANCE[kind]
				local r = p.recipes[name]
				local sameMats = r and SameMats(r.mats, n)
				if not (sameMats and r.out == out and r.made == made and r.chance == chance and r.cooldown == cooldown and r.once == once) then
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
					r.out, r.made, r.chance, r.cooldown, r.once = out, made, chance, cooldown, once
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
	p.rank, p.max = rank, maxRank
	if p ~= last then last, scan, switched = p, nil, true end
	if stale then
		stale = not ReadRecipes(p, prof)
	end
	return p, prof
end

---------------------------------------------------------------------------
-- Plan: picked afresh on every refresh
---------------------------------------------------------------------------
-- What the steps take from outside, sub-crafts counted (steps are makers first).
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

local function NoBuy() end

-- returns what to shop for (a batch of the cheapest recipe) and, if the bags allow at least
-- one craft of it, what to craft now
local function Plan(p, prof)
	local ups = math.ceil((math.min(p.max, GOAL) - p.rank) / Mult())
	local plan = ns.Pick(Lists(p).recipes, SubRecipes(), BATCH, ups, Cost, Have, SellValue, chosen[prof])
	if not plan then return end
	chosen[prof] = plan.recipe.name
	return plan, ns.Pick({ plan.recipe }, SubRecipes(), BATCH, ups, NoBuy, Bags)
end

-- How many crafts of r the bags hold the materials for as they are, `most` at most
local function Ready(r, most)
	for _, m in ipairs(r.mats) do most = math.min(most, math.floor(Bags(m[1]) / m[2])) end
	return most
end

-- What the bags still lack, one section per place to get it from
local bank, guildBank = { title = "Grab from bank" }, { title = "Grab from guild bank" }
local auction, merchant = { title = "Buy on auction" }, { title = "Buy from vendor" }
local sections = { bank, guildBank, auction, merchant }

local function Line(section, n, id, rest)
	section[#section + 1] = "  " .. n .. "x " .. ItemName(id) .. (rest or "")
end

local function Buy(section, n, id, cost)
	if n == 0 then return end
	section.total = section.total + (cost or 0)
	Line(section, n, id, "  " .. (cost and Money(cost) or "not enough for sale"))
end

local function Grab(section, n, id, stored)
	local take = math.min(n, stored)
	if take > 0 then Line(section, take, id) end
	return take
end

local function Shopping(plan)
	for _, s in ipairs(sections) do
		for i = #s, 1, -1 do s[i] = nil end
	end
	auction.total, merchant.total = 0, 0
	for id, wanted in pairs(Needs(plan.steps)) do
		local missing = wanted - Bags(id)
		local n = math.max((plan.took[id] or 0) - Bags(id), 0) -- what the plan takes from storage
		if n > 0 then
			local fromBank = Grab(bank, n, id, Bank(id))
			missing = missing - fromBank - Grab(guildBank, n - fromBank, id, Guild(id))
		end
		if missing > 0 then
			local cost, sold = Cost(id, missing)
			sold = sold or 0
			local paid = sold > 0 and sold * vendor[id] or 0
			Buy(auction, missing - sold, id, cost and cost - paid)
			Buy(merchant, sold, id, paid)
		end
	end
	for _, s in ipairs(sections) do
		table.sort(s)
		if s.total and #s > 0 then s[#s + 1] = "Total: " .. Money(s.total) end
	end
	return sections
end

---------------------------------------------------------------------------
-- Panel
---------------------------------------------------------------------------
local out, unlisted, steps = {}, {}, {} -- the panel text, reused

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

	-- no selection on missing prices, or on old ones being searched again
	if missing > 0 then
		return "|cffff8040" .. missing .. " prices are missing.|r"
			.. (scan and "" or "\n\nVisit the auction house; they are searched when you open it.")
	end
	if scan then return end

	local plan, now = Plan(p, prof)
	if plan then
		Add("|cffffd100Next:|r " .. plan.recipe.name)
		Add("about " .. Money(plan.perUp / Mult()) .. " per skill point")
		-- once crafting has begun, left-over materials do not send you back to preparing
		local name, ready = plan.recipe.name, now and Ready(plan.recipe, now.times) or 0
		local craft = ready > 0 and (ready == now.times or crafting[prof] == name)
		crafting[prof] = craft and name or nil
		if craft then
			Add("\n|cffffd100Craft:|r\n  " .. ready .. "x " .. name)
		elseif now then
			wipe(steps)
			for i = 1, #now.steps - 1 do -- the last one is the recipe itself
				local s = now.steps[i]
				local other = s.recipe.prof ~= prof and (" (" .. s.recipe.prof .. ")") or ""
				steps[i] = "  " .. i .. ". " .. s.times .. "x " .. s.recipe.name .. other
			end
			Section("Prepare, in order", steps)
		else
			for _, s in ipairs(Shopping(plan)) do Section(s.title, s) end
		end
	else
		Add("No known recipe can raise your skill with what can be bought.\nVisit your trainer for new recipes.")
	end
	if IsInGuild() and not guild then
		Add("\n|cff999999Open the guild bank to count its materials.|r")
	end
	if #unlisted > 0 and not now then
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
	local s = "|cffd9a441Skillflint|r  " .. prof .. " " .. p.rank .. " / " .. GOAL
	local body = Describe(p, prof)
	if body then s = s .. "\n\n" .. body end
	if scan then s = s .. "\n\n|cffff8040Searching the auction house... " .. scan.i .. " / " .. #scan.queue .. "|r" end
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
-- visit: the auction house or another profession was just opened, so old prices are searched again too
local function StartScan(visit)
	if scan or not last or last.rank >= GOAL or not AuctionFrame or not AuctionFrame:IsShown() then return end
	local queue
	for id in pairs(Lists(last).items) do
		local old = visit and not vendor[id] and time() - (searched[id] or 0) >= MAX_AGE
		if old or not Fresh(id) then
			queue = queue or {}
			queue[#queue + 1] = id
		end
	end
	if not queue then return end
	scan = { queue = queue, i = 1, page = 0, lots = {} }
	dirty = true -- show the progress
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

-- The game sends a page again as seller names load, even after the next page was asked for.
-- A page that looks like the one before is believed only if it is still there after SAME seconds.
local SAME = 3
local rows = {}
local function ReadResults()
	if not scan or not scan.waiting then return end
	scan.same = false
	local id = scan.queue[scan.i]
	local wanted = ItemName(id):lower()
	local count, total = GetNumAuctionItems("list")
	for i = 1, count do
		local name, _, stack, _, _, _, _, _, buyout = GetAuctionItemInfo("list", i)
		-- a name without the search text means this is still an older result list
		if not name or not name:lower():find(wanted, 1, true) then return end
		rows[i] = name .. ":" .. stack .. ":" .. (buyout or 0)
	end
	local page = table.concat(rows, "\n", 1, count)
	if count > 0 and page == scan.last and time() - scan.sent < SAME then
		scan.same = true
		return
	end
	scan.last = page
	for i = 1, count do
		local _, _, stack, _, _, _, _, _, buyout = GetAuctionItemInfo("list", i)
		if buyout and buyout > 0 and LinkID(GetAuctionItemLink("list", i)) == id then -- bid-only is skipped
			local key = buyout * KEY + stack
			scan.lots[key] = (scan.lots[key] or 0) + 1
		end
	end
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
	ah[id], searched[id] = lots[1] and lots or false, time()
	local msg = ItemName(id) .. ": " .. (lots[1] and units .. " for sale, from " .. Money(lots[1] / lots[2]) .. " each"
		or "no buyouts on the auction house")
	if announced[id] ~= msg then
		announced[id] = msg
		Log(msg)
	end
	scan.i, scan.page = scan.i + 1, 0
	wipe(scan.lots)
	if scan.i > #scan.queue then
		scan = nil
		Log("prices updated.")
	end
	dirty = true
end

local function ReadMerchant()
	for i = 1, GetMerchantNumItems() do
		local name, _, price, quantity, available, _, extended = GetMerchantItemInfo(i)
		local id = LinkID(GetMerchantItemLink(i))
		if id and price > 0 and available == -1 and not extended and vendor[id] ~= price / quantity then
			vendor[id] = price / quantity
			dirty = true
			Log("vendor sells " .. name .. " for " .. Money(vendor[id]) .. " each.")
		end
	end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local f = CreateFrame("Frame")
for _, e in ipairs({ "ADDON_LOADED", "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE",
	"BAG_UPDATE", "PLAYERBANKSLOTS_CHANGED",
	"GUILDBANKFRAME_OPENED", "GUILDBANKBAGSLOTS_CHANGED", "MERCHANT_SHOW", "MERCHANT_UPDATE", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_ITEM_LIST_UPDATE" }) do
	f:RegisterEvent(e)
end

f:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON_NAME then return end
		SkillflintDB = { mult = SkillflintDB and SkillflintDB.mult or {} } -- drops what older versions saved
		db = SkillflintDB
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
	if scan and scan.same then ReadResults() end
	if scan then SendQuery() end
	ReportGuildBank()
	if dirty then
		dirty = false
		Refresh()
		StartScan(switched) -- newly seen recipes while the auction house is open
		switched = nil
	end
end)

SLASH_SKILLFLINT1, SLASH_SKILLFLINT2 = "/sf", "/skillflint"
SlashCmdList.SKILLFLINT = function(msg)
	local mult = tonumber(msg:match("^mult%s+(%d+)$"))
	if mult and mult >= 1 then
		db.mult[GetRealmName()] = mult
		dirty = true
		Log(mult .. " skill points per skill-up on this realm.")
	elseif msg == "scan" then
		if AuctionFrame and AuctionFrame:IsShown() then
			scan, ah = nil, {}
			dirty = true -- the refresh searches everything again
		else Log("open the auction house first.") end
	else
		Log("open a profession window. /sf mult <n> sets your server's skill rate, now "
			.. Mult() .. ". /sf scan at the auction house searches all prices again.")
	end
end
