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
local c, got = ns.Cost(lots, nil, 12)
assert(c == 450 and got == 25)
assert(not ns.Cost(lots, nil, 99))
assert(ns.Cost(lots, 30, 12) == 50 + 7 * 30)
assert(select(3, ns.Cost(lots, 30, 12)) == 7 and select(3, ns.Cost(lots, nil, 5)) == 0)
assert(ns.Cost(false, 3, 4) == 12 and not ns.Cost(false, nil, 1))
-- too little for sale: plan as far as it goes
assert(ns.Best({ shirt }, {}, 5, function(id, n) return n <= 2 and n or nil end, none).points == 2)
-- only 2 cheap crafts on sale: use them, then switch recipe instead of judging the whole batch
local a, b = r("A", nil, 1, { { 7, 1 } }), r("B", nil, 1, { { 8, 1 } })
p = ns.Best({ a, b }, {}, 10, function(id, n) if id == 8 then return n * 20 end return n <= 2 and n * 5 or 10 + (n - 2) * 500 end, none)
assert(p.mains[1].recipe == a and p.mains[1].times == 2 and p.mains[2].recipe == b and p.mains[2].times == 8 and p.cost == 170)
-- a sub-craft needed only later is still listed before its user
p = ns.Best({ shirt }, { bolt }, 5, function(id, n) if id == 1 then return n end return n <= 1 and 1 or nil end, none)
assert(p.steps[1].recipe == bolt and p.steps[2].recipe == shirt and p.points == 5)

