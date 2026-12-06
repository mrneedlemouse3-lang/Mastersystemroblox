-- Tests the client bridge ordering/lifecycle with fake RemoteEvents and components.
local SessionInputClientBridge = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("SessionInputClientBridge"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newSignal()
    local signal = { listeners = {}, failConnect = false }
    function signal:Connect(callback)
        if self.failConnect then
            error("simulated signal connection failure")
        end
        local connection = { callback = callback, connected = true }
        function connection:Disconnect()
            self.connected = false
        end
        table.insert(self.listeners, connection)
        return connection
    end
    function signal:Fire(...)
        for _, connection in ipairs(self.listeners) do
            if connection.connected then
                connection.callback(...)
            end
        end
    end
    function signal:activeCount()
        local count = 0
        for _, connection in ipairs(self.listeners) do
            if connection.connected then count = count + 1 end
        end
        return count
    end
    return signal
end

local function newRemote()
    return { OnClientEvent = newSignal() }
end

local function newReplayRemote()
    local remote = { requests = {} }
    function remote:InvokeServer(houseId)
        table.insert(self.requests, houseId)
        if houseId == "house-a" then
            return true, {
                houseId = houseId,
                sessionId = 8,
                events = {},
                snapshot = { sessionId = 8 },
            }
        end
        return false, "not_allowed_to_watch"
    end
    return remote
end

local function newSnapshot(houseId, sessionId, revision, p1UserId, p1Epoch)
    local function newState()
        return {
            Up = false, Down = false, Left = false,
            Right = false, Button1 = false, Button2 = false,
        }
    end
    return {
        houseId = houseId,
        sessionId = sessionId,
        revision = revision,
        playerCount = 1,
        p1UserId = p1UserId,
        p2UserId = nil,
        p1InputEpoch = p1Epoch,
        p2InputEpoch = nil,
        p1InputSequence = -1,
        p2InputSequence = nil,
        p1InputState = newState(),
        p2InputState = newState(),
    }
end

local function newComponents(order)
    local sender = {
        active = false, inputEpoch = nil, playerSlot = nil,
        destroyed = false, updates = 0, results = 0,
    }
    function sender:getSnapshot()
        return {
            active = self.active,
            inputEpoch = self.inputEpoch,
            playerSlot = self.playerSlot,
            destroyed = self.destroyed,
        }
    end
    function sender:applyUpdate(houseId, eventData, snapshot)
        table.insert(order, "sender")
        self.updates = self.updates + 1
        if eventData.eventType == "session_ended" then
            self.active = false
            self.inputEpoch = nil
            self.playerSlot = nil
            return true
        end
        self.active = snapshot.p1UserId == 101
        self.inputEpoch = self.active and snapshot.p1InputEpoch or nil
        self.playerSlot = self.active and 1 or nil
        return true
    end
    function sender:handleRequestResult(operation, succeeded, value)
        self.results = self.results + 1
        self.lastResult = { operation, succeeded, value }
        return true
    end
    function sender:destroy()
        self.destroyed = true
        table.insert(order, "sender_destroy")
        return true
    end

    local router = { destroyed = false, updates = 0 }
    function router:applyUpdate(houseId, eventData, snapshot)
        table.insert(order, "router")
        self.updates = self.updates + 1
        return true
    end
    function router:destroy()
        self.destroyed = true
        table.insert(order, "router_destroy")
        return true
    end

    local bindings = { destroyed = false, refreshes = 0 }
    function bindings:refresh()
        self.refreshes = self.refreshes + 1
        table.insert(order, "bindings_refresh")
        return true
    end
    function bindings:destroy()
        self.destroyed = true
        table.insert(order, "bindings_destroy")
        return true
    end
    return sender, router, bindings
end

local function run()
    local sessionRemote = newRemote()
    local resultRemote = newRemote()
    local leaveRemote = { sent = {} }
    function leaveRemote:FireServer(...)
        table.insert(self.sent, { ... })
    end

    local order = {}
    local sender, router, bindings = newComponents(order)
    local requestResults = {}
    local sessionNotifications = {}
    local bridge = SessionInputClientBridge.new({
        houseId = "house-a",
        sessionUpdateRemote = sessionRemote,
        requestResultRemote = resultRemote,
        replaySnapshotRemote = newReplayRemote(),
        leaveSessionRemote = leaveRemote,
        sender = sender,
        router = router,
        bindings = bindings,
        onSessionUpdate = function(houseId, eventData, snapshot)
            table.insert(sessionNotifications, {
                houseId = houseId,
                eventType = eventData.eventType,
                revision = snapshot ~= nil and snapshot.revision or nil,
            })
        end,
        onRequestResult = function(operation, succeeded, value)
            table.insert(requestResults, { operation, succeeded, value })
            return true
        end,
    })

    expectEqual(bridge:start(), true, "bridge starts")
    expectEqual(bridge:start(), true, "bridge start is idempotent")
    expectEqual(sessionRemote.OnClientEvent:activeCount(), 1,
        "SessionUpdate listener is connected")
    expectEqual(resultRemote.OnClientEvent:activeCount(), 1,
        "RequestResult listener is connected")

    local snapshot = newSnapshot("house-a", 8, 1, 101, 22)
    sessionRemote.OnClientEvent:Fire("house-b", {
        eventType = "session_started", snapshot = snapshot,
    }, snapshot)
    expectEqual(bridge:getSnapshot().ignoredHouseUpdates, 1,
        "updates for other houses are ignored")
    expectEqual(router.updates, 0,
        "wrong-house update never reaches the router")

    sessionRemote.OnClientEvent:Fire("house-a", {
        eventType = "session_started", snapshot = snapshot,
    }, snapshot)
    expectEqual(order[1], "router",
        "router applies the controller snapshot before sender reconciliation")
    expectEqual(order[2], "sender",
        "sender adopts the versioned session snapshot")
    expectEqual(bindings.refreshes, 1,
        "new active player membership refreshes held physical controls")
    expectEqual(bridge:getSnapshot().sender.active, true,
        "bridge reports active local player membership")
    local replayRequested, replaySnapshot = bridge:requestReplaySnapshot()
    expectEqual(replayRequested, true,
        "bridge retrieves the server's authorized replay snapshot")
    expectEqual(replaySnapshot.sessionId, 8,
        "replay snapshot is returned to the client caller")

    local p1InputSnapshot = newSnapshot("house-a", 8, 2, 101, 22)
    sessionRemote.OnClientEvent:Fire("house-a", {
        eventType = "input",
        input = {
            houseId = "house-a",
            sessionId = 8,
            revision = 2,
            userId = 101,
            playerSlot = 1,
            inputEpoch = 22,
            sequence = 0,
            button = "Button1",
            pressed = true,
        },
    }, p1InputSnapshot)
    expectEqual(bindings.refreshes, 1,
        "ordinary input update does not rebind held keys")
    expectEqual(bridge:getSnapshot().processedSessionUpdates, 2,
        "both valid house updates are counted")
    expectEqual(#sessionNotifications, 2,
        "runtime observer receives each applied update")

    expectEqual(bridge:suspendUpdates(), true,
        "bridge can suspend remote updates during replay")
    local deferredSnapshotA = newSnapshot("house-a", 8, 3, 101, 22)
    local deferredSnapshotB = newSnapshot("house-a", 8, 4, 101, 22)
    expectEqual(bridge:_handleSessionUpdate("house-a", {
        eventType = "input", revision = 3,
    }, deferredSnapshotA), true, "first update is queued while suspended")
    expectEqual(bridge:_handleSessionUpdate("house-a", {
        eventType = "input", revision = 4,
    }, deferredSnapshotB), true, "second update is queued while suspended")
    expectEqual(router.updates, 2,
        "suspension prevents early Machine controller mutation")
    expectEqual(sender.updates, 2,
        "suspension prevents early sender reconciliation")
    expectEqual(bridge:getSnapshot().deferredUpdateCount, 2,
        "snapshot exposes the deferred FIFO size")
    local resumed, resumedCount = bridge:resumeUpdates()
    expectEqual(resumed, true, "bridge resumes and drains deferred updates")
    expectEqual(resumedCount, 2, "resume reports the number of updates applied")
    expectEqual(router.updates, 4,
        "deferred snapshots reach the router in FIFO order")
    expectEqual(sender.updates, 4,
        "sender follows router for deferred updates")
    expectEqual(bridge:getSnapshot().deferredUpdateCount, 0,
        "successful resume empties the deferred queue")
    expectEqual(bridge:getSnapshot().processedDeferredUpdates, 2,
        "bridge records how many deferred updates were processed")
    expectEqual(sessionNotifications[4].revision, 4,
        "observer receives the latest deferred revision")

    resultRemote.OnClientEvent:Fire("input", false, {
        reason = "not_allowed_to_control_from_here",
        inputEpoch = 22,
        sequence = 1,
    })
    expectEqual(sender.results, 1,
        "input RequestResult is reconciled by SessionInputSender")
    resultRemote.OnClientEvent:Fire("watch", true, { spectator = true })
    expectEqual(#requestResults, 1,
        "non-input RequestResult is forwarded to the caller")
    expectEqual(requestResults[1][1], "watch",
        "non-input operation name is preserved")

    expectEqual(bridge:leave(), true, "bridge can request session leave")
    expectEqual(leaveRemote.sent[1][1], "house-a",
        "leave request sends the configured house id")

    sessionRemote.OnClientEvent:Fire("house-a", {
        eventType = "session_ended", sessionId = 8,
    })
    expectEqual(bridge:getSnapshot().sender.active, false,
        "session end deactivates local sender")

    expectEqual(bridge:stop(), true, "bridge stops")
    expectEqual(sessionRemote.OnClientEvent:activeCount(), 0,
        "stop disconnects SessionUpdate")
    expectEqual(resultRemote.OnClientEvent:activeCount(), 0,
        "stop disconnects RequestResult")
    local updatesBeforeStoppedEvent = router.updates
    sessionRemote.OnClientEvent:Fire("house-a", {
        eventType = "session_started", snapshot = snapshot,
    }, snapshot)
    expectEqual(router.updates, updatesBeforeStoppedEvent,
        "stopped bridge ignores later updates")

    local failingSession = newRemote()
    local failingResult = newRemote()
    failingResult.OnClientEvent.failConnect = true
    local failOrder = {}
    local failingSender, failingRouter, failingBindings = newComponents(failOrder)
    local failingBridge = SessionInputClientBridge.new({
        houseId = "house-a",
        sessionUpdateRemote = failingSession,
        requestResultRemote = failingResult,
        sender = failingSender,
        router = failingRouter,
        bindings = failingBindings,
    })
    local failed, failureReason = failingBridge:start()
    expectEqual(failed, false, "second listener failure is reported")
    expectEqual(failureReason, "request_result_connection_failed",
        "listener failure reason is stable")
    expectEqual(failingSession.OnClientEvent:activeCount(), 0,
        "first listener is disconnected after partial startup")
    local unavailableReplay, unavailableReason =
        failingBridge:requestReplaySnapshot()
    expectEqual(unavailableReplay, false,
        "bridge without replay remote reports the unavailable feature")
    expectEqual(unavailableReason, "replay_remote_unavailable",
        "missing replay remote reason is stable")
    expectEqual(failingBridge:destroy(), true,
        "failed bridge can be destroyed")

    local limitedSession = newRemote()
    local limitedResult = newRemote()
    local limitedOrder = {}
    local limitedSender, limitedRouter, limitedBindings =
        newComponents(limitedOrder)
    local limitedBridge = SessionInputClientBridge.new({
        houseId = "house-a",
        sessionUpdateRemote = limitedSession,
        requestResultRemote = limitedResult,
        sender = limitedSender,
        router = limitedRouter,
        bindings = limitedBindings,
        maxDeferredUpdates = 1,
        startSuspended = true,
    })
    expectEqual(limitedBridge:_handleSessionUpdate("house-a", {
        eventType = "session_started", snapshot = snapshot,
    }, snapshot), true, "bounded bridge accepts one suspended update")
    local overflow, overflowReason = limitedBridge:_handleSessionUpdate(
        "house-a", { eventType = "input" }, snapshot
    )
    expectEqual(overflow, false,
        "bounded bridge refuses updates after reaching its capacity")
    expectEqual(overflowReason, "deferred_update_queue_full",
        "queue overflow has an explicit failure reason")
    expectEqual(limitedRouter.updates, 0,
        "queue overflow never applies an update out of order")
    expectEqual(limitedBridge:destroy(), true,
        "destroy cleans pending deferred updates")

    expectEqual(bridge:destroy(), true, "bridge destroys its components")
    expectEqual(bindings.destroyed, true, "bindings are destroyed")
    expectEqual(router.destroyed, true, "router is destroyed")
    expectEqual(sender.destroyed, true, "sender is destroyed")
    expectEqual(bridge:destroy(), true, "bridge destroy is idempotent")
    return true
end

return { run = run }
