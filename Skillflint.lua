--[[ Skillflint - cheapest way to level a profession to 450, WotLK 3.3.5
     A panel beside the profession window says what to buy and craft next,
     using only recipes you know: one recipe at a time, the cheapest per
     skill point. The panel is one list to work through: buy, grab, craft, check the
     trainer, for a batch of 10 skill points (10 orange, 14 yellow or 40 green crafts at rate 1). Materials you own are
     worth what they would sell for; "Grab" lists what to take out of the mailbox, bank and
     guild bank. Prices come from the auction house (only the items that matter
     are searched), from vendors you have visited and from ns.VENDOR. Only the skill
     rate and what /sf export lists are saved: prices and recipes are kept until you log out or /reload.

     /sf mult 3   your server gives 3 skill points per skill-up (saved per realm)
     /sf scan   at the auction house, search all prices again
     /sf export   what the vendors you visited sell, as base64 text to copy
]]

local ADDON_NAME, ns = ...
local GOAL = 450
local BATCH = 10 -- skill points to shop for: at rate 1, 10 orange, 14 yellow, 40 green crafts

local MAX_AGE = 60 * 60 -- seconds before opening the auction house searches a price again

-- saved: { mult = { [realm] = n }, vendors = { [itemID] = "unit price:reaction:name" } }, vendors only for
-- /sf export; everything else is this session only
local db
local char = {} -- [profession] = { rank, max, recipes = { [name] = recipe } }, once its window was opened
local last -- the one opened last: the only one whose prices are searched
local names = {} -- [itemID] = name
-- by itemID: ah = auction lots (see ns.Cost), false if none; vendor = unit price
local ah, vendor = {}, ns.VENDOR
local worth = {} -- [itemID] = what one unit would sell for, as of the last search
local searched = {} -- [itemID] = when ah[itemID] was read
local mail = {} -- [itemID] = count waiting in the mailbox: its last contents and what was bought since
local guild -- [tab] = { [itemID] = count }, once the guild bank has been opened
local guildStale -- it changed: read it once per burst of events, that is a link per slot
local panel, text
local dirty
local chosen = {} -- [profession] = the selected recipe's name, kept until another is cheaper
-- [profession] = the listed batch: its plan (see ns.Pick), times = crafts to go, begun. Picked afresh on
-- every refresh until the first buyout or craft for it, then kept to its end.
local batches = {}
local trainer = {} -- [profession] = true: a batch was finished since the last visit to a trainer
local announced = {} -- last price message per item, so an unchanged price is not repeated
local cache = {} -- [profession] = lists derived from the recipes, makers = see Makers; emptied when a recipe changes
local stale = true -- the profession window's recipes need reading again
local shown -- the text on the panel
local scan -- the running search: { queue, i, page, tries, lots, sent, waiting, last = rows in `before`, same }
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
-- Buying the cheap ones does not raise it, or the plan would turn away from what was just bought.
local function SellValue(id)
	return worth[id] or select(11, GetItemInfo(id)) or 0
end
local function Have(id) return GetItemCount(id, true) + Guild(id) + (mail[id] or 0) end

-- shortcut: only the mails the game shows at once (50) count
local function ReadMail()
	wipe(mail)
	for i = 1, GetInboxNumItems() do
		local cod = select(6, GetInboxHeaderInfo(i))
		for j = 1, cod and cod > 0 and 0 or ATTACHMENTS_MAX_RECEIVE do
			local id = LinkID(GetInboxItemLink(i, j))
			if id then mail[id] = (mail[id] or 0) + select(3, GetInboxItem(i, j)) end
		end
	end
end

-- only tabs you may withdraw from count
-- shortcut: ignores the daily withdrawal limit beyond "none left"
local kinds = {} -- [tab] = how many kinds of items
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
			local items = guild[tab] or {} -- reused: the guild bank changes often
			guild[tab] = items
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

-- every known recipe without a cooldown, by the item it makes
local function Makers()
	if not cache.makers then
		local all = {}
		for _, p in pairs(char) do Usable(p.recipes, all) end
		cache.makers = ns.Makers(all)
	end
	return cache.makers
end

-- recipes = what p can level with, items = every price that matters for it
local function Lists(p)
	local l = cache[p]
	if not l then
		l = { recipes = Usable(p.recipes, {}) }
		l.items = ns.Items(l.recipes, Makers())
		cache[p] = l
	end
	return l
end

