-- Coordinates replay catch-up and live emulation for one house session.
-- All Roblox services and scheduling primitives are injected by the experience.
local HouseSessionRuntime = {}
HouseSessionRuntime.__index = HouseSessionRuntime

local function isFiniteNonNegative(value)
    return type(value) == "number"
        and value == value
        and value >= 0
        and value < math.huge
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

function HouseSessionRuntime.new(options)
    assert(type(options) == "table", "HouseSessionRuntime options are required")

    local bridge = options.bridge
    assert(type(bridge) == "table"
        and type(bridge.start) == "function"
        and type(bridge.stop) == "function"
        and type(bridge.suspendUpdates) == "function"
        and type(bridge.resumeUpdates) == "function"
        and type(bridge.requestReplaySnapshot) == "function"
        and type(bridge.destroy) == "function",
        "A replay-capable, destroyable SessionInputClientBridge is required")

    local runner = options.runner
    assert(type(runner) == "table"
        and type(runner.start) == "function"
        and type(runner.stop) == "function"
        and type(runner.machine) == "table"
        and type(runner.destroy) == "function",
        "A destroyable EmulationRunner with its Machine is required")

    local replayer = options.replayer
    assert(type(replayer) == "table"
        and type(replayer.load) == "function"
        and type(replayer.extend) == "function"
        and type(replayer.advance) == "function"
        and replayer.machine == runner.machine,
        "Replayer and runner must share the same Machine")

    local heartbeatSignal = options.heartbeatSignal
    assert(heartbeatSignal ~= nil and type(heartbeatSignal.Connect) == "function",
        "RunService.Heartbeat signal is required")
    assert(type(options.spawn) == "function",
        "An asynchronous spawn function is required")
    assert(type(options.getServerTimeNow) == "function",
        "A shared server-time callback is required")

    local maxInstructionsPerHeartbeat = options.maxInstructionsPerHeartbeat or 10000
    assert(type(maxInstructionsPerHeartbeat) == "number"
        and maxInstructionsPerHeartbeat % 1 == 0
        and maxInstructionsPerHeartbeat > 0
        and maxInstructionsPerHeartbeat < math.huge,
        "maxInstructionsPerHeartbeat must be a positive integer")

    local replayInstructionsPerSecond = options.replayInstructionsPerSecond or 480000
    assert(isFiniteNonNegative(replayInstructionsPerSecond)
        and replayInstructionsPerSecond > 0,
        "replayInstructionsPerSecond must be positive")

    local refreshIntervalSeconds = options.refreshIntervalSeconds or 2
    assert(isFiniteNonNegative(refreshIntervalSeconds)
        and refreshIntervalSeconds > 0,
        "refreshIntervalSeconds must be positive")

    assert(options.onError == nil or type(options.onError) == "function",
        "onError must be a function when supplied")

    local self = setmetatable({}, HouseSessionRuntime)
    self.bridge = bridge
    self.runner = runner
    self.replayer = replayer
    self.heartbeatSignal = heartbeatSignal
    self.spawn = options.spawn
    self.getServerTimeNow = options.getServerTimeNow
    self.maxInstructionsPerHeartbeat = maxInstructionsPerHeartbeat
    self.replayInstructionsPerSecond = replayInstructionsPerSecond
    self.refreshIntervalSeconds = refreshIntervalSeconds
    self.onError = options.onError
    self.previousSessionUpdateCallback = nil
    self.installedSessionUpdateCallback = nil
    self.heartbeatConnection = nil
    self.started = false
    self.destroyed = false
    self.phase = "idle"
    self.requestPending = false
    self.requestGeneration = 0
    self.lastReplayServerTime = nil
    self.replayRequests = 0
    self.replayExtensions = 0
    self.heartbeatAdvances = 0
    self.lastError = nil
    return self
end

function HouseSessionRuntime:_fail(reason)
    self.lastError = reason or "session_runtime_failed"
    self.phase = "failed"
    self.requestPending = false
    pcall(self.runner.stop, self.runner)

    local bridgeSnapshot = nil
    if type(self.bridge.getSnapshot) == "function" then
        local ok, snapshot = pcall(self.bridge.getSnapshot, self.bridge)
        if ok then
            bridgeSnapshot = snapshot
        end
    end
    if bridgeSnapshot ~= nil and bridgeSnapshot.updatesSuspended == true then
        pcall(self.bridge.resumeUpdates, self.bridge)
    end

    if type(self.onError) == "function" then
        pcall(self.onError, self.lastError, self)
    end
    return false, self.lastError
end

