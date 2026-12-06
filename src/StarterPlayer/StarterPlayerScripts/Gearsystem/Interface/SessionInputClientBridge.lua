-- Coordinates the client-side session input adapters and RemoteEvent lifecycle.
-- Start this bridge before requesting to watch/join/start a house session.
local SessionInputClientBridge = {}
SessionInputClientBridge.__index = SessionInputClientBridge

local function isClientRemote(remote)
    return remote ~= nil
        and remote.OnClientEvent ~= nil
        and type(remote.OnClientEvent.Connect) == "function"
end

local function isReplayRemote(remote)
    return remote ~= nil and type(remote.InvokeServer) == "function"
end

local function disconnect(connection)
    if connection == nil then
        return true
    end
    local ok = pcall(function()
        connection:Disconnect()
    end)
    return ok
end

function SessionInputClientBridge.new(options)
    assert(type(options) == "table",
        "SessionInputClientBridge options are required")
    assert(type(options.houseId) == "string"
        and string.match(options.houseId, "%S") ~= nil,
        "A non-empty houseId is required")
    assert(isClientRemote(options.sessionUpdateRemote),
        "SessionUpdate RemoteEvent with OnClientEvent is required")
    assert(isClientRemote(options.requestResultRemote),
        "RequestResult RemoteEvent with OnClientEvent is required")
    assert(options.replaySnapshotRemote == nil
        or isReplayRemote(options.replaySnapshotRemote),
        "replaySnapshotRemote must be a RemoteFunction when supplied")

    local sender = options.sender
    assert(type(sender) == "table"
        and type(sender.applyUpdate) == "function"
        and type(sender.handleRequestResult) == "function"
        and type(sender.getSnapshot) == "function"
        and type(sender.destroy) == "function",
        "SessionInputSender instance is required")

    local router = options.router
    assert(type(router) == "table"
        and type(router.applyUpdate) == "function"
        and type(router.destroy) == "function",
        "SessionInputRouter instance is required")

    local bindings = options.bindings
    assert(type(bindings) == "table"
        and type(bindings.refresh) == "function"
        and type(bindings.destroy) == "function",
        "SessionInputBindings instance is required")

    assert(options.onRequestResult == nil
        or type(options.onRequestResult) == "function",
        "onRequestResult must be a function when supplied")
    assert(options.onSessionUpdate == nil
        or type(options.onSessionUpdate) == "function",
        "onSessionUpdate must be a function when supplied")

    local maxDeferredUpdates = options.maxDeferredUpdates or 512
    assert(type(maxDeferredUpdates) == "number"
        and maxDeferredUpdates % 1 == 0
        and maxDeferredUpdates >= 1
        and maxDeferredUpdates < math.huge,
        "maxDeferredUpdates must be a positive finite integer")

    local self = setmetatable({}, SessionInputClientBridge)
    self.houseId = options.houseId
    self.sessionUpdateRemote = options.sessionUpdateRemote
    self.requestResultRemote = options.requestResultRemote
    self.replaySnapshotRemote = options.replaySnapshotRemote
    self.leaveSessionRemote = options.leaveSessionRemote
    self.sender = sender
    self.router = router
    self.bindings = bindings
    self.onRequestResult = options.onRequestResult
    self.onSessionUpdate = options.onSessionUpdate
    self.maxDeferredUpdates = maxDeferredUpdates
    self.deferredUpdates = {}
    self.updatesSuspended = options.startSuspended == true
    self.processedDeferredUpdates = 0
    self.connections = {}
    self.started = false
    self.destroyed = false
    self.lastError = nil
    self.lastEventType = nil
    self.processedSessionUpdates = 0
    self.processedRequestResults = 0
    self.ignoredHouseUpdates = 0
    return self
end

function SessionInputClientBridge:_getSenderSnapshot()
    local ok, snapshot = pcall(self.sender.getSnapshot, self.sender)
    if not ok or type(snapshot) ~= "table" then
        return nil, "sender_state_unavailable"
    end
    return snapshot
end

