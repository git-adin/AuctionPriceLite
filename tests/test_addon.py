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
            assert(requests == 0 and messages[#messages]:find("Auction House is busy", 1, true))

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
            Advance(60)
            Receive()
            Tick()
            assert(quote(1) == 99 and changeCount == 1)
            assert(messages[#messages]:find("No scan response", 1, true))

            scan("scan")
            Receive()
            rows[2] = {2, 1, 12}
            Tick()
            assert(quote(1) == 99 and quote(2) == nil and changeCount == 1)
            assert(messages[#messages]:find("listing count changed", 1, true))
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
            assert(tooltip.lines["AH buyout (each)"] == "7 (20 for 7601)")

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
            Advance(7 * 86400)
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