function HouseSessionRuntime:_requestReplay(isExtension)
    if self.destroyed then
        return false, "destroyed"
    end
    if self.requestPending then
        return true, "already_pending"
    end

    local stopped, stopReason = pcall(self.runner.stop, self.runner)
    if not stopped or stopReason == false then
        return self:_fail("runner_stop_failed")
    end
    local suspended, suspendResult = pcall(
        self.bridge.suspendUpdates,
        self.bridge
    )
    if not suspended or suspendResult ~= true then
        return self:_fail("bridge_suspend_failed")
    end

    self.requestGeneration = self.requestGeneration + 1
    local generation = self.requestGeneration
    self.requestPending = true
    self.phase = isExtension and "refreshing" or "requesting"

    local scheduled = pcall(self.spawn, function()
        self:_performReplayRequest(generation, isExtension)
    end)
    if not scheduled then
        return self:_fail("replay_task_schedule_failed")
    end
    return true
end

function HouseSessionRuntime:_performReplayRequest(generation, isExtension)
    if self.destroyed or generation ~= self.requestGeneration then
        return false, "stale_request"
    end

    local requestOK, allowed, replayOrReason = pcall(
        self.bridge.requestReplaySnapshot,
        self.bridge
    )
    if not requestOK or allowed ~= true then
        return self:_fail(requestOK
            and (replayOrReason or "replay_not_allowed")
            or "replay_request_failed")
    end
    -- InvokeServer yields. stop()/destroy() may invalidate this request while
    -- it is in flight, so re-check the generation before touching the Machine.
    if self.destroyed or generation ~= self.requestGeneration then
        return false, "stale_request"
    end

    local applyOK, applied, applyReason
    if isExtension then
        applyOK, applied, applyReason = pcall(
            self.replayer.extend,
            self.replayer,
            replayOrReason
        )
    else
        applyOK, applied, applyReason = pcall(
            self.replayer.load,
            self.replayer,
            replayOrReason
        )
    end
    if not applyOK then
        return self:_fail("replay_apply_failed")
    end
    if applied ~= true then
        return self:_fail(applyReason or "replay_rejected")
    end

    if not isFiniteNonNegative(replayOrReason.serverTime) then
        return self:_fail("replay_server_time_invalid")
    end
    self.lastReplayServerTime = replayOrReason.serverTime
    self.requestPending = false
    self.replayRequests = self.replayRequests + 1
    if isExtension then
        self.replayExtensions = self.replayExtensions + 1
    end
    self.phase = "replaying"
    self.lastError = nil
    return true
end

function HouseSessionRuntime:_resumeLiveSession()
    -- Set the phase before draining deferred updates so callbacks do not start
    -- another replay while the bridge applies the already-queued live events.
    self.phase = "running"
    local resumed, resumeResult = pcall(
        self.bridge.resumeUpdates,
        self.bridge
    )
    if not resumed or resumeResult ~= true then
        return self:_fail("bridge_resume_failed")
    end
    if self.phase == "ended" then
        return true
    end

    local started, startResult = pcall(self.runner.start, self.runner)
    if not started or startResult ~= true then
        return self:_fail("runner_start_failed")
    end
    self.lastError = nil
    return true
end

function HouseSessionRuntime:_finishReplay()
    local timeOK, currentServerTime = pcall(self.getServerTimeNow)
    if not timeOK or not isFiniteNonNegative(currentServerTime)
        or self.lastReplayServerTime == nil
        or currentServerTime < self.lastReplayServerTime then
        return self:_fail("server_clock_unavailable_or_regressed")
    end

    if currentServerTime - self.lastReplayServerTime
        >= self.refreshIntervalSeconds then
        return self:_requestReplay(true)
    end
    return self:_resumeLiveSession()
end

function HouseSessionRuntime:_onHeartbeat(deltaTime)
    if self.destroyed or self.phase ~= "replaying" then
        return
    end
    if not isFiniteNonNegative(deltaTime) then
        self:_fail("invalid_heartbeat_delta")
        return
    end

    local requestedBudget = math.floor(
        deltaTime * self.replayInstructionsPerSecond
    )
    local instructionBudget = math.min(
        self.maxInstructionsPerHeartbeat,
        math.max(1, requestedBudget)
    )
    local advanceOK, advanced, done = pcall(
        self.replayer.advance,
        self.replayer,
        instructionBudget
    )
    if not advanceOK or advanced ~= true then
        self:_fail(advanceOK and (done or "replay_advance_failed")
            or "replay_advance_failed")
        return
    end
    self.heartbeatAdvances = self.heartbeatAdvances + 1
    if done == true then
        self:_finishReplay()
    end
end

