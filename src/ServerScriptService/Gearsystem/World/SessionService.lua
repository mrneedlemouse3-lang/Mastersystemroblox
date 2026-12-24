-- Server-side adapter between Roblox RemoteEvents and SessionManager.
-- House records and access checks are supplied by trusted server code. Clients
-- never submit a UserId or game player-count; those values come from Player
-- and the server-owned game catalog, respectively.

local World = script.Parent
local SessionManager = require(World:WaitForChild("SessionManager"))

local SessionService = {}
SessionService.__index = SessionService

local MAX_SAFE_INTEGER = 9007199254740991

local function validUserId(value)
    return type(value) == "number"
        and value == value
        and value % 1 == 0
        and value >= 1
        and value <= MAX_SAFE_INTEGER
end

local REQUIRED_REMOTES = {
    "StartSession",
    "JoinPlayer2",
    "WatchHouse",
    "SubmitInput",
    "LeaveSession",
    "SessionUpdate",
    "RequestResult",
}

local function isRemoteSignal(remote)
    return remote ~= nil
        and remote.OnServerEvent ~= nil
        and type(remote.OnServerEvent.Connect) == "function"
        and type(remote.FireClient) == "function"
end

local function isRemoteFunction(remote)
    return remote ~= nil and type(remote.InvokeClient) == "function"
end

function SessionService.new(options)
    assert(type(options) == "table", "Session service options are required")
    assert(options.players ~= nil
        and type(options.players.GetPlayerByUserId) == "function"
        and type(options.players.GetPlayers) == "function",
        "Roblox Players service is required")
    assert(type(options.resolveHouse) == "function",
        "Server house resolver is required")
    assert(type(options.resolveGame) == "function",
        "Server game catalog resolver is required")
    assert(type(options.canAccessHouse) == "function",
        "Server house access/proximity check is required")
    assert(type(options.getServerTimeNow) == "function",
        "Server-synchronized getServerTimeNow callback is required")
    assert(type(options.remotes) == "table", "Session remotes are required")

    for _, remoteName in ipairs(REQUIRED_REMOTES) do
        assert(isRemoteSignal(options.remotes[remoteName]),
            "Missing or invalid session remote: " .. remoteName)
    end

    local self = setmetatable({}, SessionService)
    self.players = options.players
    self.resolveHouse = options.resolveHouse
    self.resolveGame = options.resolveGame
    self.canAccessHouse = options.canAccessHouse
    self.getServerTimeNow = options.getServerTimeNow
    self.inputHistoryCapacity = options.inputHistoryCapacity
    self.remotes = options.remotes
    self.replaySnapshotRemote = options.replaySnapshotRemote
        or options.remotes.GetReplaySnapshot
    self.replaySnapshotCooldownSeconds =
        options.replaySnapshotCooldownSeconds or 2
    assert(type(self.replaySnapshotCooldownSeconds) == "number"
        and self.replaySnapshotCooldownSeconds > 0
        and self.replaySnapshotCooldownSeconds < math.huge
        and self.replaySnapshotCooldownSeconds == self.replaySnapshotCooldownSeconds,
        "replaySnapshotCooldownSeconds must be a finite positive number")
    self.lastReplaySnapshotAtByUserId = {}
    if self.replaySnapshotRemote ~= nil then
        assert(isRemoteFunction(self.replaySnapshotRemote),
            "GetReplaySnapshot must be a RemoteFunction")
    end
    self.replaySnapshotCallback = nil
    self.connections = {}
    self.started = false

    self.sessionManager = SessionManager.new({
        isHouseOwner = function(houseId, userId)
            local player = self:_getPlayer(userId)
            local house = self:_getHouse(houseId)
            return player ~= nil
                and house ~= nil
                and house.ownerUserId == userId
                and self:_canAccessHouse(player, house)
        end,
        resolveGame = self.resolveGame,
        getServerTimeNow = self.getServerTimeNow,
        inputHistoryCapacity = self.inputHistoryCapacity,
        canJoinPlayer2 = function(houseId, userId)
            local player = self:_getPlayer(userId)
            local house = self:_getHouse(houseId)
            return player ~= nil and house ~= nil
                and self:_canAccessHouse(player, house)
        end,
        canWatchHouse = function(houseId, userId)
            local player = self:_getPlayer(userId)
            local house = self:_getHouse(houseId)
            return player ~= nil and house ~= nil
                and self:_canAccessHouse(player, house)
        end,
    })

    return self
