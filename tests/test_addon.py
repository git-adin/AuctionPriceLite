"""Drive the AuctionPriceLite scan and market cache in offline Lua 5.1."""
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".tools"))
from lupa.lua51 import LuaRuntime


class AuctionPriceLiteTests(unittest.TestCase):
    def setUp(self):
        lua = LuaRuntime()
        lua.execute((ROOT / "tests/wow_mock.lua").read_text(encoding="utf-8"))
        lua.execute((ROOT / "AuctionPriceLite/Core.lua").read_text(encoding="utf-8"), "AuctionPriceLite")
        self.check = lua.execute
        self.check('Fire("ADDON_LOADED", "AuctionPriceLite"); EnterWorld()')

    def test_scan_requires_open_ready_auction_house_and_valid_market(self):
        self.check(r'''
            local scan = SlashCmdList.AUCTIONPRICELITE
            marketOpen = false
            scan("scan")
            assert(requests == 0 and messages[#messages]:find("Open the Auction House", 1, true))

            marketOpen, throttleReady = true, false
            scan("scan")
            assert(requests == 0 and messages[#messages]:find("Waiting for", 1, true))
            Advance(15)
            assert(requests == 0 and messages[#messages]:find("No full scan request was sent", 1, true))

            throttleReady, mode = true, 0
            EnterWorld()
            scan("scan")
            assert(requests == 0 and messages[#messages]:find("market is unavailable", 1, true))

            mode = 15
            EnterWorld()
            scan("scan")
            assert(requests == 1)
        ''')

    def test_completed_scan_replaces_snapshot_and_calculates_unit_prices(self):
        self.check(r'''
            local quote = AuctionPriceLite.GetItemPrice
            local low, average = quote(1)
            assert(low == 99 and average == nil)
            assert(select(1, AuctionPriceLite.GetScanTime()) == 100)

            rows = { {1, 2, 201}, {1, 3, 900}, {1, 50, 0}, {2, 4, 7}, {3, 0, 10} }
            SlashCmdList.AUCTIONPRICELITE("scan")
            Receive()
            assert(quote(1) == 99 and changeCount == 1)
            Tick()

            low, average = quote(1)
            assert(low == 101 and average == 1101 / 5)
            assert(quote(2) == 2 and quote(3) == nil)
            local timestamp, hasAverages, hasStock = AuctionPriceLite.GetScanTime()
            assert(timestamp == now and hasAverages and hasStock and changeCount == 2)

            local cost, found = AuctionPriceLite.GetItemCost(1, 3)
            assert(cost == 501 and found == 3)
            cost, found = AuctionPriceLite.GetItemCost(1, 6)
            assert(cost == nil and found == 5)
            cost, found = AuctionPriceLite.GetItemCost(3, 1)
            assert(cost == nil and found == 0)

            SlashCmdList.AUCTIONPRICELITE("scan")
            assert(requests == 1)
            assert(messages[#messages]:find("15:00", 1, true))
        ''')

    def test_cancel_timeout_and_changed_buffer_preserve_last_good_snapshot(self):
        self.check(r'''
            local quote = AuctionPriceLite.GetItemPrice
            local scan = SlashCmdList.AUCTIONPRICELITE
            rows = { {1, 1, 201} }

            scan("scan")
            Fire("AUCTION_HOUSE_CLOSED")
            Receive()
            Tick()
            assert(quote(1) == 99 and changeCount == 1)

            scan("scan")
            Advance(180)
            Receive()
            Tick()
            assert(quote(1) == 99 and changeCount == 1)
            assert(messages[#messages]:find("did not answer", 1, true))

            scan("scan")
            Receive()
            rows[2] = {2, 1, 12}
            Tick()
            assert(quote(1) == 99 and quote(2) == nil and changeCount == 1)
            assert(messages[#messages]:find("listing count changed", 1, true))
        ''')

    def test_busy_request_is_sent_once_when_ready_and_catches_a_late_reply(self):
        self.check(r'''
            local scan = SlashCmdList.AUCTIONPRICELITE
            local quote = AuctionPriceLite.GetItemPrice
            throttleReady = false
            scan("scan")
            Fire("REPLICATE_ITEM_LIST_UPDATE")
            Fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
            assert(requests == 0 and quote(1) == 99)
            Advance(5)
            throttleReady = true
            Fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
            Fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
            Advance(60)
            assert(requests == 1 and quote(1) == 99)
            assert(messages[#messages]:find("Still waiting", 1, true))
            scan("scan")
            assert(requests == 1)
            Advance(90)
            rows = { {1, 1, 201} }
            Receive()
            Tick()
            Advance(30)
            assert(quote(1) == 201 and changeCount == 2)
            assert(messages[#messages]:find("Scan complete", 1, true))
            scan("scan")
            assert(requests == 1 and messages[#messages]:find("12:00", 1, true))
        ''')

    def test_empty_reply_cannot_erase_prices_and_can_be_followed_by_a_valid_reply(self):
        self.check(r'''
            local scan = SlashCmdList.AUCTIONPRICELITE
            local quote = AuctionPriceLite.GetItemPrice
            scan("scan")
            Receive()
            Tick()
            assert(quote(1) == 99 and changeCount == 1)
            Advance(180)
            assert(quote(1) == 99 and AuctionPriceLiteDB.lastReplyForRequestAt == nil)
            assert(messages[#messages]:find("returned no listings", 1, true))

            scan("scan")
            Receive()
            rows = { {1, 1, 201} }
            Fire("REPLICATE_ITEM_LIST_UPDATE")
            Tick()
            assert(requests == 2 and quote(1) == 201 and changeCount == 2)
        ''')

    def test_closing_auction_house_cancels_a_queued_request(self):
        self.check(r'''
            throttleReady = false
            SlashCmdList.AUCTIONPRICELITE("scan")
            Fire("AUCTION_HOUSE_CLOSED")
            throttleReady = true
            Fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
            Advance(180)
            assert(requests == 0 and AuctionPriceLite.GetItemPrice(1) == 99)
        ''')

    def test_scan_trace_keeps_recent_attempts_and_records_late_events(self):
        self.check(r'''
            local command = SlashCmdList.AUCTIONPRICELITE
            command("trace")
            assert(messages[#messages]:find("No saved scan trace", 1, true))
            command("scan")
            for i = 1, 100 do Fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED") end
            Advance(60)
            Advance(120)
            local trace = AuctionPriceLiteDB.scanTraces[1]
            local entries = trace.entries
            assert(trace.market == "1:15:Horde" and trace.startedAt == 10000)
            assert(entries[1].message:find("Throttle ready", 1, true))
            assert(entries[2].message:find("Calling C_AuctionHouse.ReplicateItems", 1, true))
            assert(entries[3].message:find("call returned", 1, true))
            assert(entries[4].count == 100 and entries[4].message:find("dropped", 1, true))
            assert(entries[5].seconds == 60 and entries[6].seconds == 180)
            assert(entries[7].message:find("Timed out without", 1, true))
            Advance(5)
            rows = { {1, 1, 201} }
            Receive()
            Tick()
            assert(entries[8].seconds == 185 and entries[8].message:find("Buffer has 1 rows", 1, true))
            assert(AuctionPriceLite.GetItemPrice(1) == 99)
            command("trace")
            assert(messages[#messages]:find("+185s", 1, true))

            for i = 1, 5 do
                Advance(1)
                command("scan")
                Fire("PLAYER_LOGOUT")
            end
            assert(#AuctionPriceLiteDB.scanTraces == 5 and AuctionPriceLiteDB.scanTraces[1] ~= trace)
            command("trace 5")
            assert(messages[#messages]:find("Session ended", 1, true))

            command("scan")
            Receive()
            Tick()
            command("trace")
            assert(messages[#messages]:find("Saved 1 item prices from 1 rows", 1, true))
        ''')

    def test_scan_trace_distinguishes_other_calls_from_its_own(self):
        self.check(r'''
            function issecretvalue(value) return value == "secret" end
            function GetNetStats() return 0, 0, 30, 45 end
            function hooksecurefunc(target, key, callback)
                local original = target[key]
                target[key] = function()
                    original()
                    callback()
                end
            end
            Fire("ADDON_LOADED", "AuctionPriceLite")
            local command = SlashCmdList.AUCTIONPRICELITE
            C_AuctionHouse.ReplicateItems()
            Advance(8)
            command("scan")
            Advance(4)
            Fire("AUCTION_HOUSE_NEW_RESULTS_RECEIVED")
            Fire("AUCTION_HOUSE_SHOW_ERROR", 6)
            Fire("AUCTION_HOUSE_SHOW_ERROR", "secret")
            C_AuctionHouse.ReplicateItems()
            Advance(180)
            local messages = {}
            for _, entry in ipairs(AuctionPriceLiteDB.scanTraces[1].entries) do
                messages[entry.message] = entry.count
            end
            assert(messages["Another caller invoked ReplicateItems 8 seconds before this attempt."] == 1)
            assert(messages["Another caller invoked ReplicateItems in this session."] == 1)
            assert(messages["Regular Auction House results arrived."] == 1)
            assert(messages["The client reported Auction House error code 6."] == 1)
            assert(messages["The client reported an Auction House error."] == 1)
            assert(messages["Before request. Throttle ready; listings buffer 0 rows. Latency 30 ms home / 45 ms world."] == 1)
            assert(messages["At reply timeout. Throttle ready; listings buffer 0 rows. Latency 30 ms home / 45 ms world."] == 1)
            assert(requests == 3 and AuctionPriceLite.GetItemPrice(1) == 99)

            C_AuctionHouse.ReplicateItems = function() error("synthetic call failure") end
            command("scan")
            command("trace")
            assert(_G.messages[#_G.messages]:find("synthetic call failure", 1, true))
        ''')

    def test_tooltip_prices_only_the_quantity_available_at_each_tier(self):
        self.check(r'''
            function issecretvalue() return false end
            function SafeUnpack(args) return unpack(args) end
            local shift, stackSize, redraws = false, 20, 0
            IsShiftKeyDown = function() return shift end
            C_CurrencyInfo = { GetCoinTextureString = tostring }
            C_Container = {
                GetContainerItemInfo = function(bag, slot)
                    assert(bag == 0 and slot == 1)
                    return { itemID = 1, stackCount = stackSize }
                end,
            }
            local draw
            TooltipDataProcessor.AddTooltipPostCall = function(_, fn) draw = fn end
            Fire("ADDON_LOADED", "AuctionPriceLite")
            local data, info = { id = 1 }, { getterName = "GetBagItem", getterArgs = { 0, 1 } }
            GameTooltip = {
                GetPrimaryTooltipData = function() return data end,
                GetPrimaryTooltipInfo = function() return info end,
                IsShown = function() return true end,
                AddDoubleLine = function(self, left, right) self.lines[left] = right end,
                RebuildFromTooltipInfo = function(self)
                    redraws = redraws + 1
                    self.lines = {}
                    draw(self, data)
                end,
            }
            local tooltip = GameTooltip
            local function Scan(...)
                rows = { ... }
                SlashCmdList.AUCTIONPRICELITE("scan")
                Receive()
                Tick()
            end

            tooltip:RebuildFromTooltipInfo()
            assert(tooltip.lines["AH buyout (each)"] == "99 (20 for ~1980)")
            Scan({1, 999, 999 * 400}, {1, 1, 1})
            tooltip:RebuildFromTooltipInfo()
            assert(tooltip.lines["AH buyout (each)"] == "1 (20 for 7601) · 1 available")
            assert(not tooltip.lines["Buy 20"])
            shift = true
            Fire("MODIFIER_STATE_CHANGED", "LSHIFT", 1)
            assert(redraws == 3 and not tooltip.lines["Buy 20"])
            assert(tooltip.lines["AH buyout (each)"] == "1 (20 for 7601) · 1 available")
            assert(tooltip.lines["Buy 1,000"] == "399601 (~400 each)")
            assert(not tooltip.lines["Typical ask"])
            shift = false
            Fire("MODIFIER_STATE_CHANGED", "LSHIFT", 0)
            assert(not tooltip.lines["Buy 1,000"])
            assert(tooltip.lines["AH buyout (each)"] == "1 (20 for 7601) · 1 available")

            Fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
                { {itemKey = {itemID = 1}, minPrice = 7} })
            tooltip:RebuildFromTooltipInfo()
            assert(tooltip.lines["AH buyout (each)"] == "7 (20 for ~140)")
            assert(not tooltip.lines["Buy 20"])

            Fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
                { {itemKey = {itemID = 1}, minPrice = 8000} })
            tooltip:RebuildFromTooltipInfo()
            assert(tooltip.lines["AH buyout (each)"] == "8000 (20 for ~160000)")

            Advance(901)
            Scan({1, 2, 1000})
            shift = true
            tooltip:RebuildFromTooltipInfo()
            assert(tooltip.lines["AH buyout (each)"] == "500 (18 short for 20) · 2 available")
            assert(not tooltip.lines["Buy 1,000"])
            assert(not tooltip.lines["Typical ask"])
            Advance(86400)
            Scan({1, 10, 4000})
            Advance(86400)
            Scan({1, 10, 9000})
            tooltip:RebuildFromTooltipInfo()
            assert(tooltip.lines["Typical ask"] == "500 each")
            assert(AuctionPriceLite.GetTypicalAsk(1) == 500)
            Advance(7 * 86400)
            assert(AuctionPriceLite.GetTypicalAsk(1) == nil)
            tooltip:RebuildFromTooltipInfo()
            assert(not tooltip.lines["Typical ask"])

            info = { getterName = "GetBuybackItem", getterArgs = { 1 } }
            tooltip:RebuildFromTooltipInfo()
            assert(not tooltip.lines["Buy 20"])
            assert(tooltip.lines["AH buyout (each)"] == "900 · 10 available")

            Advance(901)
            Scan({1, 57, 57 * 270})
            info = { getterName = "GetBagItem", getterArgs = { 0, 1 } }
            stackSize, shift = 5, false
            tooltip:RebuildFromTooltipInfo()
            assert(tooltip.lines["AH buyout (each)"] == "270 (5 for 1350) · 57 available")
        ''')

    def test_market_switch_and_browse_quotes_keep_independent_snapshots(self):
        self.check(r'''
            local quote = AuctionPriceLite.GetItemPrice
            local function Browse()
                Fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {
                    { itemKey = { itemID = 1 }, minPrice = 120 },
                    { itemKey = { itemID = 4 }, minPrice = 1 },
                })
            end

            Browse()
            assert(quote(1) == 120 and quote(4) == nil and changeCount == 2)
            Browse()
            assert(changeCount == 2)

            faction = "Alliance"
            EnterWorld()
            assert(quote(1) == 75 and changeCount == 3)
            region = 2
            EnterWorld()
            assert(quote(1) == nil)
            Browse()
            assert(quote(1) == 120 and AuctionPriceLite.GetScanTime() == nil)
            region, faction = 1, "Horde"
            EnterWorld()
            assert(quote(1) == 120 and AuctionPriceLite.GetScanTime() == 100)
        ''')


if __name__ == "__main__":
    unittest.main()
