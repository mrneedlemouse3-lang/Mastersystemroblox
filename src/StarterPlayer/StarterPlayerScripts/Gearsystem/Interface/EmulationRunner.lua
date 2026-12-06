-- Client-side fixed-clock coordinator for one local Master System machine.
-- The session layer supplies the machine, display surface and optional audio sink.
-- This module deliberately does not create sessions, load ROMs or own the UI.

local EmulationRunner = {}
EmulationRunner.__index = EmulationRunner

local REGION_CLOCKS = {
    ntsc = 3579545,
    pal = 3546893,
}

local function isFiniteNonNegative(value)
    return type(value) == "number"
        and value == value
        and value >= 0
        and value < math.huge
end

local function isPositiveInteger(value)
    return type(value) == "number"
        and value % 1 == 0
        and value > 0
        and value < math.huge
end

local function disconnect(connection)
    if connection ~= nil then
        pcall(function()
            connection:Disconnect()
        end)
    end
end

function EmulationRunner.new(options)
    assert(type(options) == "table", "EmulationRunner options are required")

    local machine = options.machine
    assert(type(machine) == "table", "A local Machine instance is required")
    assert(type(machine.runFor) == "function", "Machine must implement runFor()")
    assert(type(machine.getFrameCount) == "function",
        "Machine must implement getFrameCount()")
    assert(type(machine.getVideoFrame) == "function",
        "Machine must implement getVideoFrame()")
    assert(type(machine.drainAudioSamples) == "function",
        "Machine must implement drainAudioSamples()")
    assert(type(machine.vdp) == "table", "Machine must expose its VDP")
    assert(type(machine.vdp.getTStatesPerScanline) == "function"
        and type(machine.vdp.getScanlinesPerFrame) == "function",
        "VDP must expose its scanline timing")

    local surface = options.surface
    assert(type(surface) == "table" and type(surface.update) == "function",
        "A frame surface with update() is required")

    local runService = options.runService
    assert(runService ~= nil, "RunService is required")
    -- PreRender is the current client render event. RenderStepped remains a
    -- fallback for older mocks/environments, not the preferred production path.
    local renderSignal = runService.PreRender or runService.RenderStepped
    assert(renderSignal ~= nil and type(renderSignal.Connect) == "function",
        "RunService must expose PreRender or RenderStepped")

    local region = options.region or machine.vdp.region or "ntsc"
    local defaultClock = REGION_CLOCKS[region]
    assert(defaultClock ~= nil, "Region must be 'ntsc' or 'pal'")
    if machine.vdp.region ~= nil then
        assert(region == machine.vdp.region,
            "Runner region must match the Machine VDP region")
    end

    local cpuClockHz = options.cpuClockHz or defaultClock
    assert(isPositiveInteger(cpuClockHz),
        "CPU clock must be a positive integer")

    local scanlineTStates = machine.vdp:getTStatesPerScanline()
    local scanlinesPerFrame = machine.vdp:getScanlinesPerFrame()
    assert(isPositiveInteger(scanlineTStates),
        "VDP scanline duration must be a positive integer")
    assert(isPositiveInteger(scanlinesPerFrame),
        "VDP frame height must be a positive integer")

    local maxCatchUpFrames = options.maxCatchUpFrames or 2
    assert(isPositiveInteger(maxCatchUpFrames),
        "maxCatchUpFrames must be a positive integer")
    local maxAudioSamples = options.maxAudioSamples
    if maxAudioSamples ~= nil then
        assert(type(maxAudioSamples) == "number"
            and maxAudioSamples % 1 == 0 and maxAudioSamples >= 0,
            "maxAudioSamples must be a non-negative integer")
    end

    local self = setmetatable({}, EmulationRunner)
    self.machine = machine
    self.surface = surface
    self.runService = runService
    self.renderSignal = renderSignal
    self.region = region
    self.cpuClockHz = cpuClockHz
    self.frameTStates = scanlineTStates * scanlinesPerFrame
    self.maxCatchUpFrames = maxCatchUpFrames
    self.maxAudioSamples = maxAudioSamples
    self.onAudioSamples = options.onAudioSamples
    self.onError = options.onError
    self.ownsSurface = options.ownsSurface == true
    self.accumulatedTStates = 0
    self.totalExecutedTStates = 0
    self.droppedTStates = 0
    self.presentedFrames = 0
    self.skippedFrames = 0
    self.lastPresentedFrame = nil
    self.lastError = nil
    self.connection = nil
    self.running = false
    self.destroyed = false
    return self
end

function EmulationRunner:_stopConnection()
    disconnect(self.connection)
    self.connection = nil
    self.running = false
end

function EmulationRunner:_fail(reason)
    self.lastError = reason
    self:_stopConnection()
    if type(self.onError) == "function" then
        pcall(self.onError, reason)
    end
    return false, reason
end