end

function SessionService:_getPlayer(userId)
    local ok, player = pcall(function()
        return self.players:GetPlayerByUserId(userId)
    end)
    if not ok then
        return nil
    end
    return player
end

function SessionService:_getHouse(houseId)
    if type(houseId) ~= "string" then
        return nil
    end
    local ok, house = pcall(self.resolveHouse, houseId)
    if not ok or type(house) ~= "table" or house.id ~= houseId then
        return nil
    end
    return house
end

function SessionService:_canAccessHouse(player, house)
    local ok, allowed = pcall(self.canAccessHouse, player, house)
    return ok and allowed == true
end

function SessionService:_connect(signal, callback)
    local connected, connection = pcall(function()
        return signal:Connect(callback)
    end)
    if not connected or connection == nil
        or type(connection.Disconnect) ~= "function" then
        return false, "remote_connection_failed"
    end
    table.insert(self.connections, connection)
    return true
end

function SessionService:_disconnectConnections()
    for _, connection in ipairs(self.connections) do
        pcall(function()
            connection:Disconnect()
        end)
    end
    table.clear(self.connections)
end

function SessionService:_unbindReplaySnapshot()
    if self.replaySnapshotRemote ~= nil
        and self.replaySnapshotCallback ~= nil then
        pcall(function()
            if self.replaySnapshotRemote.OnServerInvoke
                == self.replaySnapshotCallback then
                self.replaySnapshotRemote.OnServerInvoke = nil
            end
        end)
        self.replaySnapshotCallback = nil
    end
end

function SessionService:_sendResult(player, operation, succeeded, value)
    pcall(function()
        self.remotes.RequestResult:FireClient(
            player, operation, succeeded, value
        )
    end)
end

function SessionService:_emitHouse(houseId, eventData)
    local snapshot = self.sessionManager:getSnapshot(houseId)
    local house = self:_getHouse(houseId)
    local ok, recipients = pcall(function()
        return self.players:GetPlayers()
    end)
    if not ok or type(recipients) ~= "table" then
        return
    end

    for _, recipient in ipairs(recipients) do
        local role = self.sessionManager:getRole(houseId, recipient.UserId)
        local canWatch = house ~= nil and self:_canAccessHouse(recipient, house)
        if role ~= nil or canWatch then
            pcall(function()
                self.remotes.SessionUpdate:FireClient(
                    recipient, houseId, eventData, snapshot
                )
            end)
        end
    end
end

function SessionService:_handleStart(player, houseId, gameId)
    local succeeded, result = self.sessionManager:startSession(
        houseId, player.UserId, gameId
    )
    if succeeded then
        self:_emitHouse(houseId, {
            eventType = "session_started",
            snapshot = result,
        })
    end
    self:_sendResult(player, "start", succeeded, result)
end

function SessionService:_handleJoinPlayer2(player, houseId)
    local succeeded, result = self.sessionManager:joinPlayer2(
        houseId, player.UserId
    )
    if succeeded then
        self:_emitHouse(houseId, {
            eventType = "player2_joined",
            snapshot = result,
        })
    end
    self:_sendResult(player, "join_player2", succeeded, result)
end

function SessionService:_handleWatch(player, houseId)
    local succeeded, result = self.sessionManager:addSpectator(
        houseId, player.UserId
    )
    if succeeded then
        self:_emitHouse(houseId, {
            eventType = "spectator_joined",
            snapshot = result,
        })
    end
    self:_sendResult(player, "watch", succeeded, result)
end

function SessionService:_handleInput(
    player, houseId, inputEpoch, sequence, button, pressed
)
    -- Access can change after the player joined; revalidate proximity and
    -- house permission for every controller update, not just at join time.
    local house = self:_getHouse(houseId)
    if house == nil or not self:_canAccessHouse(player, house) then
        -- A held direction/action must not remain stuck on other clients after
        -- the controller leaves the permitted area. Publish a fresh snapshot
        -- so every local router releases this player's physical pad.
        local released, changed, snapshot = self.sessionManager:releaseUserInputs(
            houseId, player.UserId
        )
        if released and changed then
            self:_emitHouse(houseId, {
                eventType = "controller_reset",
                snapshot = snapshot,
            })
        end
        self:_sendResult(player, "input", false, {
            reason = "not_allowed_to_control_from_here",
            inputEpoch = inputEpoch,
            sequence = sequence,
        })
        return
    end

    local succeeded, result = self.sessionManager:submitInput(
        houseId, player.UserId, inputEpoch, sequence, button, pressed
    )
    if succeeded then
        self:_emitHouse(houseId, {
            eventType = "input",
            input = result,
        })
    else
        self:_sendResult(player, "input", false, {
            reason = result,
            inputEpoch = inputEpoch,
            sequence = sequence,
        })
    end
