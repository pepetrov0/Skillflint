-- lua test.lua  (not loaded by the game)
local ns = {}
assert(loadfile("Core.lua"))("Skillflint", ns)

local function r(name, out, chance, mats, made) return { name = name, prof = "T", out = out, chance = chance, mats = mats, made = made or 1 } end
local bolt = r("Bolt", 2, 0, { { 1, 2 } })
local shirt = r("Shirt", 3, 1, { { 2, 1 } })
local belt = r("Belt", 4, 0.25, { { 1, 1 } })
local none = function() return 0 end
local function prices(t) return function(id, n) return t[id] and t[id] * n end end

-- depth: 5 cheap, then dear; whole stacks; a big cheap stack can beat small ones; vendor caps the price
local lots = { 50, 5, 1,  400, 20, 1,  100, 1, 3 } -- buyout, stack, count
assert(ns.Cost(lots, nil, 5) == 50)
assert(ns.Cost(lots, nil, 7) == 250)
assert(ns.Cost(lots, nil, 12) == 450)
assert(not ns.Cost(lots, nil, 99))
assert(ns.Cost(lots, 30, 12) == 50 + 7 * 30)
assert(select(2, ns.Cost(lots, 30, 12)) == 7 and select(2, ns.Cost(lots, nil, 5)) == 0)
assert(ns.Cost(false, 3, 4) == 12 and not ns.Cost(false, nil, 1))
local function pick(recipes, subs, ups, cost, have, value, current)
	return ns.Pick(recipes, subs, 10, ups or 450, cost, have or none, value, current)