function HouseSessionRuntime:_onSessionUpdate(houseId, eventData, snapshot)
    if self.destroyed then
        return
    end
    local eventType = type(eventData) == "table"
        and eventData.eventType or nil
    if eventType == "session_ended" then
        self.requestGeneration = self.requestGeneration + 1
        self.requestPending = false
        pcall(self.runner.stop, self.runner)
        self.phase = "ended"
        self.lastError = nil
        return
    end

    if self.phase == "idle" or self.phase == "ended"
        or (self.phase == "failed" and eventType == "session_started") then
        self:_requestReplay(false)
    end
end

function HouseSessionRuntime:start()
    if self.destroyed then
        return false, "destroyed"
    end
    if self.started then
        return true
    end

    local connected, connection = pcall(
        self.heartbeatSignal.Connect,
        self.heartbeatSignal,
        function(deltaTime)
            self:_onHeartbeat(deltaTime)
        end
    )
    if not connected or connection == nil then
        return false, "heartbeat_connection_failed"
    end
    self.heartbeatConnection = connection

    self.previousSessionUpdateCallback = self.bridge.onSessionUpdate
    local previous = self.previousSessionUpdateCallback
    self.installedSessionUpdateCallback = function(houseId, eventData, snapshot, bridge)
        if type(previous) == "function" then
            pcall(previous, houseId, eventData, snapshot, bridge)
        end
        self:_onSessionUpdate(houseId, eventData, snapshot)
    end
    self.bridge.onSessionUpdate = self.installedSessionUpdateCallback

    local bridgeStarted, bridgeResult = pcall(
        self.bridge.start,
        self.bridge
    )
    if not bridgeStarted or bridgeResult ~= true then
        disconnect(self.heartbeatConnection)
        self.heartbeatConnection = nil
        self.bridge.onSessionUpdate = self.previousSessionUpdateCallback
        self.installedSessionUpdateCallback = nil
        return false, "bridge_start_failed"
    end

    self.started = true
    self.lastError = nil
    return true
end

function HouseSessionRuntime:stop()
    if self.destroyed then
        return false, "destroyed"
    end
    self.requestGeneration = self.requestGeneration + 1
    self.requestPending = false
    disconnect(self.heartbeatConnection)
    self.heartbeatConnection = nil

    local stopped, stopResult = pcall(self.runner.stop, self.runner)
    local bridgeStopped, bridgeResult = pcall(self.bridge.stop, self.bridge)
    local snapshot = nil
    if type(self.bridge.getSnapshot) == "function" then
        local ok, value = pcall(self.bridge.getSnapshot, self.bridge)
        if ok then
            snapshot = value
        end
    end
    if snapshot ~= nil and snapshot.updatesSuspended == true then
        pcall(self.bridge.resumeUpdates, self.bridge)
    end

    if self.bridge.onSessionUpdate == self.installedSessionUpdateCallback then
        self.bridge.onSessionUpdate = self.previousSessionUpdateCallback
    end
    self.installedSessionUpdateCallback = nil
    self.previousSessionUpdateCallback = nil
    self.started = false
    self.phase = "idle"
    if not stopped or stopResult == false then
        return false, "runner_stop_failed"
    end
    if not bridgeStopped or bridgeResult == false then
        return false, "bridge_stop_failed"
    end
    return true
end

function HouseSessionRuntime:getSnapshot()
    return {
        started = self.started,
        destroyed = self.destroyed,
        phase = self.phase,
        requestPending = self.requestPending,
        replayRequests = self.replayRequests,
        replayExtensions = self.replayExtensions,
        heartbeatAdvances = self.heartbeatAdvances,
        lastReplayServerTime = self.lastReplayServerTime,
        lastError = self.lastError,
    }
end

function HouseSessionRuntime:destroy()
    if self.destroyed then
        return true
    end

    -- stop() disconnects the live loops first. Then release the owned runner
    -- surface and the bridge's bindings/router/sender even if one cleanup fails.
    local stopped, stopReason = self:stop()
    local runnerOK, runnerResult, runnerReason = pcall(
        self.runner.destroy,
        self.runner
    )
    local bridgeOK, bridgeResult, bridgeReason = pcall(
        self.bridge.destroy,
        self.bridge
    )

    self.destroyed = true
    self.phase = "destroyed"

    if not stopped then
        self.lastError = stopReason or "session_stop_failed"
        return false, self.lastError
    end
    if not runnerOK or runnerResult ~= true then
        self.lastError = runnerOK
            and (runnerReason or "runner_destroy_failed")
            or "runner_destroy_failed"
        return false, self.lastError
    end
    if not bridgeOK or bridgeResult ~= true then
        self.lastError = bridgeOK
            and (bridgeReason or "bridge_destroy_failed")
            or "bridge_destroy_failed"
        return false, self.lastError
    end

    self.lastError = nil
    return true
end

return HouseSessionRuntime
