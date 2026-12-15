local addonName = ...
local auctionHouse = C_AuctionHouse
local events = CreateFrame("Frame")
local scanCooldown = 15 * 60
local readyTimeout = 15
local slowReplyAfter = 60
local replyTimeout = 180
local rowsPerFrame = 1000
local bulkQuantity = 1000
local scanHistoryDays = 7
local minTypicalDays = 3
local scanTraceLimit = 5
local pricedTooltips = {}
local database, marketKey, scan, scanButton
local timedOutScan
local callingReplicate, lastOtherReplicateAt
local pricesChanged = "AuctionPriceLite.PricesChanged"
local throttleSignals = {
    AUCTION_HOUSE_THROTTLED_SYSTEM_READY = "ready",
    AUCTION_HOUSE_THROTTLED_MESSAGE_SENT = "sent",
    AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED = "queued",
    AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED = "dropped",
    AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED = "response",
}
local auctionSignals = {
    AUCTION_HOUSE_NEW_RESULTS_RECEIVED = "Regular Auction House results arrived.",
    AUCTION_HOUSE_BROWSE_FAILURE = "The client reported a regular Auction House browse failure.",
    AUCTION_HOUSE_DISABLED = "The client reported that the Auction House was disabled.",
    AUCTION_HOUSE_SHOW_ERROR = "The client reported an Auction House error.",
}

local function CurrentSnapshot()
    return database and marketKey and database.snapshots[marketKey]
end

local function ScanDay(timestamp)
    return math.floor(timestamp / 86400)
end

local function KeepScanMedians(market, timestamp, medians)
    local previous = database.snapshots[market]
    local today = ScanDay(timestamp)
    local history = {}
    for day, prices in pairs(previous and previous.dailyMedians or {}) do
        if day > today - scanHistoryDays and day < today then
            history[day] = prices
        end
    end
    history[today] = medians
    return history
end