function SessionInputClientBridge:_handleSessionUpdate(houseId, eventData, snapshot)
    if self.destroyed then
        return false, "destroyed"
    end
    if houseId ~= self.houseId then
        self.ignoredHouseUpdates = self.ignoredHouseUpdates + 1
        return false, "house_mismatch"
    end

    if self.updatesSuspended then
        if #self.deferredUpdates >= self.maxDeferredUpdates then
            self.lastError = "deferred_update_queue_full"
            return false, self.lastError
        end
        table.insert(self.deferredUpdates, {
            houseId = houseId,
            eventData = eventData,
            snapshot = snapshot,
        })
        self.lastError = nil
        return true, "deferred"
    end

    local before, beforeReason = self:_getSenderSnapshot()
    if before == nil then
        self.lastError = beforeReason
        return false, beforeReason
    end

    -- Apply server state to the emulated pads before reconciling the local sender.
    local routerOK, routerApplied, routerReason = pcall(
        self.router.applyUpdate,
        self.router,
        houseId,
        eventData,
        snapshot
    )
    if not routerOK or routerApplied ~= true then
        local reason = routerOK and routerReason or "router_update_failed"
        self.lastError = reason or "router_update_rejected"
        return false, self.lastError
    end

    local senderOK, senderApplied, senderReason = pcall(
        self.sender.applyUpdate,
        self.sender,
        houseId,
        eventData,
        snapshot
    )
    if not senderOK or senderApplied ~= true then
        local reason = senderOK and senderReason or "sender_update_failed"
        self.lastError = reason or "sender_update_rejected"
        return false, self.lastError
    end

    local after, afterReason = self:_getSenderSnapshot()
    if after == nil then
        self.lastError = afterReason
        return false, afterReason
    end

    local newMembership = after.active == true
        and (before.active ~= true or before.inputEpoch ~= after.inputEpoch)
    if newMembership then
        local refreshOK, refreshed, refreshReason = pcall(
            self.bindings.refresh,
            self.bindings
        )
        if not refreshOK or refreshed ~= true then
            local reason = refreshOK and refreshReason
                or "input_bindings_refresh_failed"
            self.lastError = reason or "input_bindings_refresh_failed"
            return false, self.lastError
        end
    end

    self.lastEventType = type(eventData) == "table" and eventData.eventType or nil
    self.processedSessionUpdates = self.processedSessionUpdates + 1
    self.lastError = nil
    if type(self.onSessionUpdate) == "function" then
        local callbackOK = pcall(
            self.onSessionUpdate,
            houseId,
            eventData,
            snapshot,
            self
        )
        if not callbackOK then
            -- State is already authoritative/applied; do not retry this update.
            self.lastError = "session_update_callback_failed"
        end
    end
    return true
end

function SessionInputClientBridge:_handleRequestResult(operation, succeeded, value)
    if self.destroyed then
        return false, "destroyed"
    end

    self.processedRequestResults = self.processedRequestResults + 1
    if operation == "input" then
        local ok, applied, reason = pcall(
            self.sender.handleRequestResult,
            self.sender,
            operation,
            succeeded,
            value
        )
        if not ok or applied ~= true then
            local failure = ok and reason or "input_result_handling_failed"
            self.lastError = failure or "input_result_rejected"
            return false, self.lastError
        end
        self.lastError = nil
        return true
    end

    if type(self.onRequestResult) == "function" then
        local ok, callbackResult = pcall(
            self.onRequestResult,
            operation,
            succeeded,
            value
        )
        if not ok then
            self.lastError = "request_result_callback_failed"
            return false, self.lastError
        end
        self.lastError = nil
        return true, callbackResult
    end

    return true
end

function SessionInputClientBridge:start()
    if self.destroyed then
        return false, "destroyed"
    end
    if self.started then
        return true
    end

    local sessionSignal = self.sessionUpdateRemote.OnClientEvent
    local connected, sessionConnection = pcall(
        sessionSignal.Connect,
        sessionSignal,
        function(houseId, eventData, snapshot)
            self:_handleSessionUpdate(houseId, eventData, snapshot)
        end
    )
    if not connected or sessionConnection == nil then
        self.lastError = "session_update_connection_failed"
        return false, self.lastError
    end
    table.insert(self.connections, sessionConnection)

    local resultSignal = self.requestResultRemote.OnClientEvent
    local resultConnected, resultConnection = pcall(
        resultSignal.Connect,
        resultSignal,
        function(operation, succeeded, value)
            self:_handleRequestResult(operation, succeeded, value)
        end
    )
    if not resultConnected or resultConnection == nil then
        disconnect(sessionConnection)
        self.connections = {}
        self.lastError = "request_result_connection_failed"
        return false, self.lastError
    end
    table.insert(self.connections, resultConnection)

    self.started = true
    self.lastError = nil
    return true
end