---------------------------------------------------------------------------
-- Recipes
---------------------------------------------------------------------------
local function ReadRecipes(p, prof)
	local cached = true -- false while the client still lacks item data
	-- merged, never replaced: the window's filters hide recipes
	for i = 1, GetNumTradeSkills() do
		local name, kind = GetTradeSkillInfo(i)
		local chance = ns.CHANCE[kind]
		if name and chance then
			local cd = GetTradeSkillCooldown(i)
			local cooldown = cd and cd > 0 or nil
			local r = p.recipes[name]
			if r and r.known then
				-- only these ever change; reading the links again would be 1000s of strings per craft
				if r.chance ~= chance or r.cooldown ~= cooldown then
					wipe(cache)
					r.chance, r.cooldown = chance, cooldown
				end
			else
				local mats = {}
				for j = 1, GetTradeSkillNumReagents(i) do
					local matName, _, count = GetTradeSkillReagentInfo(i, j)
					local id = LinkID(GetTradeSkillReagentItemLink(i, j))
					if not id or not matName then mats = nil break end
					names[id] = matName
					mats[j] = { id, count }
				end
				local link, recipeLink = GetTradeSkillItemLink(i), GetTradeSkillRecipeLink(i)
				if not mats or not link then cached = false end -- another update follows
				if mats then
					wipe(cache)
					if not r then
						r = { name = name, prof = prof }
						p.recipes[name] = r
					end
					local lo, hi = GetTradeSkillNumMade(i)
					r.mats, r.out, r.made = mats, LinkID(link), math.max(((lo or 1) + (hi or 1)) / 2, 1)
					r.once = ns.ONCE[recipeLink and tonumber(recipeLink:match("enchant:(%d+)")) or 0]
					r.chance, r.cooldown = chance, cooldown
					r.known = link and recipeLink and true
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
-- Plan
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