end

function SessionService:_handleLeave(player, houseId)
    local succeeded, result = self.sessionManager:leave(
        houseId, player.UserId
    )
    if succeeded then
        self:_emitHouse(houseId, result)
    end
    self:_sendResult(player, "leave", succeeded, result)
end

function SessionService:_handlePlayerRemoving(player)
    self.lastReplaySnapshotAtByUserId[player.UserId] = nil
    local succeeded, changes = self.sessionManager:removeUserFromAllSessions(
        player.UserId
    )
    if not succeeded then
        return
    end

    for _, change in ipairs(changes) do
        self:_emitHouse(change.houseId, change.event)
    end
end

-- The server may expose this through a RemoteFunction/response bridge. Never
-- return a history to a client that is no longer a permitted house member.
function SessionService:getReplaySnapshot(player, houseId)
    local playerOK, userId = pcall(function()
        return player.UserId
    end)
    if not playerOK or not validUserId(userId) then
        return false, "invalid_player"
    end

    local house = self:_getHouse(houseId)
    if house == nil or not self:_canAccessHouse(player, house) then
        return false, "not_allowed_to_watch"
    end
    if self.sessionManager:getRole(houseId, userId) == nil then
        return false, "not_session_member"
    end

    local clockOK, serverTime = pcall(self.getServerTimeNow)
    if not clockOK or type(serverTime) ~= "number"
        or serverTime ~= serverTime
        or serverTime < 0 or serverTime >= math.huge then
        return false, "server_clock_unavailable"
    end

    local lastRequestAt = self.lastReplaySnapshotAtByUserId[userId]
    if lastRequestAt ~= nil then
        if serverTime < lastRequestAt then
            return false, "server_clock_regressed"
        end
        if serverTime - lastRequestAt < self.replaySnapshotCooldownSeconds then
            return false, "replay_request_rate_limited"
        end
    end

    local replay, reason = self.sessionManager:getReplaySnapshot(houseId)
    if replay == nil then
        return false, reason
    end

    self.lastReplaySnapshotAtByUserId[userId] = serverTime
    return true, replay
end

function SessionService:start()
    if self.started then
        return false, "already_started"
    end

    if self.replaySnapshotRemote ~= nil then
        local readOK, existingCallback = pcall(function()
            return self.replaySnapshotRemote.OnServerInvoke
        end)
        if not readOK or existingCallback ~= nil then
            return false, "replay_remote_already_bound"
        end

        local callback = function(player, houseId)
            return self:getReplaySnapshot(player, houseId)
        end
        local assigned = pcall(function()
            self.replaySnapshotRemote.OnServerInvoke = callback
        end)
        if not assigned then
            return false, "replay_remote_setup_failed"
        end
        self.replaySnapshotCallback = callback
    end

    local subscriptions = {
        {
            self.remotes.StartSession.OnServerEvent,
            function(...) self:_handleStart(...) end,
        },
        {
            self.remotes.JoinPlayer2.OnServerEvent,
            function(...) self:_handleJoinPlayer2(...) end,
        },
        {
            self.remotes.WatchHouse.OnServerEvent,
            function(...) self:_handleWatch(...) end,
        },
        {
            self.remotes.SubmitInput.OnServerEvent,
            function(...) self:_handleInput(...) end,
        },
        {
            self.remotes.LeaveSession.OnServerEvent,
            function(...) self:_handleLeave(...) end,
        },
        {
            self.players.PlayerRemoving,
            function(player) self:_handlePlayerRemoving(player) end,
        },
    }

    for _, subscription in ipairs(subscriptions) do
        local connected, reason = self:_connect(
            subscription[1],
            subscription[2]
        )
        if not connected then
            self:_disconnectConnections()
            self:_unbindReplaySnapshot()
            self.started = false
            return false, reason
        end
    end

    self.started = true
    return true
end

function SessionService:stop()
    self:_unbindReplaySnapshot()
    self:_disconnectConnections()
    table.clear(self.lastReplaySnapshotAtByUserId)
    self.started = false
    return true
end

return SessionService
