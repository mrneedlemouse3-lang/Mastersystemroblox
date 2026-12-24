-- Tests the RemoteEvent adapter with controlled Roblox-service doubles.
local SessionService = require(game:GetService("ServerScriptService")
    :WaitForChild("Gearsystem")
    :WaitForChild("World")
    :WaitForChild("SessionService"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newSignal()
    local signal = { listeners = {} }

    function signal:Connect(callback)
        local connection = {
            callback = callback,
            connected = true,
        }
        table.insert(self.listeners, connection)
        function connection:Disconnect()
            self.connected = false
        end
        return connection
    end

    function signal:Fire(...)
        for _, connection in ipairs(self.listeners) do
            if connection.connected then
                connection.callback(...)
            end
        end
    end

    return signal
end

local function newRemote()
    local remote = {
        OnServerEvent = newSignal(),
        deliveries = {},
    }

    function remote:FireClient(player, ...)
        table.insert(self.deliveries, {
            player = player,
            arguments = { ... },
        })
    end

    function remote:fireServer(...)
        self.OnServerEvent:Fire(...)
    end

    return remote
end

local function newRemoteFunction()
    local remote = { OnServerInvoke = nil }
    function remote:InvokeClient()
        return true
    end
    function remote:invokeServer(player, ...)
        assert(type(self.OnServerInvoke) == "function",
            "OnServerInvoke is not installed")
        return self.OnServerInvoke(player, ...)
    end
    return remote
end

local function newPlayers(playerList)
    local byUserId = {}
    for _, player in ipairs(playerList) do
        byUserId[player.UserId] = player
    end

    local players = {
        PlayerRemoving = newSignal(),
        currentPlayers = playerList,
    }

    function players:GetPlayerByUserId(userId)
        return byUserId[userId]
    end

    function players:GetPlayers()
        return self.currentPlayers
    end

    function players:remove(player)
        byUserId[player.UserId] = nil
        for index, current in ipairs(self.currentPlayers) do
            if current == player then
                table.remove(self.currentPlayers, index)
                break
            end
        end
        self.PlayerRemoving:Fire(player)
    end

    return players
end

local function lastDelivery(remote, player)
    for index = #remote.deliveries, 1, -1 do
        local delivery = remote.deliveries[index]
        if delivery.player == player then
            return delivery
        end
    end
    return nil
end

local function run()
    local owner = { UserId = 101 }
    local player2 = { UserId = 202 }
    local spectator = { UserId = 303 }
    local outsider = { UserId = 999 }
    local secondOwner = { UserId = 111 }

    local players = newPlayers({
        owner,
        player2,
        spectator,
        outsider,
        secondOwner,
    })

    local houses = {
        ["house-one"] = {
            id = "house-one",
            ownerUserId = owner.UserId,
            access = {
                [owner.UserId] = true,
                [player2.UserId] = true,
                [spectator.UserId] = true,
            },
        },
        ["house-two"] = {
            id = "house-two",
            ownerUserId = secondOwner.UserId,
            access = {
                [secondOwner.UserId] = true,
                [player2.UserId] = true,
            },
        },
    }

    local games = {
        duo = {
            gameId = "duo",
            title = "Two Player Test",
            playerCount = 2,
        },
    }

    local remotes = {
        StartSession = newRemote(),
        JoinPlayer2 = newRemote(),
        WatchHouse = newRemote(),
        SubmitInput = newRemote(),
        LeaveSession = newRemote(),
        SessionUpdate = newRemote(),
        RequestResult = newRemote(),
        GetReplaySnapshot = newRemoteFunction(),
    }

    local serverNow = 500
    local service = SessionService.new({
        players = players,
        remotes = remotes,
        getServerTimeNow = function()
            serverNow = serverNow + 0.01
            return serverNow
        end,
        resolveHouse = function(houseId)
            return houses[houseId]
        end,
        resolveGame = function(gameId)
            return games[gameId]
        end,
        -- Production supplies a server-owned ownership/distance check.
        canAccessHouse = function(player, house)
            return house.access[player.UserId] == true
        end,
    })

    local started, reason = service:start()
    expectEqual(started, true, "service starts")
    expectEqual(type(remotes.GetReplaySnapshot.OnServerInvoke), "function",
        "service installs the replay RemoteFunction callback")
    local invalidUserIds = {
        0,
        -1,
        1.5,
        9007199254740992,
        math.huge,
        0 / 0,
    }
    for _, invalidUserId in ipairs(invalidUserIds) do
        local replayResult, replayReason = service:getReplaySnapshot(
            { UserId = invalidUserId }, "house-one"
        )
        expectEqual(replayResult, false,
            "replay rejects invalid UserId " .. tostring(invalidUserId))
        expectEqual(replayReason, "invalid_player",
            "invalid UserId has a stable rejection reason")
    end

    started, reason = service:start()
    expectEqual(started, false, "service start is idempotent")
    expectEqual(reason, "already_started", "second start rejection")

    remotes.StartSession:fireServer(outsider, "house-one", "duo")
    local feedback = lastDelivery(remotes.RequestResult, outsider)
    expectEqual(feedback.arguments[1], "start", "denied start operation")
    expectEqual(feedback.arguments[2], false, "outsider cannot start a house")
    expectEqual(feedback.arguments[3], "not_house_owner",
        "outsider receives owner rejection")

    remotes.StartSession:fireServer(owner, "house-one", "duo")
    local nonMemberReplay, nonMemberReason =
        remotes.GetReplaySnapshot:invokeServer(player2, "house-one")
    expectEqual(nonMemberReplay, false,
        "an accessible visitor without a session role cannot read history")
    expectEqual(nonMemberReason, "not_session_member",
        "replay requires an active player or spectator role")
    local snapshot = service.sessionManager:getSnapshot("house-one")
    expectEqual(snapshot.p1UserId, owner.UserId,
        "authenticated Player becomes P1")
    expectEqual(type(snapshot.startedAt), "number",
        "service supplies the shared server clock to sessions")
    local startResult = lastDelivery(remotes.RequestResult, owner)
    expectEqual(startResult.arguments[2], true, "owner start succeeds")

    local update = lastDelivery(remotes.SessionUpdate, owner)
    expectEqual(update.arguments[1], "house-one", "session update house id")
    expectEqual(update.arguments[2].eventType, "session_started",
        "session start is broadcast")
    expectEqual(lastDelivery(remotes.SessionUpdate, player2) ~= nil, true,
        "only house-accessible visitors receive updates")
    expectEqual(lastDelivery(remotes.SessionUpdate, spectator) ~= nil, true,
        "accessible spectator candidate receives updates")
    expectEqual(lastDelivery(remotes.SessionUpdate, outsider), nil,
        "outsider receives no house state")

    remotes.WatchHouse:fireServer(spectator, "house-one")
    expectEqual(service.sessionManager:getRole("house-one", spectator.UserId),
        "spectator", "watch request records spectator role")
    local replayAllowed, replay = remotes.GetReplaySnapshot:invokeServer(
        spectator, "house-one"
    )
    expectEqual(replayAllowed, true,
        "authorized spectator can retrieve replay history")
    expectEqual(replay.historyComplete, true,
        "new spectator receives complete retained history")
    expectEqual(replay.snapshot.sessionId, snapshot.sessionId,
        "replay response is bound to the active session")
    local remoteReplayAllowed, remoteReplayReason =
        remotes.GetReplaySnapshot:invokeServer(spectator, "house-one")
    expectEqual(remoteReplayAllowed, false,
        "repeated replay queries are throttled")
    expectEqual(remoteReplayReason, "replay_request_rate_limited",
        "two-second replay cooldown rejection is explicit")
    local previousServerNow = serverNow
    serverNow = 0
    local regressedReplay, regressedReason =
        remotes.GetReplaySnapshot:invokeServer(spectator, "house-one")
    expectEqual(regressedReplay, false,
        "replay requests are rejected when the server clock regresses")
    expectEqual(regressedReason, "server_clock_regressed",
        "clock regression has a distinct rejection reason")
    serverNow = previousServerNow
    local remoteReplayDenied, remoteReplayReason =
        remotes.GetReplaySnapshot:invokeServer(outsider, "house-one")
    expectEqual(remoteReplayDenied, false,
        "unauthorized player cannot invoke replay history")
    expectEqual(remoteReplayReason, "not_allowed_to_watch",
        "RemoteFunction preserves server authorization errors")
    local outsiderReplay, outsiderReplayReason = service:getReplaySnapshot(
        outsider, "house-one"
    )
    expectEqual(outsiderReplay, false,
        "unauthorized visitor cannot retrieve replay history")
    expectEqual(outsiderReplayReason, "not_allowed_to_watch",
        "replay authorization denial is explicit")
    remotes.WatchHouse:fireServer(outsider, "house-one")
    feedback = lastDelivery(remotes.RequestResult, outsider)
    expectEqual(feedback.arguments[2], false,
        "visitor outside the permitted house cannot watch")
    expectEqual(feedback.arguments[3], "not_allowed_to_watch",
        "house access denial is returned to the requester")

    remotes.JoinPlayer2:fireServer(player2, "house-one")
    snapshot = service.sessionManager:getSnapshot("house-one")
    expectEqual(snapshot.p2UserId, player2.UserId,
        "server assigns P2 from RemoteEvent sender")
    local p2InputEpoch = snapshot.p2InputEpoch

    houses["house-one"].access[player2.UserId] = false
    remotes.SubmitInput:fireServer(
        player2, "house-one", p2InputEpoch, 0, "Button1", true
    )
    feedback = lastDelivery(remotes.RequestResult, player2)
    expectEqual(feedback.arguments[2], false,
        "player who leaves the permitted house cannot keep controlling")
    expectEqual(feedback.arguments[3].reason, "not_allowed_to_control_from_here",
        "input is proximity-checked after the P2 join")
    expectEqual(feedback.arguments[3].inputEpoch, p2InputEpoch,
        "denied input result carries the membership epoch")
    expectEqual(feedback.arguments[3].sequence, 0,
        "denied input result identifies the rejected sequence")

    houses["house-one"].access[player2.UserId] = true
    -- The client consumed sequence zero despite the rejection; gaps are valid.
    remotes.SubmitInput:fireServer(
        player2, "house-one", p2InputEpoch, 1, "Button1", true
    )
    snapshot = service.sessionManager:getSnapshot("house-one")
    expectEqual(snapshot.p2InputState.Button1, true,
        "P2 input is forwarded to the session state")
    expectEqual(snapshot.p2InputSequence, 1,
        "server accepts the next monotonic sequence after a denied request")
    update = lastDelivery(remotes.SessionUpdate, player2)
    expectEqual(update.arguments[2].input.revision, snapshot.revision,
        "input event revision matches the broadcast snapshot revision")
    expectEqual(type(update.arguments[2].input.serverTime), "number",
        "broadcast input event carries shared server time")

    -- Losing proximity while holding a button must broadcast a neutralized
    -- snapshot, otherwise every local Machine can keep that button stuck.
    houses["house-one"].access[player2.UserId] = false
    remotes.SubmitInput:fireServer(
        player2, "house-one", p2InputEpoch, 2, "Left", true
    )
    snapshot = service.sessionManager:getSnapshot("house-one")
    expectEqual(snapshot.p2InputState.Button1, false,
        "leaving the house releases previously held P2 buttons")
    expectEqual(snapshot.p2InputState.Left, false,
        "denied input is not applied while out of range")
    update = lastDelivery(remotes.SessionUpdate, player2)
    expectEqual(update.arguments[2].eventType, "controller_reset",
        "proximity loss broadcasts a controller reset")
    expectEqual(update.arguments[3].p2InputState.Button1, false,
        "controller reset snapshot contains released buttons")
    feedback = lastDelivery(remotes.RequestResult, player2)
    expectEqual(feedback.arguments[3].reason, "not_allowed_to_control_from_here",
        "out-of-range transition returns a structured rejection")
    expectEqual(feedback.arguments[3].sequence, 2,
        "out-of-range rejection identifies its exact input sequence")
    houses["house-one"].access[player2.UserId] = true

    remotes.SubmitInput:fireServer(
        spectator, "house-one", p2InputEpoch, 3, "Button1", false
    )
    feedback = lastDelivery(remotes.RequestResult, spectator)
    expectEqual(feedback.arguments[1], "input", "spectator input feedback")
    expectEqual(feedback.arguments[2], false,
        "spectator cannot control a console")

    remotes.StartSession:fireServer(secondOwner, "house-two", "duo")
    expectEqual(
        service.sessionManager:getSnapshot("house-two").p1UserId,
        secondOwner.UserId,
        "second house has its own active session"
    )
    remotes.JoinPlayer2:fireServer(player2, "house-two")
    feedback = lastDelivery(remotes.RequestResult, player2)
    expectEqual(feedback.arguments[2], false,
        "one player cannot control two houses")
    expectEqual(feedback.arguments[3], "player_already_in_session",
        "cross-house P2 request is rejected")

    local originalSessionId = snapshot.sessionId
    remotes.LeaveSession:fireServer(owner, "house-one")
    snapshot = service.sessionManager:getSnapshot("house-one")
    expectEqual(snapshot.sessionId, originalSessionId,
        "P1 departure does not restart the active session")
    expectEqual(snapshot.p1UserId, player2.UserId,
        "P2 is promoted by server session service")

    players:remove(player2)
    expectEqual(service.sessionManager:getSnapshot("house-one"), nil,
        "PlayerRemoving cleans up the last active player")
    expectEqual(service.sessionManager:getRole("house-one", spectator.UserId),
        nil, "spectator role ends with the session")

    expectEqual(service:stop(), true, "service stops")
    expectEqual(remotes.GetReplaySnapshot.OnServerInvoke, nil,
        "service unbinds the replay RemoteFunction on stop")
    remotes.StartSession:fireServer(owner, "house-one", "duo")
    expectEqual(service.sessionManager:getSnapshot("house-one"), nil,
        "stopped service no longer handles requests")

    -- Startup is transactional: if the final subscription fails, earlier
    -- RemoteEvent listeners and the replay callback must all be rolled back.
    local failingPlayers = {
        GetPlayerByUserId = function(_, userId)
            return players:GetPlayerByUserId(userId)
        end,
        GetPlayers = function()
            return players:GetPlayers()
        end,
        PlayerRemoving = {
            Connect = function()
                error("injected PlayerRemoving connection failure")
            end,
        },
    }
    local retryService = SessionService.new({
        players = failingPlayers,
        remotes = remotes,
        getServerTimeNow = function() return serverNow end,
        resolveHouse = function(houseId) return houses[houseId] end,
        resolveGame = function(gameId) return games[gameId] end,
        canAccessHouse = function(player, house)
            return house.access[player.UserId] == true
        end,
    })
    local retryStarted, retryReason = retryService:start()
    expectEqual(retryStarted, false,
        "service startup rejects a failed subscription")
    expectEqual(retryReason, "remote_connection_failed",
        "startup reports a connection failure")
    expectEqual(retryService.started, false,
        "failed startup leaves the service stopped")
    expectEqual(#retryService.connections, 0,
        "failed startup disconnects every earlier subscription")
    expectEqual(remotes.GetReplaySnapshot.OnServerInvoke, nil,
        "failed startup unbinds its replay callback")
    for _, remoteName in ipairs({
        "StartSession", "JoinPlayer2", "WatchHouse",
        "SubmitInput", "LeaveSession",
    }) do
        local signal = remotes[remoteName].OnServerEvent
        local connectedCount = 0
        for _, connection in ipairs(signal.listeners) do
            if connection.connected then
                connectedCount = connectedCount + 1
            end
        end
        expectEqual(connectedCount, 0,
            remoteName .. " listener is rolled back after startup failure")
    end

    return true
end

return { run = run }