-- the rest of a batch that was begun: what you hold is for using now, not for selling
local function Rest(prof, ups)
	local b = batches[prof]
	if not b or not b.begun or b.recipe.cooldown then return end
	local r = b.recipe
	-- what the plan left in storage to be sold stays there
	local function have(id) return Bags(id) + (mail[id] or 0) + (b.took[id] and Bank(id) + Guild(id) or 0) end
	-- the same materials are bought and crafted as at first, unless they no longer suffice
	local subs = {}
	for _, s in ipairs(b.steps) do
		if s.recipe ~= r and not s.recipe.cooldown then subs[#subs + 1] = s.recipe end
	end
	local makers = ns.Makers(subs)
	local function cost(id, n) if not makers[id] then return Cost(id, n) end end
	local plan = ns.Pick({ r }, makers, b.times * r.chance, ups, cost, have)
	if plan and plan.times >= b.times then return plan end
	return ns.Pick({ r }, Makers(), b.times * r.chance, ups, Cost, have)
end

local function NewBatch(p, prof, ups)
	local plan = ns.Pick(Lists(p).recipes, Makers(), BATCH / Mult(), ups, Cost, Have, SellValue, chosen[prof])
	batches[prof] = plan
	chosen[prof] = plan and plan.recipe.name or chosen[prof]
	return plan
end

local function Crafted(spell)
	for prof, b in pairs(batches) do
		for _, s in ipairs(b.steps) do
			if s.recipe.name == spell then b.begun = true end
		end
		if b.recipe.name == spell then
			b.times = b.times - 1
			if b.times <= 0 then batches[prof], trainer[prof] = nil, true end
		end
	end
end

-- What the bags still lack, one list per place to get it from
local auction, merchant = { title = "Buy on auction" }, { title = "Buy from vendor" }
local mailbox, bank = { title = "Grab from mailbox" }, { title = "Grab from bank" }
local guildBank = { title = "Grab from guild bank" }
local places = { auction, merchant, mailbox, bank, guildBank }

-- not by amount: lines must not move while you buy
local function ByName(a, b) return a.name < b.name end

local function Line(place, n, id, rest)
	place[#place + 1] = { name = ItemName(id), text = "- " .. n .. "x " .. ItemName(id) .. (rest or "") }
end

local function Buy(place, n, id, cost)
	if n == 0 then return end
	place.total = place.total + (cost or 0)
	Line(place, n, id, "  " .. (cost and Money(cost) or "not enough for sale"))
end

local function Grab(place, n, id, stored)
	local take = math.min(n, stored)
	if take > 0 then Line(place, take, id) end
	return take
end

local function Shopping(plan)
	for _, s in ipairs(places) do
		for i = #s, 1, -1 do s[i] = nil end
	end
	auction.total, merchant.total = 0, 0
	for id, wanted in pairs(Needs(plan.steps)) do
		local missing = math.max(wanted - Bags(id), 0)
		missing = missing - Grab(mailbox, missing, id, mail[id] or 0) -- yours to use, like the bags
		local n = math.min(missing, (plan.took[id] or 0) - Bags(id) - (mail[id] or 0)) -- what the plan takes from storage
		if n > 0 then
			local fromBank = Grab(bank, n, id, Bank(id))
			missing = missing - fromBank - Grab(guildBank, n - fromBank, id, Guild(id))
		end
		if missing > 0 then
			local cost, sold = Cost(id, missing)
			local paid = sold > 0 and sold * vendor[id] or 0
			Buy(auction, missing - sold, id, cost and cost - paid)
			Buy(merchant, sold, id, paid)
		end
	end
end

---------------------------------------------------------------------------
-- Panel
---------------------------------------------------------------------------
local out, unlisted, number = {}, {}, 0 -- the panel text, reused

local function Add(s) out[#out + 1] = s end

local function Step(title)
	number = number + 1
	Add("\n|cffffd100" .. number .. ". " .. title .. ":|r")
end

local function Describe(p, prof)
	if p.rank >= p.max then
		return "Skill is capped at " .. p.max .. ".\nTrain the next rank at a profession trainer."
	end
	if trainer[prof] then
		return "|cffffd1001. Visit trainer:|r\n- visit the trainer for new recipes (if any)"
	end
	local makers, missing = Makers(), 0
	wipe(out)
	wipe(unlisted)
	number = 0
	for id in pairs(Lists(p).items) do
		if not Fresh(id) then
			missing = missing + 1
		elseif not vendor[id] and not ah[id] and not makers[id] then
			unlisted[#unlisted + 1] = ItemName(id)
		end
	end

	local ups = math.ceil((math.min(p.max, GOAL) - p.rank) / Mult())
	local plan = Rest(prof, ups)
	if not plan then
		-- no selection on missing prices, or on old ones being searched again
		if missing > 0 then
			return "|cffff8040" .. missing .. " prices are missing.|r"
				.. (scan and "" or "\n\nVisit the auction house; they are searched when you open it.")
		end
		if scan then return end
		plan = NewBatch(p, prof, ups)
	end

	local buying = not plan
	if plan then
		Add("|cffffd100Next:|r " .. plan.recipe.name)
		Add("about " .. Money(batches[prof].perUp / Mult()) .. " per skill point")
		Shopping(plan)
		for _, place in ipairs(places) do
			if #place > 0 then
				Step(place.title)
				table.sort(place, ByName)
				for _, line in ipairs(place) do Add(line.text) end
				if place.total then
					buying = true
					Add("Total: " .. Money(place.total))
				end
			end
		end
		Step(#plan.steps > 1 and "Craft, in order" or "Craft")
		for _, s in ipairs(plan.steps) do
			local other = s.recipe.prof ~= prof and " (" .. s.recipe.prof .. ")" or ""
			Add("- " .. s.times .. "x " .. s.recipe.name .. other)
		end
		local reach = math.floor(p.rank + plan.times * plan.recipe.chance * Mult())
		if reach < GOAL then
			Step("Check trainer")
			Add(reach >= p.max and "- the next rank, skill is capped at " .. p.max or "- new recipes, at about skill " .. reach)
		end
	else
		Add("No known recipe can raise your skill with what can be bought.\nVisit your trainer for new recipes.")
	end
	if IsInGuild() and not guild then
		Add("\n|cff999999Open the guild bank to count its materials.|r")
	end
	if #unlisted > 0 and buying then
		table.sort(unlisted)
		Add("\n|cff999999Not on the auction house (if a vendor sells it, open that vendor once): "
			.. table.concat(unlisted, ", ") .. "|r")
	end
	return table.concat(out, "\n")
end

-- 3.3.5 can leave children beneath their parent: take the leader's strata and level (one up
-- if it is the parent) and restack them all. leader == frame restacks in place.
local function Follow(frame, leader)
	local function Place(f, strata, level)
		local old, children, offsets = f:GetFrameLevel(), { f:GetChildren() }, {}
		for i, child in ipairs(children) do -- read before moving anything
			offsets[i] = child:GetFrameLevel() - old
			-- backdrops (ElvUI's, or marked .below) belong underneath
			if child ~= f.backdrop and not child.below then offsets[i] = math.max(offsets[i], 1) end
		end
		f:SetFrameStrata(strata)
		f:SetFrameLevel(level)
		for i, child in ipairs(children) do Place(child, strata, math.max(level + offsets[i], 0)) end
	end
	local strata, level = leader:GetFrameStrata(), leader:GetFrameLevel()
	if leader ~= frame then -- above everything in the leader's window, not only its panel
		local function Top(f)
			for _, child in ipairs({ f:GetChildren() }) do
				if child ~= frame and child:IsShown() and child:GetFrameStrata() == strata then
					level = math.max(level, child:GetFrameLevel())
					Top(child)
				end
			end
		end
		Top(leader)
		level = level + 1
	end
	Place(frame, strata, level)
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
	panel:HookScript("OnShow", function(self) Follow(self, TradeSkillFrame) end)
	Follow(panel, TradeSkillFrame) -- made shown, so no OnShow the first time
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
	scan = { queue = queue, i = 1, page = 0, tries = 0, lots = {} }
	dirty = true -- show the progress
	Log("searching " .. #queue .. " prices, keep the auction house open...")
end

local function NextItem()
	scan.i, scan.page, scan.tries, scan.waiting = scan.i + 1, 0, 0, false
	wipe(scan.lots)
	if scan.i > #scan.queue then
		scan = nil
		Log("search finished.")
	end
	dirty = true
end

local TRIES = 3
local function SendQuery()
	if scan.waiting and time() - scan.sent < 10 then return end -- resend if no answer
	if scan.tries >= TRIES then
		local id = scan.queue[scan.i]
		ah[id], searched[id] = ah[id] or false, nil -- searched again on the next visit
		Log("no usable answer for " .. ItemName(id) .. ", skipped until your next visit.")
		return NextItem()
	end
	if not CanSendAuctionQuery() then return end
	scan.tries = scan.tries + 1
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
local rows, before = {}, {} -- this page and the one before, reused: name, stack, buyout, ...
local keys = {} -- reused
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
		rows[3 * i - 2], rows[3 * i - 1], rows[3 * i] = name, stack, buyout or 0
	end
	local same = count > 0 and count == scan.last
	for i = 1, same and 3 * count or 0 do
		if rows[i] ~= before[i] then same = false break end
	end
	if same and time() - scan.sent < SAME then
		scan.same = true
		return
	end
	rows, before, scan.last = before, rows, count
	for i = 1, count do
		local stack, buyout = before[3 * i - 1], before[3 * i]
		if buyout > 0 and LinkID(GetAuctionItemLink("list", i)) == id then -- bid-only is skipped
			local key = buyout * KEY + stack
			scan.lots[key] = (scan.lots[key] or 0) + 1
		end
	end
	scan.waiting, scan.tries = false, 0
	if (scan.page + 1) * 50 < total then
		scan.page = scan.page + 1
		return
	end
	local lots, units = {}, 0
	wipe(keys)
	for key in pairs(scan.lots) do keys[#keys + 1] = key end
	table.sort(keys, CheaperEach)
	for i, key in ipairs(keys) do
		local size, n = key % KEY, scan.lots[key]
		lots[3 * i - 2], lots[3 * i - 1], lots[3 * i] = (key - size) / KEY, size, n
		units = units + size * n
	end
	ah[id], searched[id] = lots[1] and lots or false, time()
	worth[id] = lots[1] and lots[1] / lots[2] * 0.95 or nil
	local msg = ItemName(id) .. ": " .. (lots[1] and units .. " for sale, from " .. Money(lots[1] / lots[2]) .. " each"
		or "no buyouts on the auction house")
	if announced[id] ~= msg then
		announced[id] = msg
		Log(msg)
	end
	NextItem()
end

-- A buyout is gone from the auction house and waits in the mailbox.
-- shortcut: taken as successful; opening the mailbox and the next search correct a failed one
hooksecurefunc("PlaceAuctionBid", function(list, index, bid)
	local _, _, stack, _, _, _, _, _, buyout = GetAuctionItemInfo(list, index)
	local id = LinkID(GetAuctionItemLink(list, index))
	if not id or not buyout or buyout == 0 or bid < buyout then return end
	mail[id] = (mail[id] or 0) + stack
	for _, b in pairs(batches) do
		if b.buy[id] then b.begun = true end
	end
	dirty = true
	local lots = ah[id] or EMPTY
	for i = 1, #lots, 3 do
		if lots[i] == buyout and lots[i + 1] == stack then
			lots[i + 2] = lots[i + 2] - 1
			if lots[i + 2] == 0 then
				for _ = 1, 3 do table.remove(lots, i) end
				if #lots == 0 then ah[id] = false end
			end
			return
		end
	end
end)

local function ReadMerchant()
	for i = 1, GetMerchantNumItems() do
		local name, _, price, quantity, available, _, extended = GetMerchantItemInfo(i)
		local id = LinkID(GetMerchantItemLink(i))
		if id and price > 0 and available == -1 and not extended then
			local each = price / quantity
			-- the dearest seen has the least reputation discount; the reaction (5 friendly .. 8 exalted) tells how much
			if each > (tonumber((db.vendors[id] or "0"):match("^[^:]+")) or 0) then
				db.vendors[id] = each .. ":" .. (UnitReaction("npc", "player") or 0) .. ":" .. name
			end
			if vendor[id] ~= each then
				vendor[id] = each
				dirty = true
				Log("vendor sells " .. name .. " for " .. Money(each) .. " each.")
			end
		end
	end
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function Base64(s)
	return (s:gsub("..?.?", function(chunk)
		local a, b, c = chunk:byte(1, 3)
		local n, out = a * 65536 + (b or 0) * 256 + (c or 0), ""
		for i = 3, 0, -1 do
			local digit = math.floor(n / 64 ^ i) % 64 + 1
			out = out .. B64:sub(digit, digit)
		end
		return out:sub(1, #chunk + 1) .. ("="):rep(3 - #chunk)
	end))
end

local exportBox
local function Export()
	local lines = {}
	for id, item in pairs(db.vendors) do lines[#lines + 1] = id .. ":" .. item end
	if #lines == 0 then return Log("open some vendors first.") end
	if not exportBox then
		exportBox = CreateFrame("EditBox", "SkillflintExport", UIParent, "InputBoxTemplate")
		exportBox:SetWidth(400)
		exportBox:SetHeight(20)
		exportBox:SetPoint("CENTER")
		exportBox:SetFrameStrata("DIALOG")
		exportBox:SetScript("OnEscapePressed", function(self) self:Hide() end)
	end
	exportBox:SetText(Base64(table.concat(lines, "\n")))
	exportBox:Show()
	Follow(exportBox, StaticPopup1)
	exportBox:SetFocus()
	exportBox:HighlightText()
	Log(#lines .. " vendor items: Ctrl+C copies them, Escape closes.")
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local f = CreateFrame("Frame")
for _, e in ipairs({ "ADDON_LOADED", "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE",
	"BAG_UPDATE", "PLAYERBANKSLOTS_CHANGED", "UNIT_SPELLCAST_SUCCEEDED", "TRAINER_SHOW",
	"GUILDBANKFRAME_OPENED", "GUILDBANKBAGSLOTS_CHANGED", "MERCHANT_SHOW", "MERCHANT_UPDATE", "MAIL_INBOX_UPDATE",
	"AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_ITEM_LIST_UPDATE" }) do
	f:RegisterEvent(e)
end

f:SetScript("OnEvent", function(_, event, arg1, arg2)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON_NAME then return end
		SkillflintDB = { mult = SkillflintDB and SkillflintDB.mult or {},
			vendors = SkillflintDB and SkillflintDB.vendors or {} } -- drops what older versions saved
		db = SkillflintDB
	elseif event == "GUILDBANKFRAME_OPENED" then
		for tab = 1, GetNumGuildBankTabs() do
			local _, _, viewable = GetGuildBankTabInfo(tab)
			if viewable then QueryGuildBankTab(tab) end
		end
	elseif event == "GUILDBANKBAGSLOTS_CHANGED" then
		guildStale = true
	elseif event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then -- update: late item data
		ReadMerchant()
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
		if arg1 == "player" then Crafted(arg2) end -- the bags change next, which refreshes
	elseif event == "TRAINER_SHOW" then
		if IsTradeskillTrainer() then
			wipe(trainer)
			dirty = true
		end
	elseif event == "MAIL_INBOX_UPDATE" then
		ReadMail()
		dirty = true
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
	if guildStale then
		guildStale, dirty = false, true
		ReadGuildBank()
	end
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
			wipe(batches)
			dirty = true -- the refresh searches everything again
		else Log("open the auction house first.") end
	elseif msg == "export" then
		Export()
	else
		Log("open a profession window. /sf mult <n> sets your server's skill rate, now "
			.. Mult() .. ". /sf scan at the auction house searches all prices again. /sf export copies what vendors sell.")
	end
end