end
-- too little for sale: a smaller batch
assert(pick({ shirt }, {}, nil, function(id, n) return n <= 2 and n or nil end).times == 2)
-- nested: crafting the bolt (2x10) beats buying it (50); orange beats cheap green per point
local p = pick({ shirt, belt }, { bolt, shirt, belt }, nil, prices({ [1] = 10, [2] = 50 }))
assert(p.recipe == shirt and p.times == 10 and p.cost == 200 and p.buy[1] == 20 and p.perUp == 20)
assert(p.steps[1].recipe == bolt and p.steps[2].recipe == shirt)
-- close to the goal: only the crafts needed
assert(pick({ shirt }, {}, 3, prices({ [2] = 5 })).times == 3)
assert(pick({ belt }, {}, 2, prices({ [1] = 5 })).times == 8)
-- the batch grows as the colour fades: 10 orange, 14 yellow, 40 green
assert(pick({ r("Y", nil, 0.75, { { 1, 1 } }) }, {}, nil, prices({ [1] = 5 })).times == 14)
assert(pick({ belt }, {}, nil, prices({ [1] = 5 })).times == 40)
-- buying is cheaper than crafting
p = pick({ shirt }, { bolt }, nil, prices({ [1] = 100, [2] = 50 }))
assert(p.cost == 500 and p.buy[2] == 10 and #p.steps == 1)
-- owned materials are free, even two levels down
p = pick({ shirt }, { bolt }, nil, prices({ [1] = 100, [2] = 50 }), function(id) return id == 1 and 20 or 0 end)
assert(p.cost == 0 and p.steps[1].recipe == bolt)
-- the chosen recipe stays until another is cheaper
local a, b = r("A", nil, 1, { { 7, 1 } }), r("B", nil, 1, { { 8, 1 } })
assert(pick({ a, b }, {}, nil, prices({ [7] = 10, [8] = 10 }), none, nil, "B").recipe == b)
assert(pick({ a, b }, {}, nil, prices({ [7] = 100, [8] = 103 })).recipe == a)
assert(pick({ a, b }, {}, nil, prices({ [7] = 100, [8] = 103 }), none, nil, "B").recipe == a)
-- unbuyable material, and a cycle, give no plan rather than a hang
assert(not pick({ shirt }, { bolt, r("Back", 1, 0, { { 2, 1 } }) }, nil, prices({})))
-- grey recipes are searched only for what feeds a coloured one
local grey = r("Grey", 9, 0, { { 90, 1 } })
assert(not ns.Items({ grey, shirt }, { grey, bolt, shirt })[90])
assert(ns.Items({ shirt }, { bolt })[1] and bolt.chance == 0)

-- owned materials weigh in at their sale value: using A's costs 90 a craft, buying B's costs 50
local one = function(id) return id == 7 and 100 or 0 end
p = pick({ a, b }, {}, nil, prices({ [7] = 100, [8] = 50 }), one, function(id) return id == 7 and 90 or 0 end)
assert(p.recipe == b and p.cost == 500)
-- cheap enough to use
p = pick({ a, b }, {}, nil, prices({ [7] = 100, [8] = 50 }), one, function() return 10 end)
assert(p.recipe == a and p.cost == 100 and p.took[7] == 10)
-- an owned intermediate worth more than making a new one is left to be sold
p = pick({ shirt }, { bolt }, nil, prices({ [1] = 5 }), function(id) return id == 2 and 10 or 0 end,
	function(id) return id == 2 and 100 or 0 end)
assert(p.cost == 100 and not p.took[2])

-- a cooldown allows one craft per plan, shared ones together; the rest is bought, or there is no plan
local bar = r("Bar", 21, 1, { { 20, 1 } })
bar.once = "transmute"
assert(pick({ bar }, {}, nil, prices({ [20] = 1 })).times == 1)
local ring, two = r("Ring", nil, 1, { { 21, 1 } }), r("Two", 22, 1, { { 21, 1 } })
two.once = "transmute"
p = pick({ ring }, { bar }, nil, prices({ [20] = 1, [21] = 50 }))
assert(p.times == 10 and p.buy[21] == 10 and #p.steps == 1)
assert(pick({ ring }, { bar }, nil, prices({ [20] = 1 })).times == 1)
assert(not pick({ two }, { bar }, nil, prices({ [20] = 1 })))
assert(pick({ bar }, {}, nil, prices({ [20] = 1 })).times == 1) -- nothing is left behind
assert(ns.ONCE[11479] == ns.ONCE[66664] and ns.ONCE[28027] == ns.ONCE[28028] and not ns.ONCE[2329])

-- smoke test: open window -> ask for AH -> search -> recommendation -> hidden at 450
local logged = {}
local shown, scripts, rank, label, queried, hidden = {}, {}, 1, "", nil, false
local function frame()
	local f = {}
	return setmetatable(f, { __index = function(_, k)
		if k == "SetScript" then return function(_, n, fn) scripts[n] = fn end end
		if k == "CreateFontString" then return function()
			return setmetatable({ SetText = function(_, t) label = t end, GetStringHeight = function() return 10 end },
				{ __index = function() return function() end end })
		end end
		if k == "Hide" then return function() hidden = true end end
		if k == "IsShown" then return function() return true end end
		if k == "SetTemplate" or k == "backdrop" then return nil end
		return function() end
	end })
end
CreateFrame, TradeSkillFrame, AuctionFrame = frame, frame(), nil
GetRealmName = function() return "R" end
DEFAULT_CHAT_FRAME, SlashCmdList = { AddMessage = function(_, m) logged[#logged + 1] = m end }, {}
time = os.time
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
IsTradeSkillLinked = function() end
ExpandTradeSkillSubClass = function() end
GetTradeSkillLine = function() return "Tailoring", rank, 450 end
GetNumTradeSkills = function() return 1 end
GetTradeSkillInfo = function() return "Bolt of Linen", "optimal" end
GetTradeSkillNumReagents = function() return 1 end
GetTradeSkillReagentInfo = function() return "Linen Cloth", nil, 2 end
GetTradeSkillReagentItemLink = function() return "|Hitem:2589:0|h" end
GetTradeSkillItemLink = function() return "|Hitem:2996:0|h" end
GetTradeSkillNumMade = function() return 1, 1 end
GetTradeSkillCooldown = function() end
GetTradeSkillRecipeLink = function() return "|Henchant:2963|h" end
local bags, guildCloth = 0, 4
GetItemCount = function() return bags end
IsInGuild = function() return true end
GetNumGuildBankTabs = function() return 1 end
GetGuildBankTabInfo = function() return "Tab", nil, true, true, -1, -1 end
QueryGuildBankTab = function() end
GetGuildBankItemLink = function(_, slot) return slot == 1 and guildCloth > 0 and "|Hitem:2589:0|h" or nil end
GetGuildBankItemInfo = function() return nil, guildCloth end
GetItemInfo = function() end
GetCoinTextureString = function(c) return c .. "c" end
CanSendAuctionQuery = function() return true end
QueryAuctionItems = function(name) queried = name end
GetNumAuctionItems = function() return 5, 5 end
GetAuctionItemInfo = function() return "Linen Cloth", nil, 4, 1, 1, 1, 0, 0, 40 end
GetAuctionItemLink = function() return "|Hitem:2589:0|h" end

assert(loadfile("Skillflint.lua"))("Skillflint", ns)
local function event(...) scripts.OnEvent(nil, ...) end
local function tick() scripts.OnUpdate(nil, 1) end
SkillflintDB = { names = { [1] = "Old" }, mult = { R = 1 } } -- as an older version saved it
event("ADDON_LOADED", "Skillflint")
-- nothing is searched before a profession was opened this session
AuctionFrame = frame()
event("AUCTION_HOUSE_SHOW")
for _ = 1, 3 do scripts.OnUpdate(nil, 1) end
assert(not queried and #logged == 0)
AuctionFrame = nil
event("TRADE_SKILL_SHOW") tick()
assert(label:find("Visit the auction house"), label)
AuctionFrame = frame()
event("AUCTION_HOUSE_SHOW") tick()
assert(queried == "Linen Cloth")
tick()
assert(label:find("Searching the auction house... 1 / 1"), label)
assert(not label:find("Next:"), label) -- nothing is selected with prices missing
assert(not label:find("\n\n\n"), label) -- one blank line between blocks
event("AUCTION_ITEM_LIST_UPDATE") tick()
assert(not label:find("Searching"), label)
-- phase 1: target + buy
assert(label:find("Next:|r Bolt of Linen\n") and label:find("20x Linen Cloth  200c") and not label:find("Craft"), label)
for k in pairs(SkillflintDB) do assert(k == "mult", k) end -- nothing else is saved
assert(SkillflintDB.mult.R == 1 and not SkillflintCharDB)
SlashCmdList.SKILLFLINT("mult 2") tick()
assert(label:find("Next:|r Bolt of Linen\n") and label:find("about 10c per skill point"), label)
event("GUILDBANKFRAME_OPENED") event("GUILDBANKBAGSLOTS_CHANGED") tick()
assert(not table.concat(logged):find("guild bank tab")) -- waits for the counts to settle
time = function() return os.time() + 3 end tick() -- the guild cloth is new: picked again
time = os.time
assert(table.concat(logged):find("guild bank tab 1: 1 kinds"))
assert(label:find("Grab from guild bank:|r\n  4x Linen Cloth") and label:find("Buy on auction:") and label:find("16x Linen Cloth  "), label)
-- cloth for one craft is enough to be told to craft
bags = 2 event("BAG_UPDATE") tick()
assert(label:find("Next:|r Bolt of Linen\n") and label:find("Craft:|r\n  1x Bolt of Linen") and not label:find("Prepare") and not label:find("Grab") and not label:find("Buy"), label)
guildCloth, bags = 0, 500 event("GUILDBANKBAGSLOTS_CHANGED") tick()
assert(label:find("Craft:|r\n  10x Bolt of Linen"), label)
bags = 1 event("BAG_UPDATE") tick() -- too little for one craft: shop again
assert(label:find("Buy on auction:") and label:find("Next:|r Bolt of Linen\n") and not label:find("Craft"), label)
-- the 19 missing take five whole stacks of 4: shown at what they really cost
assert(label:find("19x Linen Cloth  200c\n"), label)
-- reopening the auction house soon after searches nothing, unless asked to; old prices are searched again
queried = nil
event("AUCTION_HOUSE_CLOSED") event("AUCTION_HOUSE_SHOW") tick() tick()
assert(not queried and label:find("Next:"), label)
SlashCmdList.SKILLFLINT("scan") tick() tick()
assert(queried == "Linen Cloth")
event("AUCTION_ITEM_LIST_UPDATE") tick()
queried = nil
time = function() return os.time() + 60 * 60 end
event("AUCTION_HOUSE_CLOSED") event("AUCTION_HOUSE_SHOW") tick()
time = os.time
assert(queried == "Linen Cloth")
tick()
assert(label:find("Searching") and not label:find("Next:") and not label:find("\n\n\n"), label) -- nothing selected mid-scan
event("AUCTION_ITEM_LIST_UPDATE") tick()
assert(label:find("Next:") and not label:find("Searching"), label)
-- a page sent again while the next one is awaited is not counted twice; a truly equal page is, later
local price, wholeCount = 40, GetNumAuctionItems
GetNumAuctionItems = function() return 50, 150 end
GetAuctionItemInfo = function() return "Linen Cloth", nil, 4, 1, 1, 1, 0, 0, price end
SlashCmdList.SKILLFLINT("scan") tick() tick()
event("AUCTION_ITEM_LIST_UPDATE") tick() -- page 1; page 2 is asked for
event("AUCTION_ITEM_LIST_UPDATE") tick() tick() -- page 1 again
assert(label:find("Searching"), label)
price = 44
event("AUCTION_ITEM_LIST_UPDATE") tick() -- page 2; page 3 is asked for
event("AUCTION_ITEM_LIST_UPDATE") tick() -- equal to page 2
assert(label:find("Searching"), label)
time = function() return os.time() + 4 end tick() -- still there: it is page 3
time = os.time
assert(not label:find("Searching") and logged[#logged - 1]:find("Linen Cloth: 600 for sale, from 10c each"), logged[#logged - 1])
price, GetNumAuctionItems = 40, wholeCount
-- grey ends it
GetTradeSkillInfo = function() return "Bolt of Linen", "trivial" end
event("TRADE_SKILL_UPDATE") tick()
assert(label:find("No known recipe"), label)
GetTradeSkillInfo = function() return "Bolt of Linen", "optimal" end
event("TRADE_SKILL_UPDATE") tick()
-- a new recipe picks the target anew: the old one is gone until its prices are known
GetTradeSkillInfo = function() return "Linen Belt", "optimal" end
GetTradeSkillReagentItemLink = function() return "|Hitem:2592:0|h" end
AuctionFrame = nil
event("TRADE_SKILL_UPDATE") tick()
assert(label:find("prices are missing") and not label:find("Next:"), label)
rank = 450 event("TRADE_SKILL_UPDATE") tick()
assert(hidden)
local all = table.concat(logged, "\n")
assert(all:find("Linen Cloth: 20 for sale, from 10c each") and all:find("guild bank tab 1: 1 kinds"), all)
GetMerchantNumItems = function() return 1 end
GetMerchantItemInfo = function() return "Coarse Thread", nil, 10, 1, -1, true end
GetMerchantItemLink = function() return "|Hitem:2320:0|h" end
event("MERCHANT_SHOW") event("MERCHANT_SHOW")
assert(logged[#logged]:find("vendor sells Coarse Thread for 10c") and not logged[#logged - 1]:find("Coarse"))
-- a vendor price redraws the open window, also when the item data arrives late
rank, label = 2, ""
GetMerchantItemInfo = function() return "Weak Flux", nil, 90, 1, -1, true end
GetMerchantItemLink = function() return "|Hitem:2880:0|h" end
event("MERCHANT_UPDATE") tick()
assert(label ~= "")
-- shop, then prepare the intermediates, then craft until their products run out
local mats = { { 50, 2 }, { 51, 1 } } -- Bolt from 2 Cloth; Shirt from 1 Bolt
local held = { [50] = 0, [51] = 0 }
GetItemCount = function(id) return held[id] or 0 end
GetNumTradeSkills = function() return 2 end
GetTradeSkillInfo = function(i) if i == 1 then return "Bolt", "trivial" end return "Shirt", "optimal" end
GetTradeSkillReagentInfo = function(i) return i == 1 and "Cloth" or "Bolt", nil, mats[i][2] end
GetTradeSkillReagentItemLink = function(i) return "|Hitem:" .. mats[i][1] .. ":0|h" end
GetTradeSkillItemLink = function(i) return "|Hitem:" .. 50 + i .. ":0|h" end
GetTradeSkillLine = function() return "Leatherworking", 1, 450 end
GetMerchantNumItems = function() return 2 end
GetMerchantItemInfo = function(i) return "x", nil, i == 1 and 1 or 100, 1, -1, true end
GetMerchantItemLink = function(i) return "|Hitem:" .. 49 + i .. ":0|h" end
event("MERCHANT_SHOW") event("TRADE_SKILL_UPDATE") tick()
assert(label:find("Next:|r Shirt\n") and label:find("20x Cloth") and not label:find("Prepare") and not label:find("Craft"), label)
held[50] = 20 event("BAG_UPDATE") tick()
assert(label:find("Prepare, in order:|r\n  1. 10x Bolt") and not label:find("Craft") and not label:find("Buy"), label)
held[50], held[51] = 10, 5 event("BAG_UPDATE") tick()
assert(label:find("1. 5x Bolt") and not label:find("Craft"), label)
held[50], held[51] = 4, 10 event("BAG_UPDATE") tick()
assert(label:find("Craft:|r\n  10x Shirt") and not label:find("Prepare"), label)
held[51] = 9 event("BAG_UPDATE") tick() -- cloth is left over, but crafting goes on
assert(label:find("Craft:|r\n  9x Shirt") and not label:find("Prepare"), label)
held[51] = 0 event("BAG_UPDATE") tick()
assert(label:find("1. 2x Bolt") and not label:find("Craft"), label)
-- the cooldown is known from the recipe, before it ever runs
GetTradeSkillRecipeLink = function(i) return i == 2 and "|Henchant:47280|h" or nil end
held[50] = 20 event("TRADE_SKILL_UPDATE") tick()
assert(label:find("1. 1x Bolt"), label)
-- only the profession opened last is searched; opening another one mid-search switches to it
local prof, mat = "Alchemy", 60
GetTradeSkillLine = function() return prof, 1, 450 end
GetNumTradeSkills = function() return 1 end
GetTradeSkillInfo = function() return prof .. " thing", "optimal" end
GetTradeSkillReagentInfo = function() return prof .. " mat", nil, 1 end
GetTradeSkillReagentItemLink = function() return "|Hitem:" .. mat .. ":0|h" end
GetTradeSkillItemLink = function() return "|Hitem:" .. mat + 1 .. ":0|h" end
AuctionFrame = nil
event("TRADE_SKILL_SHOW") tick()
prof, mat = "Cooking", 70
event("TRADE_SKILL_SHOW") tick()
AuctionFrame, queried = frame(), nil
event("AUCTION_HOUSE_SHOW") tick() tick()
assert(queried == "Cooking mat" and label:find("1 / 1"), label)
prof, mat = "Alchemy", 60
event("TRADE_SKILL_SHOW") tick() tick()
assert(queried == "Alchemy mat" and label:find("1 / 1"), label)
GetNumAuctionItems = function() return 0, 0 end
queried = nil event("AUCTION_ITEM_LIST_UPDATE") tick() tick()
assert(not queried and not label:find("Searching"), label) -- Cooking's price is still missing, but not searched
-- back to a profession whose prices are old: searched again
time = function() return os.time() + 60 * 60 end
prof, mat = "Cooking", 70
event("TRADE_SKILL_SHOW") tick() tick()
event("AUCTION_ITEM_LIST_UPDATE") tick() queried = nil
prof, mat = "Alchemy", 60
event("TRADE_SKILL_SHOW") tick() tick()
assert(queried == "Alchemy mat", queried)
time = os.time
print("ok")