function EmulationRunner:_presentFrame(frameCount)
    local frameOK, frame = pcall(self.machine.getVideoFrame, self.machine)
    if not frameOK then
        return self:_fail("video_frame_unavailable")
    end

    local updateOK, updated, detail = pcall(
        self.surface.update,
        self.surface,
        frame,
        self.machine.vdp
    )
    if not updateOK then
        return self:_fail("surface_update_failed")
    end
    if updated ~= true then
        return self:_fail(detail or "surface_update_rejected")
    end

    if self.lastPresentedFrame ~= nil
        and frameCount > self.lastPresentedFrame + 1 then
        self.skippedFrames = self.skippedFrames
            + frameCount - self.lastPresentedFrame - 1
    end
    self.lastPresentedFrame = frameCount
    self.presentedFrames = self.presentedFrames + 1
    return true
end

function EmulationRunner:_drainAudio()
    local drained, samples
    if self.maxAudioSamples == nil then
        drained, samples = pcall(
            self.machine.drainAudioSamples,
            self.machine
        )
    else
        drained, samples = pcall(
            self.machine.drainAudioSamples,
            self.machine,
            self.maxAudioSamples
        )
    end
    if not drained then
        return self:_fail("audio_samples_unavailable")
    end

    if type(self.onAudioSamples) == "function"
        and type(samples) == "table" and #samples > 0 then
        local delivered = pcall(self.onAudioSamples, samples)
        if not delivered then
            return self:_fail("audio_callback_failed")
        end
    end
    -- Samples are drained even without a sink so the PSG ring buffer cannot
    -- accumulate stale audio while a session is running without output.
    return true
end

function EmulationRunner:start()
    if self.destroyed then
        return false, "destroyed"
    end
    if self.running then
        return true
    end

    local frameCountOK, frameCount = pcall(
        self.machine.getFrameCount,
        self.machine
    )
    if not frameCountOK or not isFiniteNonNegative(frameCount)
        or frameCount % 1 ~= 0 then
        return self:_fail("frame_counter_unavailable")
    end

    if self.lastPresentedFrame == nil then
        local presented, reason = self:_presentFrame(frameCount)
        if not presented then
            return false, reason
        end
    end

    local connected, connection = pcall(function()
        return self.renderSignal:Connect(function(deltaTime)
            self:advance(deltaTime)
        end)
    end)
    if not connected or connection == nil then
        return self:_fail("render_connection_failed")
    end

    self.connection = connection
    self.running = true
    self.lastError = nil
    return true
end

-- Advance the local console by wall-clock time. Instruction-boundary
-- overshoot is carried as cycle debt instead of causing long-term speed drift.
function EmulationRunner:advance(deltaTime)
    if self.destroyed then
        return false, "destroyed"
    end
    if not self.running then
        return false, "not_running"
    end
    if not isFiniteNonNegative(deltaTime) then
        return self:_fail("invalid_delta_time")
    end

    local pending = self.accumulatedTStates + deltaTime * self.cpuClockHz
    local maximumPending = self.frameTStates * self.maxCatchUpFrames
    if pending > maximumPending then
        self.droppedTStates = self.droppedTStates
            + pending - maximumPending
        pending = maximumPending
    end

    local budget = math.floor(pending)
    if budget < 1 then
        self.accumulatedTStates = pending
        return true, 0
    end

    local ran, consumed = pcall(self.machine.runFor, self.machine, budget)
    if not ran then
        return self:_fail("machine_run_failed")
    end
    if type(consumed) ~= "number" or consumed % 1 ~= 0
        or consumed < budget then
        return self:_fail("invalid_machine_clock_result")
    end

    self.accumulatedTStates = pending - consumed
    self.totalExecutedTStates = self.totalExecutedTStates + consumed

    local frameCountOK, frameCount = pcall(
        self.machine.getFrameCount,
        self.machine
    )
    if not frameCountOK or not isFiniteNonNegative(frameCount)
        or frameCount % 1 ~= 0 then
        return self:_fail("frame_counter_unavailable")
    end
    if frameCount ~= self.lastPresentedFrame then
        local presented, reason = self:_presentFrame(frameCount)
        if not presented then
            return false, reason
        end
    end

    local audioOK, audioReason = self:_drainAudio()
    if not audioOK then
        return false, audioReason
    end
    return true, consumed
end

function EmulationRunner:stop()
    self:_stopConnection()
    return true
end

function EmulationRunner:getSnapshot()
    return {
        running = self.running,
        destroyed = self.destroyed,
        region = self.region,
        cpuClockHz = self.cpuClockHz,
        frameTStates = self.frameTStates,
        accumulatedTStates = self.accumulatedTStates,
        totalExecutedTStates = self.totalExecutedTStates,
        droppedTStates = self.droppedTStates,
        presentedFrames = self.presentedFrames,
        skippedFrames = self.skippedFrames,
        lastPresentedFrame = self.lastPresentedFrame,
        lastError = self.lastError,
    }
end

function EmulationRunner:destroy()
    if self.destroyed then
        return true
    end
    self:stop()
    if self.ownsSurface and type(self.surface.destroy) == "function" then
        pcall(self.surface.destroy, self.surface)
    end
    self.destroyed = true
    return true
end

return EmulationRunner
