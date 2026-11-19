local frames = {}
local scanRequested = false
local timers = {}

messages = {}
rows = {}
now = 10000
region, mode, faction = 1, 15, "Horde"
changeCount = 0
requests = 0
marketOpen, throttleReady = true, true

function CreateFrame()
    local frame = { events = {}, scripts = {} }
    function frame:RegisterEvent(event) self.events[event] = true end
    function frame:SetScript(event, callback) self.scripts[event] = callback end
    frames[#frames + 1] = frame
    return frame
end

function Fire(event, ...)
    for _, frame in ipairs(frames) do
        if frame.events[event] then frame.scripts.OnEvent(frame, event, ...) end
    end
end

function Tick()
    for _, frame in ipairs(frames) do
        if frame.scripts.OnUpdate then frame.scripts.OnUpdate(frame, 0.05) end
    end
end

function Advance(seconds)
    now = now + seconds
    for _, timer in ipairs(timers) do
        if timer.callback and timer.due <= now then
            local callback = timer.callback
            timer.callback = nil
            callback()
        end
    end
end

function Receive()
    assert(scanRequested, "Scan response needs a preceding request")
    scanRequested = false
    Fire("REPLICATE_ITEM_LIST_UPDATE")
end

function EnterWorld()
    Fire("PLAYER_ENTERING_WORLD")
end

AuctionHouseFrame = { IsVisible = function() return marketOpen end }
C_GameRules = { GetCurrentGameModeRecordID = function() return mode end }
C_Timer = {
    After = function(delay, callback)
        timers[#timers + 1] = { due = now + delay, callback = callback }
    end,
}
C_AuctionHouse = {
    IsThrottledMessageSystemReady = function() return throttleReady end,
    ReplicateItems = function()
        scanRequested = true
        requests = requests + 1
    end,
    GetNumReplicateItems = function() return #rows end,
    GetReplicateItemInfo = function(index)
        local row = rows[index + 1]
        return nil, nil, row[2], nil, nil, nil, nil, nil, nil, row[3],
            nil, nil, nil, nil, nil, nil, row[1]
    end,
    GetItemKeyInfo = function(key) return { isCommodity = key.itemID ~= 4 } end,
}
EventRegistry = {
    TriggerEvent = function(_, name)
        assert(name == "AuctionPriceLite.PricesChanged")
        changeCount = changeCount + 1
    end,
}
DEFAULT_CHAT_FRAME = {
    AddMessage = function(_, message) messages[#messages + 1] = message end,
}
GetServerTime = function() return now end
GetCurrentRegion = function() return region end
UnitFactionGroup = function() return faction end
date = os.date
SlashCmdList = {}
Enum = { TooltipDataType = { Item = 0 } }
TooltipDataProcessor = { AddTooltipPostCall = function() end }

AuctionPriceLiteDB = { snapshots = {
    ["1:15:Horde"] = { prices = { [1] = 99 }, count = 1, scannedAt = 100 },
    ["1:15:Alliance"] = { prices = { [1] = 75 }, count = 1 },
} }