local function TypicalAsk(snapshot, itemID)
    if not snapshot.dailyMedians then return end
    local today = ScanDay(GetServerTime())
    local samples = {}
    for day, prices in pairs(snapshot.dailyMedians) do
        local price = prices[itemID]
        if price and day > today - scanHistoryDays and day <= today then
            samples[#samples + 1] = price
        end
    end
    if #samples < minTypicalDays then return end
    table.sort(samples)
    return (samples[math.floor((#samples + 1) / 2)] + samples[math.ceil((#samples + 1) / 2)]) / 2
end

local function MedianTierPrice(tiers, quantity)
    local lowerMiddle = math.floor((quantity + 1) / 2)
    local upperMiddle = math.ceil((quantity + 1) / 2)
    local cumulative, lowerPrice = 0, nil
    for _, tier in ipairs(tiers) do
        cumulative = cumulative + tier[2]
        if cumulative >= lowerMiddle then lowerPrice = lowerPrice or tier[1] end
        if cumulative >= upperMiddle then return (lowerPrice + tier[1]) / 2 end
    end
end

-- Prices are in copper. Older snapshots and lookup-only items lack a full-scan average.
AuctionPriceLite = {
    GetTypicalAsk = function(itemID)
        local snapshot = CurrentSnapshot()
        if snapshot then return TypicalAsk(snapshot, itemID) end
    end,
    GetItemPrice = function(itemID)
        local snapshot = CurrentSnapshot()
        if not snapshot then return end
        return snapshot.prices[itemID], snapshot.averages and snapshot.averages[itemID]
    end,
    GetScanTime = function()
        local snapshot = CurrentSnapshot()
        if not snapshot then return end
        return snapshot.scannedAt, snapshot.averages ~= nil, snapshot.stock ~= nil
    end,
    -- Return the cost in copper and the quantity found, capped at the request.
    -- No return values means the active market has no quantity data yet.
    GetItemCost = function(itemID, quantity)
        local snapshot = CurrentSnapshot()
        if not snapshot or not snapshot.stock then return end
        if type(quantity) ~= "number" or quantity <= 0 or quantity >= math.huge
            or quantity ~= math.floor(quantity) then return end

        local tiers = snapshot.stock[itemID]
        if not tiers then return nil, 0 end
        local cost, found = 0, 0
        for _, tier in ipairs(tiers) do
            local take = math.min(quantity - found, tier[2])
            cost = cost + tier[1] * take
            found = found + take
            if found == quantity then return cost, found end
        end
        return nil, found
    end,
}

local function Print(message)
    DEFAULT_CHAT_FRAME:AddMessage("|cff62d6bbAuctionPriceLite|r " .. message)
end

local function TraceScan(message, group, attempt)
    attempt = attempt or scan
    local existing = group and attempt.traceGroups[group]
    if existing then
        existing.count = existing.count + 1
        return
    end
    local entry = {
        seconds = GetServerTime() - attempt.trace.startedAt,
        message = message,
        count = 1,
    }
    local entries = attempt.trace.entries
    entries[#entries + 1] = entry
    if group then attempt.traceGroups[group] = entry end
end

local function TraceClientState(phase, throttleReady)
    local bufferRows = auctionHouse.GetNumReplicateItems()
    local summary = ("%s. Throttle %s; listings buffer %s rows."):format(phase,
        throttleReady and "ready" or "busy", tostring(bufferRows))
    if GetNetStats then
        local _, _, home, world = GetNetStats()
        summary = summary .. (" Latency %s ms home / %s ms world."):format(tostring(home), tostring(world))
    end
    TraceScan(summary)
end

-- The API has no request token. This hook only observes other calls in this client session.
local function OnReplicateItems()
    if callingReplicate then return end
    lastOtherReplicateAt = GetServerTime()
    local attempt = scan or timedOutScan
    if attempt then
        TraceScan("Another caller invoked ReplicateItems in this session.", "otherReplicate", attempt)
    end
end

local function PrintScanTrace(number)
    local traces = database.scanTraces or {}
    local trace = traces[#traces - number + 1]
    if not trace then
        Print("No saved scan trace at that position. Run Scan Prices to record an attempt.")
        return
    end
    Print(("Scan trace %d · %s · %s"):format(number, date("%Y-%m-%d %H:%M:%S", trace.startedAt), trace.market))
    for _, entry in ipairs(trace.entries) do
        local suffix = entry.count > 1 and (" (×%d)"):format(entry.count) or ""
        Print(("+%ds %s%s"):format(entry.seconds, entry.message, suffix))
    end
end

local function CooldownRemaining(now)
    local lastRequest = database and database.lastReplyForRequestAt
    return lastRequest and math.max(0, lastRequest + scanCooldown - now) or 0
end

local function FormatCooldown(remaining)
    return ("%d:%02d"):format(math.floor(remaining / 60), remaining % 60)
end

local function RefreshScanButton(button, elapsed)
    if elapsed then
        button.cooldownElapsed = button.cooldownElapsed + elapsed
        if button.cooldownElapsed < 0.2 then return end
    end
    button.cooldownElapsed = 0

    local remaining = CooldownRemaining(GetServerTime())
    if not scan and remaining > 0 then
        local label = "Scan in " .. FormatCooldown(remaining)
        if button:GetText() ~= label then button:SetText(label) end
        if not elapsed then
            button:Disable()
            button:SetScript("OnUpdate", RefreshScanButton)
        end
        return
    end

    button:SetScript("OnUpdate", nil)
    if scan then
        button:Disable()
        button:SetText(scan.requestedAt and not scan.slow and "Scanning..." or "Waiting...")
    else
        button:Enable()
        button:SetText("Scan Prices")
    end
end

local function StopScan(outcome)
    TraceScan(outcome)
    scan = nil
    events:SetScript("OnUpdate", nil)
    if scanButton then RefreshScanButton(scanButton) end
end

local function ProcessRows()
    local total = auctionHouse.GetNumReplicateItems()
    if total ~= scan.total then
        StopScan(("Listing count changed from %d to %s after reading %d rows."):format(
            scan.total, tostring(total), scan.nextRow))
        Print("The Auction House listing count changed during the scan. Try again when the cooldown ends.")
        return
    end

    local stop = math.min(scan.nextRow + rowsPerFrame, scan.total)
    for index = scan.nextRow, stop - 1 do
        local _, _, quantity, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID =
            auctionHouse.GetReplicateItemInfo(index)
        if buyout and buyout > 0 and quantity and quantity > 0 and itemID and itemID > 0 then
            local minimum = scan.prices[itemID]
            -- The API returns the total stack buyout in copper.
            local rate = buyout / quantity
            local unitPrice = math.ceil(rate)
            local volume = scan.volume[itemID]
            if volume then
                volume.buyout = volume.buyout + buyout
                volume.quantity = volume.quantity + quantity
            else
                volume = { buyout = buyout, quantity = quantity, rates = {} }
                scan.volume[itemID] = volume
            end
            volume.rates[rate] = (volume.rates[rate] or 0) + quantity
            if not minimum then
                scan.items = scan.items + 1
            end
            if not minimum or unitPrice < minimum then
                scan.prices[itemID] = unitPrice
            end
        elseif buyout ~= 0 then
            scan.skipped = scan.skipped + 1
        end
    end
    scan.nextRow = stop
    if stop < scan.total then return end

    if scan.skipped > 0 and scan.items == 0 then
        Print("The scan returned incomplete prices. Try again when the cooldown ends.")
        StopScan(("Incomplete scan. Skipped %d of %d rows."):format(scan.skipped, scan.total))
    else
        local averages, stock, medians = {}, {}, {}
        for itemID, volume in pairs(scan.volume) do
            averages[itemID] = volume.buyout / volume.quantity
            local tiers = {}
            for rate, quantity in pairs(volume.rates) do
                tiers[#tiers + 1] = { rate, quantity }
            end
            table.sort(tiers, function(a, b) return a[1] < b[1] end)
            stock[itemID] = tiers
            medians[itemID] = MedianTierPrice(tiers, volume.quantity)
        end
        database.snapshots[scan.market] = {
            prices = scan.prices,
            averages = averages,
            stock = stock,
            dailyMedians = KeepScanMedians(scan.market, scan.receivedAt, medians),
            count = scan.items,
            scannedAt = scan.receivedAt,
        }
        Print(("Scan complete. Recorded prices for %d items."):format(scan.items))
        if scan.skipped > 0 then
            Print(("Skipped %d incomplete listings."):format(scan.skipped))
        end
        StopScan(("Saved %d item prices from %d rows. Skipped %d."):format(scan.items, scan.total, scan.skipped))
        EventRegistry:TriggerEvent(pricesChanged)
    end
end

local function SendScan()
    local pending = scan
    if not pending or pending.requestedAt or not auctionHouse.IsThrottledMessageSystemReady() then return end
    pending.requestedAt = GetServerTime()
    if scanButton then RefreshScanButton(scanButton) end
    Print("Full scan requested. Keep the Auction House open.")
    C_Timer.After(slowReplyAfter, function()
        if scan ~= pending or pending.receivedAt then return end
        TraceScan("Still waiting for listings.")
        pending.slow = true
        if scanButton then RefreshScanButton(scanButton) end
        Print("Still waiting for the Auction House. Keep the window open for up to 2 more minutes.")
    end)
    C_Timer.After(replyTimeout, function()
        if scan ~= pending or pending.receivedAt then return end
        TraceClientState("At reply timeout", auctionHouse.IsThrottledMessageSystemReady())
        timedOutScan = pending
        if pending.emptyReply then
            StopScan("Timed out after receiving only empty listings.")
            Print("The Auction House returned no listings. Kept your saved prices.")
        else
            StopScan("Timed out without a listings reply.")
            Print("The Auction House did not answer the full scan within 3 minutes. Kept your saved prices.")
        end
    end)
    TraceClientState("Before request", true)
    TraceScan("Calling C_AuctionHouse.ReplicateItems.")
    callingReplicate = true
    local ok, problem = pcall(auctionHouse.ReplicateItems)
    callingReplicate = false
    if not ok then
        if scan == pending then
            local detail = not issecretvalue(problem) and type(problem) == "string" and problem or "Details unavailable"
            StopScan("ReplicateItems raised a Lua error: " .. detail:sub(1, 240))
            Print("The full scan API raised an error. Use /aplite trace for details.")
        end
        return
    end
    if scan == pending then TraceScan("ReplicateItems call returned.") end
end

local function StartScan()
    if scan then
        Print("A scan is already running.")
        return
    end
    if not AuctionHouseFrame or not AuctionHouseFrame:IsVisible() then
        Print("Open the Auction House first.")
        return
    end
    if not marketKey then
        Print("The character's auction market is unavailable.")
        return
    end
    local now = GetServerTime()
    local remaining = CooldownRemaining(now)
    if remaining > 0 then
        if scanButton then RefreshScanButton(scanButton) end
        Print("Full scan available in " .. FormatCooldown(remaining) .. ".")
        return
    end
    local trace = { startedAt = now, market = marketKey, entries = {} }
    database.scanTraces = database.scanTraces or {}
    local traces = database.scanTraces
    traces[#traces + 1] = trace
    if #traces > scanTraceLimit then table.remove(traces, 1) end
    local pending = { market = marketKey, trace = trace, traceGroups = {} }
    timedOutScan = nil
    scan = pending
    if lastOtherReplicateAt and now - lastOtherReplicateAt <= scanCooldown then
        TraceScan(("Another caller invoked ReplicateItems %d seconds before this attempt."):format(now - lastOtherReplicateAt))
    end
    SendScan()
    if pending.requestedAt then return end
    TraceScan("Waiting for the Auction House throttle to be ready.")
    if scanButton then RefreshScanButton(scanButton) end
    Print("Waiting for the Auction House to accept a scan request.")
    C_Timer.After(readyTimeout, function()
        if scan == pending and not pending.requestedAt then
            SendScan()
        end
        if scan == pending and not pending.requestedAt then
            StopScan("Timed out waiting for the throttle. No scan request sent.")
            Print("The Auction House stayed busy. No full scan request was sent.")
        end
    end)
end

local function ReceiveScan()
    if not scan and timedOutScan then
        local total = auctionHouse.GetNumReplicateItems()
        TraceScan(("Shared listings update after timeout. Buffer has %s rows."):format(tostring(total)),
            "late", timedOutScan)
        return
    end
    -- The client also fires this event when individual replicated items finish loading.
    -- A full scan needs only the first notification to start reading the listing buffer.
    if not scan or not scan.requestedAt or scan.receivedAt then return end

    local total = auctionHouse.GetNumReplicateItems()
    if not total or total <= 0 then
        TraceScan(("Listings update returned %s rows."):format(tostring(total)), "empty")
        scan.emptyReply = true
        return
    end
    TraceScan(("Listings update returned %d rows."):format(total))
    scan.receivedAt = GetServerTime()
    scan.slow = nil
    if scanButton then RefreshScanButton(scanButton) end
    database.lastReplyForRequestAt = scan.requestedAt
    scan.total = total
    scan.nextRow = 0
    scan.prices = {}
    scan.volume = {}
    scan.items = 0
    scan.skipped = 0
    events:SetScript("OnUpdate", ProcessRows)
end

local function CreateScanButton()
    local searchBar = AuctionHouseFrame and AuctionHouseFrame.SearchBar
    if scanButton or not searchBar or not searchBar.FilterButton then return end
    scanButton = CreateFrame("Button", nil, searchBar, "UIPanelButtonTemplate")
    scanButton:SetSize(90, 22)
    scanButton:SetPoint("RIGHT", searchBar.FilterButton, "LEFT", -7, 0)
    scanButton:SetScript("OnClick", StartScan)
    scanButton:SetScript("OnShow", RefreshScanButton)
    RefreshScanButton(scanButton)
end

local function SaveLookupPrice(itemID, price)
    if itemID <= 0 or not price or price <= 0 then return end
    local snapshot = database.snapshots[marketKey]
    if not snapshot then
        snapshot = { prices = {}, count = 0 }
        database.snapshots[marketKey] = snapshot
    end
    local previous = snapshot.prices[itemID]
    if previous == price then return end
    if not previous then
        snapshot.count = snapshot.count + 1
    end
    snapshot.prices[itemID] = price
    return true
end

local function SaveBrowsePrices(results)
    local changed
    for _, result in ipairs(results) do
        local info = auctionHouse.GetItemKeyInfo(result.itemKey)
        -- Commodity browse prices are per-unit buyouts. Other rows can include bids.
        if info and info.isCommodity then
            changed = SaveLookupPrice(result.itemKey.itemID, result.minPrice) or changed
        end
    end
    return changed
end

local function SaveItemSearchPrice(event, key)
    local minimum
    if event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED" then
        for index = 1, auctionHouse.GetNumCommoditySearchResults(key) do
            local result = auctionHouse.GetCommoditySearchResultInfo(key, index)
            local price = result and result.unitPrice
            if price and price > 0 and (not minimum or price < minimum) then
                minimum = price
            end
        end
        return SaveLookupPrice(key, minimum)
    else
        for index = 1, auctionHouse.GetNumItemSearchResults(key) do
            local result = auctionHouse.GetItemSearchResultInfo(key, index)
            -- Forever's item search returns the per-item buyout shown on the Sell tab.
            local price = result and result.buyoutAmount
            if price and price > 0 and result.quantity > 0 and (not minimum or price < minimum) then
                minimum = price
            end
        end
        return SaveLookupPrice(key.itemID, minimum)
    end
end

local function GetHoveredStackCount(tooltip, itemID)
    local info = tooltip:GetPrimaryTooltipInfo()
    if issecretvalue(info) or not info then return end
    if issecretvalue(info.getterName) or info.getterName ~= "GetBagItem" then return end

    local args = info.getterArgs
    if issecretvalue(args) or not args then return end
    local bag, slot = SafeUnpack(args)
    if issecretvalue(bag) or issecretvalue(slot) or type(bag) ~= "number" or type(slot) ~= "number" then return end

    local item = C_Container.GetContainerItemInfo(bag, slot)
    if issecretvalue(item) or not item or issecretvalue(item.itemID) or item.itemID ~= itemID then return end
    return item.stackCount
end

local function FormatPrice(copper)
    return C_CurrencyInfo.GetCoinTextureString(math.floor(copper + 0.5))
end

local function AddBulkPrices(tooltip, snapshot, itemID)
    local bulkCost = AuctionPriceLite.GetItemCost(itemID, bulkQuantity)
    if bulkCost then
        tooltip:AddDoubleLine("Buy 1,000", ("%s (~%s each)"):format(FormatPrice(bulkCost),
            FormatPrice(bulkCost / bulkQuantity)))
    end
    local typical = TypicalAsk(snapshot, itemID)
    if typical then tooltip:AddDoubleLine("Typical ask", FormatPrice(typical) .. " each") end
end

local function AddTooltipPrice(tooltip, data)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    if not data or issecretvalue(data) or issecretvalue(data.id) or type(data.id) ~= "number" then return end
    if tooltip:GetPrimaryTooltipData() ~= data then return end
    local snapshot = CurrentSnapshot()
    local price = snapshot and snapshot.prices[data.id]
    if not price then return end

    local text = FormatPrice(price)
    local tiers = snapshot.stock and snapshot.stock[data.id]
    local cheapest = tiers and tiers[1]
    -- A newer lookup can replace the unit price without replacing the scanned stock.
    local matchesScan = cheapest and math.ceil(cheapest[1]) == price
    local quantity = GetHoveredStackCount(tooltip, data.id)
    if not issecretvalue(quantity) and quantity and quantity > 1 then
        if matchesScan then
            local cost, found = AuctionPriceLite.GetItemCost(data.id, quantity)
            if cost then
                text = ("%s (%d for %s)"):format(text, quantity, FormatPrice(cost))
            else
                text = ("%s (%d short for %d)"):format(text, quantity - found, quantity)
            end
        else
            text = ("%s (%d for ~%s)"):format(text, quantity, FormatPrice(price * quantity))
        end
    end
    if matchesScan then
        text = ("%s · %d available"):format(text, cheapest[2])
    end
    tooltip:AddDoubleLine("AH buyout (each)", text, 0.39, 0.84, 0.73, 1, 1, 1)
    if snapshot.stock then
        pricedTooltips[tooltip] = data
        if IsShiftKeyDown() then AddBulkPrices(tooltip, snapshot, data.id) end
    end
end

local function HandleSlashCommand(input)
    local command = input:match("^%s*(.-)%s*$"):lower()
    local traceNumber = command:match("^trace%s+([1-5])$")
    if command == "scan" then
        StartScan()
    elseif command == "trace" or traceNumber then
        PrintScanTrace(tonumber(traceNumber) or 1)
    elseif command == "status" then
        local snapshot = CurrentSnapshot()
        if snapshot and snapshot.scannedAt then
            Print(("%d saved item prices. Last full scan %s."):format(snapshot.count, date("%Y-%m-%d %H:%M", snapshot.scannedAt)))
        elseif snapshot then
            Print(("%d item prices saved from Auction House lookups."):format(snapshot.count))
        else
            Print("No saved prices for this market. Click Scan Prices or open an item in Auction House results.")
        end
    else
        Print("/aplite scan starts a scan. /aplite status shows the last scan time. /aplite trace shows the last attempt.")
    end
end

events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("MODIFIER_STATE_CHANGED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_LOGOUT")
events:RegisterEvent("AUCTION_HOUSE_SHOW")
events:RegisterEvent("AUCTION_HOUSE_CLOSED")
for event in pairs(throttleSignals) do events:RegisterEvent(event) end
for event in pairs(auctionSignals) do events:RegisterEvent(event) end
events:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
events:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
events:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED")
events:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
events:RegisterEvent("COMMODITY_SEARCH_RESULTS_ADDED")
events:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
events:RegisterEvent("ITEM_SEARCH_RESULTS_ADDED")
events:SetScript("OnEvent", function(_, event, argument)
    if event == "ADDON_LOADED" then
        if argument == addonName then
            AuctionPriceLiteDB = AuctionPriceLiteDB or { snapshots = {} }
            database = AuctionPriceLiteDB
            if hooksecurefunc then hooksecurefunc(auctionHouse, "ReplicateItems", OnReplicateItems) end
            TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, AddTooltipPrice)
            SLASH_AUCTIONPRICELITE1 = "/aplite"
            SlashCmdList.AUCTIONPRICELITE = HandleSlashCommand
        end
        if argument == addonName or argument == "Blizzard_AuctionHouseUI" then
            CreateScanButton()
        end
    elseif event == "MODIFIER_STATE_CHANGED" then
        if argument == "LSHIFT" or argument == "RSHIFT" then
            for tooltip, data in pairs(pricedTooltips) do
                if tooltip:IsShown() then
                    local current = tooltip:GetPrimaryTooltipData()
                    if not issecretvalue(current) and current == data then
                        tooltip:RebuildFromTooltipInfo()
                    end
                end
            end
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        local previousMarket = marketKey
        local region = GetCurrentRegion()
        local mode = C_GameRules.GetCurrentGameModeRecordID()
        local faction = UnitFactionGroup("player")
        if region and region > 0 and mode and mode > 0 and faction then
            marketKey = region .. ":" .. mode .. ":" .. faction
        else
            marketKey = nil
        end
        if previousMarket ~= marketKey then
            timedOutScan = nil
            if scan then StopScan("Market changed before the scan finished.") end
            EventRegistry:TriggerEvent(pricesChanged)
        end
    elseif event == "AUCTION_HOUSE_SHOW" then
        CreateScanButton()
    elseif event == "AUCTION_HOUSE_CLOSED" then
        timedOutScan = nil
        if scan then
            StopScan("Auction House closed before the scan finished.")
            Print("Scan canceled because the Auction House closed.")
        end
    elseif event == "PLAYER_LOGOUT" then
        if scan then StopScan("Session ended before the scan finished.") end
    elseif throttleSignals[event] then
        local attempt = scan or timedOutScan
        if attempt then TraceScan("Shared AH throttle signal: " .. throttleSignals[event], event, attempt) end
        if event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then SendScan() end
    elseif auctionSignals[event] then
        local attempt = scan or timedOutScan
        if attempt then
            local message = auctionSignals[event]
            if event == "AUCTION_HOUSE_SHOW_ERROR" and not issecretvalue(argument) and type(argument) == "number" then
                message = ("The client reported Auction House error code %d."):format(argument)
            end
            TraceScan(message, message, attempt)
        end
    elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
        ReceiveScan()
    elseif database and marketKey and AuctionHouseFrame and AuctionHouseFrame:IsVisible() then
        local changed
        if event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
            changed = SaveBrowsePrices(auctionHouse.GetBrowseResults())
        elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
            changed = SaveBrowsePrices(argument)
        elseif argument then
            changed = SaveItemSearchPrice(event, argument)
        end
        if changed then EventRegistry:TriggerEvent(pricesChanged) end
    end
end)
