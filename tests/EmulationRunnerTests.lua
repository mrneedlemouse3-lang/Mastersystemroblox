-- Deterministic tests for the client-side emulation clock and presenter.
local EmulationRunner = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("EmulationRunner"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newSignal()
    local signal = { callbacks = {} }
    function signal:Connect(callback)
        local connection = { Connected = true }
        function connection:Disconnect()
            self.Connected = false
        end
        table.insert(self.callbacks, {
            callback = callback,
            connection = connection,
        })
        return connection
    end
    function signal:Fire(deltaTime)
        for _, listener in ipairs(self.callbacks) do
            if listener.connection.Connected then
                listener.callback(deltaTime)
            end
        end
    end
    function signal:getConnectedCount()
        local count = 0
        for _, listener in ipairs(self.callbacks) do
            if listener.connection.Connected then
                count = count + 1
            end
        end
        return count
    end
    return signal
end

local function newFixture(options)
    options = options or {}
    local signal = newSignal()
    local vdp = {
        region = options.region or "ntsc",
    }
    function vdp:getTStatesPerScanline()
        return options.scanlineTStates or 10
    end
    function vdp:getScanlinesPerFrame()
        return options.scanlinesPerFrame or 2
    end

    local machine = {
        vdp = vdp,
        totalTStates = 0,
        frameCount = 0,
        audioSamples = { 11, 22 },
        audioDrainCount = 0,
        shouldFail = options.shouldFail == true,
    }
    machine.frameTStates = vdp:getTStatesPerScanline()
        * vdp:getScanlinesPerFrame()
    function machine:runFor(budget)
        if self.shouldFail then
            error("synthetic machine failure")
        end
        local consumed = budget + 1
        self.totalTStates = self.totalTStates + consumed
        self.frameCount = math.floor(self.totalTStates / self.frameTStates)
        return consumed
    end
    function machine:getFrameCount()
        return self.frameCount
    end
    function machine:getVideoFrame()
        return { frame = self.frameCount }
    end
    function machine:drainAudioSamples(maxSamples)
        self.audioDrainCount = self.audioDrainCount + 1
        local samples = {}
        local count = math.min(maxSamples or #self.audioSamples, #self.audioSamples)
        for index = 1, count do
            samples[index] = self.audioSamples[index]
        end
        for index = 1, count do
            table.remove(self.audioSamples, 1)
        end
        return samples
    end

    local surface = { frames = {}, destroyed = false }
    function surface:update(frame, suppliedVDP)
        table.insert(self.frames, {
            frame = frame.frame,
            vdp = suppliedVDP,
        })
        return true, #self.frames
    end
    function surface:destroy()
        self.destroyed = true
        return true
    end

    local runService = { PreRender = signal }
    return {
        signal = signal,
        machine = machine,
        surface = surface,
        runService = runService,
    }
end

local function run()
    -- NTSC clock, initial presentation, instruction overshoot debt,
    -- frame-triggered presentation and audio delivery.
    local fixture = newFixture()
    local deliveredAudio = {}
    local runner = EmulationRunner.new({
        machine = fixture.machine,
        surface = fixture.surface,
        runService = fixture.runService,
        cpuClockHz = 100,
        maxCatchUpFrames = 2,
        onAudioSamples = function(samples)
            table.insert(deliveredAudio, samples)
        end,
    })

    expectEqual(runner:start(), true, "runner starts")
    expectEqual(runner:start(), true, "starting twice is idempotent")
    expectEqual(fixture.signal:getConnectedCount(), 1,
        "starting twice creates one render connection")
    expectEqual(#fixture.surface.frames, 1, "initial frame is presented")
    expectEqual(fixture.surface.frames[1].frame, 0, "initial frame index")
    expectEqual(runner:advance(0.1), true, "first clock slice advances")
    expectEqual(#fixture.surface.frames, 1,
        "no frame is presented before VDP completes one")
    expectEqual(runner:advance(0.1), true, "second clock slice advances")
    expectEqual(#fixture.surface.frames, 2, "completed frame is presented")
    expectEqual(fixture.surface.frames[2].frame, 1, "new frame index")
    expectEqual(fixture.machine.audioDrainCount, 2,
        "audio buffer is drained once per clock slice")
    expectEqual(#deliveredAudio, 1,
        "audio callback only receives non-empty batches")
    expectEqual(#deliveredAudio[1], 2, "audio samples are delivered")
    expectEqual(runner:getSnapshot().accumulatedTStates, -1,
        "instruction overshoot is retained as cycle debt")
    expectEqual(runner:getSnapshot().frameTStates, 20,
        "frame budget comes from VDP timing")

    fixture.signal:Fire(0.01)
    expectEqual(runner:getSnapshot().running, true,
        "PreRender signal advances while running")
    runner:stop()
    expectEqual(runner:getSnapshot().running, false, "runner stops")
    expectEqual(fixture.signal:getConnectedCount(), 0,
        "stopping disconnects PreRender")
    expectEqual(runner:advance(1), false, "stopped runner does not advance")
    expectEqual(runner:start(), true, "runner can be restarted")
    runner:destroy()
    expectEqual(runner:getSnapshot().destroyed, true, "runner is destroyed")
    expectEqual(fixture.surface.destroyed, false,
        "surface is not destroyed unless ownership is explicit")
    expectEqual(fixture.signal:getConnectedCount(), 0,
        "destroy disconnects PreRender")

    -- PAL uses the PAL VDP frame geometry and PAL Z80 input clock.
    local palFixture = newFixture({
        region = "pal",
        scanlineTStates = 230,
        scanlinesPerFrame = 313,
    })
    local palRunner = EmulationRunner.new({
        machine = palFixture.machine,
        surface = palFixture.surface,
        runService = palFixture.runService,
    })
    expectEqual(palRunner:getSnapshot().cpuClockHz, 3546893,
        "PAL clock frequency")
    expectEqual(palRunner:getSnapshot().frameTStates, 71990,
        "PAL frame T-state count")
    palRunner:destroy()

    local mismatchOK = pcall(function()
        EmulationRunner.new({
            machine = palFixture.machine,
            surface = palFixture.surface,
            runService = palFixture.runService,
            region = "ntsc",
        })
    end)
    expectEqual(mismatchOK, false, "runner rejects region/VDP mismatch")

    -- A long render stall is bounded and the discarded time is observable.
    local stallFixture = newFixture()
    local stallRunner = EmulationRunner.new({
        machine = stallFixture.machine,
        surface = stallFixture.surface,
        runService = stallFixture.runService,
        cpuClockHz = 100,
        maxCatchUpFrames = 2,
    })
    expectEqual(stallRunner:start(), true, "stall runner starts")
    expectEqual(stallRunner:advance(10), true, "large delta is bounded")
    expectEqual(stallRunner:getSnapshot().droppedTStates, 960,
        "excess catch-up time is counted")
    expectEqual(stallRunner:getSnapshot().skippedFrames, 1,
        "unpresented intermediate frames are counted")
    expectEqual(#stallFixture.machine.audioSamples, 0,
        "audio drains even with no attached sink")
    stallRunner:destroy()

    -- Machine failures stop the render connection and surface a diagnostic.
    local failureFixture = newFixture({ shouldFail = true })
    local failureRunner = EmulationRunner.new({
        machine = failureFixture.machine,
        surface = failureFixture.surface,
        runService = failureFixture.runService,
    })
    local reportedError
    failureRunner.onError = function(reason)
        reportedError = reason
    end
    expectEqual(failureRunner:start(), true, "failure runner starts")
    local advanced, reason = failureRunner:advance(0.1)
    expectEqual(advanced, false, "machine failure is reported")
    expectEqual(reason, "machine_run_failed", "machine failure reason")
    expectEqual(reportedError, "machine_run_failed",
        "failure callback is notified")
    expectEqual(failureRunner:getSnapshot().running, false,
        "machine failure stops the runner")
    failureRunner:destroy()

    -- Invalid time cannot inject negative, NaN or infinite cycle budgets.
    local invalidFixture = newFixture()
    local invalidRunner = EmulationRunner.new({
        machine = invalidFixture.machine,
        surface = invalidFixture.surface,
        runService = invalidFixture.runService,
    })
    expectEqual(invalidRunner:start(), true, "invalid-time runner starts")
    local invalid, invalidReason = invalidRunner:advance(-0.1)
    expectEqual(invalid, false, "negative delta is rejected")
    expectEqual(invalidReason, "invalid_delta_time",
        "negative delta rejection reason")
    invalidRunner:stop()
    expectEqual(invalidRunner:start(), true, "runner restarts after stop")
    invalid, invalidReason = invalidRunner:advance(0 / 0)
    expectEqual(invalid, false, "NaN delta is rejected")
    expectEqual(invalidReason, "invalid_delta_time", "NaN rejection reason")
    invalidRunner:destroy()

    -- The runner may explicitly own the surface when a session tears down.
    local ownedFixture = newFixture()
    local ownedRunner = EmulationRunner.new({
        machine = ownedFixture.machine,
        surface = ownedFixture.surface,
        runService = ownedFixture.runService,
        ownsSurface = true,
    })
    expectEqual(ownedRunner:destroy(), true, "owned runner destroys")
    expectEqual(ownedFixture.surface.destroyed, true,
        "owned surface is released")

    return true
end

return { run = run }