-- nested: crafting the bolt (2x10) beats buying it (50); orange beats cheap green per point
local p = ns.Best({ shirt, belt }, { bolt, shirt, belt }, 5, prices({ [1] = 10, [2] = 50 }), none)
assert(p.mains[1].recipe == shirt and p.mains[1].times == 5 and p.cost == 100 and p.buy[1] == 10)
assert(p.steps[1].recipe == bolt and p.steps[2].recipe == shirt)
-- buying is cheaper than crafting
p = ns.Best({ shirt }, { bolt }, 5, prices({ [1] = 100, [2] = 50 }), none)
assert(p.cost == 250 and p.buy[2] == 5 and #p.steps == 1)
-- owned materials are free, even two levels down
p = ns.Best({ shirt }, { bolt }, 5, prices({ [1] = 100, [2] = 50 }), function(id) return id == 1 and 10 or 0 end)
assert(p.cost == 0 and p.steps[1].recipe == bolt)
-- 3 points per skill-up: 5 points take 2 crafts, each point a third of the price
p = ns.Best({ shirt }, {}, 5, prices({ [2] = 30 }), none, 3)
assert(p.mains[1].times == 2 and p.perPoint == 10)
-- unbuyable material, and a cycle, give no plan rather than a hang
assert(not ns.Best({ shirt }, { bolt, r("Back", 1, 0, { { 2, 1 } }) }, 5, prices({}), none))
assert(ns.Items({ shirt }, { bolt })[1])
-- grey recipes are searched only for what feeds a coloured one
local grey = r("Grey", 9, 0, { { 90, 1 } })
assert(not ns.Items({ grey, shirt }, { grey, bolt, shirt })[90])
assert(ns.Items({ shirt }, { bolt })[1] and bolt.chance == 0)

-- owned materials weigh in at their sale value: using A's costs 90 a craft, buying B's costs 50
local one = function(id) return id == 7 and 100 or 0 end
p = ns.Best({ a, b }, {}, 5, prices({ [7] = 100, [8] = 50 }), one, 1, function(id) return id == 7 and 90 or 0 end)
assert(p.mains[1].recipe == b and p.cost == 250 and p.value == 0)
-- cheap enough to use
p = ns.Best({ a, b }, {}, 5, prices({ [7] = 100, [8] = 50 }), one, 1, function() return 10 end)
assert(p.mains[1].recipe == a and p.cost == 50 and p.value == 50 and p.took[7] == 5)
-- an owned intermediate worth more than making a new one is left to be sold
p = ns.Best({ shirt }, { bolt }, 5, prices({ [1] = 5 }), function(id) return id == 2 and 5 or 0 end, 1,
	function(id) return id == 2 and 100 or 0 end)
assert(p.cost == 50 and not p.took[2])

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
GetNumAuctionItems = function() return 1, 1 end
GetAuctionItemInfo = function() return "Linen Cloth", nil, 20, 1, 1, 1, 0, 0, 200 end
GetAuctionItemLink = function() return "|Hitem:2589:0|h" end

assert(loadfile("Skillflint.lua"))("Skillflint", ns)
local function event(...) scripts.OnEvent(nil, ...) end
local function tick() scripts.OnUpdate(nil, 1) end
event("ADDON_LOADED", "Skillflint")
event("TRADE_SKILL_SHOW") tick()
assert(label:find("Visit the auction house"), label)
AuctionFrame = frame()
event("AUCTION_HOUSE_SHOW") tick()
assert(queried == "Linen Cloth")
event("AUCTION_ITEM_LIST_UPDATE") tick()
-- phase 1: target + buy
assert(label:find("10x Bolt of Linen %(to 11%)") and label:find("20x Linen Cloth  200c") and not label:find("Craft"), label)
assert(SkillflintDB.ah == nil and SkillflintDB.vendor == nil) -- prices are never saved
SlashCmdList.SKILLFLINT("mult 3") tick()
assert(label:find("4x Bolt of Linen"), label)
event("GUILDBANKFRAME_OPENED") event("GUILDBANKBAGSLOTS_CHANGED") tick()
assert(not table.concat(logged):find("guild bank tab")) -- waits for the counts to settle
time = function() return os.time() + 3 end tick() -- the guild cloth is new: picked again
time = os.time
assert(table.concat(logged):find("guild bank tab 1: 1 kinds"))
assert(label:find("Grab from guild bank:|r\n  4x Linen Cloth") and label:find("Buy on auction:") and label:find("4x Linen Cloth  "), label)
bags = 4 event("BAG_UPDATE") tick() -- bought: the target stays, only the grab is left
assert(label:find("Grab from guild bank:") and not label:find("Buy on") and label:find("4x Bolt of Linen %(to 11%)"), label)
-- phase 2: everything in the bags
guildCloth, bags = 0, 8 event("GUILDBANKBAGSLOTS_CHANGED") tick()
assert(label:find("1. 4x Bolt of Linen") and not label:find("Grab") and not label:find("Buy"), label)
bags, rank = 6, 4 event("UNIT_SPELLCAST_SUCCEEDED", "player", "Bolt of Linen") event("BAG_UPDATE") tick()
assert(label:find("1. 3x Bolt of Linen") and label:find("%(to 11%)"), label)
-- every auction house visit searches again, then picks the target anew
queried = nil
event("AUCTION_HOUSE_CLOSED") event("AUCTION_HOUSE_SHOW") tick()
assert(queried == "Linen Cloth")
event("AUCTION_ITEM_LIST_UPDATE") tick()
assert(label:find("%(to 14%)"), label)
-- a colour change while crafting keeps the target; grey ends it
bags = 12 event("BAG_UPDATE") tick()
GetTradeSkillInfo = function() return "Bolt of Linen", "medium" end
event("TRADE_SKILL_UPDATE") tick()
local yellow = label
assert(yellow:find("Craft, in order"), yellow)
bags = 6 GetTradeSkillInfo = function() return "Bolt of Linen", "trivial" end
event("TRADE_SKILL_UPDATE") tick()
assert(label:find("No known recipe"), label)
GetTradeSkillInfo = function() return "Bolt of Linen", "optimal" end
event("TRADE_SKILL_UPDATE") tick()
-- mats gone: a new target
bags, time = 0, function() return os.time() + 5 end
event("BAG_UPDATE") tick()
assert(label:find("Buy on auction:"), label)
-- more cloth than the plan accounts for: pick again, once it has stayed for 2s
local clock = os.time() + 100
time = function() return clock end
event("BAG_UPDATE") tick()
local before = label
bags = 500 event("BAG_UPDATE") tick()
assert(label:find("%(to 14%)"), label)
clock = clock + 5 tick()
assert(label ~= before and label:find("Craft, in order"), label)
bags = 0
-- a new recipe picks the target anew: the old one is gone until its prices are known
GetTradeSkillInfo = function() return "Linen Belt", "optimal" end
GetTradeSkillReagentItemLink = function() return "|Hitem:2592:0|h" end
AuctionFrame = nil
event("TRADE_SKILL_UPDATE") tick()
assert(label:find("prices are missing"), label)
rank = 450 event("TRADE_SKILL_UPDATE") tick()
assert(hidden)
local all = table.concat(logged, "\n")
assert(all:find("new Tailoring recipe: Bolt of Linen") and all:find("Linen Cloth: 20 for sale, from 10c each") and all:find("guild bank tab 1: 1 kinds"), all)
GetMerchantNumItems = function() return 1 end
GetMerchantItemInfo = function() return "Coarse Thread", nil, 10, 1, -1, true end
GetMerchantItemLink = function() return "|Hitem:2320:0|h" end
event("MERCHANT_SHOW") event("MERCHANT_SHOW")
assert(logged[#logged]:find("vendor sells Coarse Thread for 10c") and not logged[#logged - 1]:find("Coarse"))
-- a vendor price redraws the open window, also when the item data arrives late
rank, label = 1, ""
GetMerchantItemInfo = function() return "Weak Flux", nil, 90, 1, -1, true end
GetMerchantItemLink = function() return "|Hitem:2880:0|h" end
event("MERCHANT_UPDATE") tick()
assert(label ~= "")
print("ok")