-- Request the server's bounded input timeline. Authorization is checked again
-- by SessionService using the invoking Player and current house membership.
function SessionInputClientBridge:suspendUpdates()
    if self.destroyed then
        return false, "destroyed"
    end
    self.updatesSuspended = true
    return true, #self.deferredUpdates
end

function SessionInputClientBridge:resumeUpdates()
    if self.destroyed then
        return false, "destroyed"
    end
    if not self.updatesSuspended then
        return true, 0
    end

    self.updatesSuspended = false
    local pending = self.deferredUpdates
    self.deferredUpdates = {}
    local applied = 0

    for index, update in ipairs(pending) do
        if self.updatesSuspended then
            for remaining = index, #pending do
                table.insert(self.deferredUpdates, pending[remaining])
            end
            return true, applied
        end

        local succeeded, reason = self:_handleSessionUpdate(
            update.houseId,
            update.eventData,
            update.snapshot
        )
        if not succeeded then
            for remaining = index + 1, #pending do
                table.insert(self.deferredUpdates, pending[remaining])
            end
            self.updatesSuspended = true
            self.lastError = reason or "deferred_update_apply_failed"
            return false, self.lastError
        end
        applied = applied + 1
        self.processedDeferredUpdates = self.processedDeferredUpdates + 1
    end

    return true, applied
end

function SessionInputClientBridge:requestReplaySnapshot()
    if self.destroyed then
        return false, "destroyed"
    end
    if self.replaySnapshotRemote == nil then
        return false, "replay_remote_unavailable"
    end

    local invoked, allowed, replayOrReason = pcall(
        self.replaySnapshotRemote.InvokeServer,
        self.replaySnapshotRemote,
        self.houseId
    )
    if not invoked then
        self.lastError = "replay_request_failed"
        return false, self.lastError
    end
    if allowed ~= true then
        return false, replayOrReason or "replay_not_allowed"
    end
    if type(replayOrReason) ~= "table"
        or replayOrReason.houseId ~= self.houseId
        or type(replayOrReason.events) ~= "table"
        or type(replayOrReason.snapshot) ~= "table" then
        self.lastError = "invalid_replay_snapshot"
        return false, self.lastError
    end

    self.lastError = nil
    return true, replayOrReason
end

-- Fire this only after start() installed the listeners.
function SessionInputClientBridge:leave()
    if self.destroyed then
        return false, "destroyed"
    end
    if self.leaveSessionRemote == nil
        or type(self.leaveSessionRemote.FireServer) ~= "function" then
        return false, "leave_remote_unavailable"
    end

    local ok = pcall(
        self.leaveSessionRemote.FireServer,
        self.leaveSessionRemote,
        self.houseId
    )
    if not ok then
        self.lastError = "leave_request_failed"
        return false, self.lastError
    end
    return true
end

function SessionInputClientBridge:stop()
    local firstError
    for _, connection in ipairs(self.connections) do
        if not disconnect(connection) and firstError == nil then
            firstError = "remote_disconnect_failed"
        end
    end
    self.connections = {}
    self.started = false
    if firstError ~= nil then
        self.lastError = firstError
        return false, firstError
    end
    return true
end

function SessionInputClientBridge:getSnapshot()
    local senderSnapshot = self:_getSenderSnapshot()
    return {
        houseId = self.houseId,
        started = self.started,
        destroyed = self.destroyed,
        sender = senderSnapshot,
        processedSessionUpdates = self.processedSessionUpdates,
        processedRequestResults = self.processedRequestResults,
        ignoredHouseUpdates = self.ignoredHouseUpdates,
        updatesSuspended = self.updatesSuspended,
        deferredUpdateCount = #self.deferredUpdates,
        processedDeferredUpdates = self.processedDeferredUpdates,
        lastEventType = self.lastEventType,
        lastError = self.lastError,
    }
end

function SessionInputClientBridge:destroy()
    if self.destroyed then
        return true
    end

    local stopped, stopReason = self:stop()
    local firstError = not stopped and stopReason or nil
    self.deferredUpdates = {}
    self.updatesSuspended = false
    local cleanup = {
        { self.bindings, "destroy" },
        { self.router, "destroy" },
        { self.sender, "destroy" },
    }
    for _, item in ipairs(cleanup) do
        local object = item[1]
        local method = item[2]
        local ok, result, reason = pcall(object[method], object)
        if (not ok or result ~= true) and firstError == nil then
            firstError = ok and reason or "component_destroy_failed"
        end
    end

    self.destroyed = true
    self.lastError = firstError
    if firstError ~= nil then
        return false, firstError
    end
    return true
end

return SessionInputClientBridge
