-- Tests the house-level replay/runner lifecycle coordinator.
local HouseSessionRuntime = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("HouseSessionRuntime"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newSignal()
    local signal = { callbacks = {} }
    function signal:Connect(callback)
        local connection = { connected = true }
        function connection:Disconnect()
            self.connected = false
        end
        table.insert(signal.callbacks, { callback = callback, connection = connection })
        return connection
    end
    function signal:Fire(...)
        for _, entry in ipairs(self.callbacks) do
            if entry.connection.connected then
                entry.callback(...)
            end
        end
    end
    function signal:activeCount()
        local count = 0
        for _, entry in ipairs(self.callbacks) do
            if entry.connection.connected then
                count = count + 1
            end
        end
        return count
    end
    return signal
end

local function newReplay(serverTime)
    return {
        houseId = "house-a",
        sessionId = 17,
        serverTime = serverTime or 100,
        events = {},
    }
end

local function newFixture(options)
    options = options or {}
    local heartbeat = newSignal()
    local scheduled = {}
    local machine = {}
    local runner = {
        machine = machine,
        starts = 0,
        stops = 0,
        destroys = 0,
    }
    function runner:start()
        self.starts = self.starts + 1
        return true
    end
    function runner:stop()
        self.stops = self.stops + 1
        return true
    end
    function runner:destroy()
        self.destroys = self.destroys + 1
        return true
    end

    local replayer = {
        machine = machine,
        loads = 0,
        extensions = 0,
        advances = 0,
        advanceDone = true,
        advanceBudget = nil,
    }
    function replayer:load(replay)
        self.loads = self.loads + 1
        self.lastReplay = replay
        return options.loadResult ~= false, options.loadReason
    end
    function replayer:extend(replay)
        self.extensions = self.extensions + 1
        self.lastReplay = replay
        return options.extendResult ~= false, options.extendReason
    end
    function replayer:advance(budget)
        self.advances = self.advances + 1
        self.advanceBudget = budget
        return true, self.advanceDone
    end

    local bridge = {
        started = false,
        stopped = false,
        suspended = false,
        resumes = 0,
        requests = 0,
        destroys = 0,
        onSessionUpdate = options.previousCallback,
        replay = newReplay(options.replayServerTime or 100),
    }
    function bridge:start()
        self.started = true
        return true
    end
    function bridge:stop()
        self.stopped = true
        return true
    end
    function bridge:suspendUpdates()
        self.suspended = true
        return true, 0
    end
    function bridge:resumeUpdates()
        self.suspended = false
        self.resumes = self.resumes + 1
        return true, 0
    end
    function bridge:requestReplaySnapshot()
        self.requests = self.requests + 1
        if type(options.onRequest) == "function" then
            options.onRequest(self)
        end
        if options.requestResult == false then
            return false, options.requestReason or "replay_denied"
        end
        self.replay.serverTime = (options.replayServerTime or 100)
            + (self.requests - 1) * 3
        return true, self.replay
    end
    function bridge:getSnapshot()
        return { updatesSuspended = self.suspended }
    end
    function bridge:destroy()
        self.destroys = self.destroys + 1
        self.stopped = true
        return true
    end

    local now = options.now or 100
    local runtime = HouseSessionRuntime.new({
        bridge = bridge,
        runner = runner,
        replayer = replayer,
        heartbeatSignal = heartbeat,
        spawn = function(callback)
            table.insert(scheduled, callback)
            return true
        end,
        getServerTimeNow = function()
            return now
        end,
        maxInstructionsPerHeartbeat = options.maxInstructionsPerHeartbeat or 37,
        replayInstructionsPerSecond = options.replayInstructionsPerSecond or 2220,
        refreshIntervalSeconds = options.refreshIntervalSeconds or 2,
        onError = options.onError,
    })

    return {
        heartbeat = heartbeat,
        scheduled = scheduled,
        machine = machine,
        runner = runner,
        replayer = replayer,
        bridge = bridge,
        runtime = runtime,
        setNow = function(value)
            now = value
        end,
        fireUpdate = function(eventType)
            bridge.onSessionUpdate("house-a", { eventType = eventType }, {})
        end,
        runScheduled = function()
            local callback = table.remove(scheduled, 1)
            assert(callback ~= nil, "expected a scheduled replay request")
            callback()
        end,
    }
end

local function run()
    local fixture = newFixture()
    expectEqual(fixture.runtime:start(), true, "runtime starts")
    expectEqual(fixture.bridge.started, true, "runtime starts the client bridge")
    expectEqual(fixture.heartbeat:activeCount(), 1,
        "runtime subscribes to Heartbeat")

    fixture.fireUpdate("session_started")
    expectEqual(fixture.runtime:getSnapshot().phase, "requesting",
        "first session update starts replay request")
    expectEqual(fixture.runner.stops, 1,
        "runner remains stopped during replay setup")
    expectEqual(fixture.bridge.suspended, true,
        "live input updates are suspended during reconstruction")
    expectEqual(#fixture.scheduled, 1,
        "network replay request is dispatched asynchronously")

    fixture.runScheduled()
    expectEqual(fixture.bridge.requests, 1, "server replay is requested")
    expectEqual(fixture.replayer.loads, 1, "initial history loads into Machine")
    expectEqual(fixture.runtime:getSnapshot().phase, "replaying",
        "runtime enters bounded replay phase")

    fixture.heartbeat:Fire(1 / 60)
    expectEqual(fixture.replayer.advances, 1,
        "Heartbeat advances the replay")
    expectEqual(fixture.replayer.advanceBudget, 37,
        "replay instruction work is bounded per Heartbeat")
    expectEqual(fixture.bridge.suspended, false,
        "bridge resumes after successful catch-up")
    expectEqual(fixture.runner.starts, 1,
        "live emulation starts only after reconstruction")
    expectEqual(fixture.runtime:getSnapshot().phase, "running",
        "runtime reaches live phase")

    fixture.fireUpdate("controller_input")
    expectEqual(#fixture.scheduled, 0,
        "ordinary live input does not trigger another full replay")
    fixture.fireUpdate("session_ended")
    expectEqual(fixture.runner.stops, 2,
        "session end stops the emulation runner")
    expectEqual(fixture.runtime:getSnapshot().phase, "ended",
        "session end is represented explicitly")

    expectEqual(fixture.runtime:stop(), true, "runtime stops cleanly")
    expectEqual(fixture.heartbeat:activeCount(), 0,
        "stop disconnects Heartbeat")
    expectEqual(fixture.bridge.stopped, true,
        "stop disconnects bridge listeners")
    expectEqual(fixture.runtime:destroy(), true, "runtime destroys")
    expectEqual(fixture.runner.destroys, 1,
        "destroy releases the runner and its owned display surface")
    expectEqual(fixture.bridge.destroys, 1,
        "destroy releases bridge bindings, router and sender")

    local failed = newFixture({
        loadResult = false,
        loadReason = "history_incomplete",
    })
    expectEqual(failed.runtime:start(), true, "failure fixture starts")
    failed.fireUpdate("spectator_joined")
    failed.runScheduled()
    expectEqual(failed.runtime:getSnapshot().phase, "failed",
        "incomplete history fails closed")
    expectEqual(failed.runner.starts, 0,
        "machine is never started after invalid replay")
    expectEqual(failed.bridge.suspended, false,
        "bridge is released after a replay failure")
    expectEqual(failed.bridge.resumes, 1,
        "failure drains queued updates instead of freezing input")

    local stale = newFixture()
    expectEqual(stale.runtime:start(), true, "stale fixture starts")
    stale.fireUpdate("session_started")
    expectEqual(stale.runtime:stop(), true,
        "stop invalidates an outstanding replay request")
    stale.runScheduled()
    expectEqual(stale.bridge.requests, 0,
        "stale asynchronous work cannot request or mutate replay")
    expectEqual(stale.runner.starts, 0,
        "stale replay cannot restart the runner")

    local asyncStop
    asyncStop = newFixture({
        onRequest = function()
            asyncStop.runtime:stop()
        end,
    })
    expectEqual(asyncStop.runtime:start(), true,
        "in-flight fixture starts")
    asyncStop.fireUpdate("session_started")
    asyncStop.runScheduled()
    expectEqual(asyncStop.bridge.requests, 1,
        "in-flight request reaches the simulated server")
    expectEqual(asyncStop.replayer.loads, 0,
        "a response arriving after stop cannot mutate the Machine")
    expectEqual(asyncStop.runner.starts, 0,
        "a response arriving after stop cannot restart the runner")

    local refresh = newFixture({
        replayServerTime = 100,
        now = 103,
    })
    expectEqual(refresh.runtime:start(), true, "refresh fixture starts")
    refresh.fireUpdate("session_started")
    refresh.runScheduled()
    refresh.heartbeat:Fire(1 / 60)
    expectEqual(refresh.runtime:getSnapshot().phase, "refreshing",
        "slow reconstruction requests a newer server checkpoint")
    expectEqual(#refresh.scheduled, 1,
        "refresh request is asynchronous")
    refresh.runScheduled()
    expectEqual(refresh.replayer.extensions, 1,
        "new timeline extends rather than resets the reconstructed Machine")
    refresh.setNow(103)
    refresh.heartbeat:Fire(1 / 60)
    expectEqual(refresh.runner.starts, 1,
        "runner starts after the extended replay catches up")

    local scaled = newFixture({
        maxInstructionsPerHeartbeat = 1000,
        replayInstructionsPerSecond = 6000,
    })
    expectEqual(scaled.runtime:start(), true, "scaled-budget fixture starts")
    scaled.fireUpdate("session_started")
    scaled.runScheduled()
    scaled.heartbeat:Fire(1 / 30)
    expectEqual(scaled.replayer.advanceBudget, 200,
        "replay budget scales with actual Heartbeat delta time")

    local capped = newFixture({
        maxInstructionsPerHeartbeat = 100,
        replayInstructionsPerSecond = 9000,
    })
    expectEqual(capped.runtime:start(), true, "capped-budget fixture starts")
    capped.fireUpdate("session_started")
    capped.runScheduled()
    capped.heartbeat:Fire(1 / 30)
    expectEqual(capped.replayer.advanceBudget, 100,
        "replay budget never exceeds its per-Heartbeat cap")

    return true
end

return { run = run }
