--[[
    Gearsystem Core - Sega Master System SN76489-compatible PSG

    Deterministic four-channel sound generator. The SMS implementation uses
    a 16-bit noise LFSR with feedback taps 0 and 3. PSG clocking is derived
    from Z80 T-states through the chip's divide-by-16 input clock.

    This module produces normalized mono samples but has no Roblox audio
    dependency. Exact analog output levels, DC behavior and chip revision
    quirks still require hardware/reference-ROM validation.
]]
local PSG = {}
PSG.__index = PSG

local NTSC_INPUT_CLOCK_HZ = 3579545
local PAL_INPUT_CLOCK_HZ = 3546893
local INPUT_DIVIDER = 16
local MAX_SAMPLE_RATE = 192000
local DEFAULT_SAMPLE_CAPACITY = 8192

-- SN76489 attenuation steps are approximately 2 dB each. Register value
-- 15 mutes the channel. Values are normalized linear amplitudes.
local ATTENUATION = {
    1.000000, 0.794328, 0.630957, 0.501187,
    0.398107, 0.316228, 0.251189, 0.199526,
    0.158489, 0.125893, 0.100000, 0.079433,
    0.063096, 0.050119, 0.039811, 0.000000,
}

local function assertInteger(value, minimum, maximum, label)
    assert(type(value) == "number" and value % 1 == 0
        and value >= minimum and value <= maximum,
        string.format("%s must be an integer from %d to %d",
            label, minimum, maximum))
    return value
end

local function effectiveTonePeriod(value)
    -- SMS integrated PSG behavior: tone dividers 0 and 1 hold output high.
    return value
end

local function copyArray(source)
    local result = {}
    for index, value in ipairs(source) do
        result[index] = value
    end
    return result
end

local function updateToneRegister(self, index, value)
    -- The register is the reload value, not the live countdown. A write
    -- changes the next reload without resetting the current half-wave.
    self.toneRegisters[index] = value
    if value <= 1 then
        self.toneOutputs[index] = true
    end
end

function PSG.new(options)
    options = options or {}
    assert(type(options) == "table", "PSG options must be a table")

    local sampleRate = options.sampleRate or 0
    assertInteger(sampleRate, 0, MAX_SAMPLE_RATE, "Sample rate")
    local region = options.region or "ntsc"
    assert(region == "ntsc" or region == "pal", "PSG region must be ntsc or pal")

    local sampleCapacity = options.sampleBufferCapacity or DEFAULT_SAMPLE_CAPACITY
    assertInteger(sampleCapacity, 1, 1048576, "Sample buffer capacity")

    local self = setmetatable({}, PSG)
    self.region = region
    self.inputClockHz = region == "pal" and PAL_INPUT_CLOCK_HZ or NTSC_INPUT_CLOCK_HZ
    self.toneRegisters = { 0, 0, 0 }
    self.volumeRegisters = { 15, 15, 15, 15 }
    self.noiseRegister = 0
    self.latchedChannel = 0
    self.latchedVolume = false

    self.toneCounters = { 0, 0, 0 }
    self.toneOutputs = { true, true, true }
    self.noiseCounter = 0x10
    self.noiseDividerOutput = false
    self.noiseLfsr = 0x8000

    self.clockDividerPhase = 0
    self.sampleRate = sampleRate
    self.samplePhase = 0
    self.sampleBufferCapacity = sampleCapacity
    self.sampleBuffer = {}
    self.sampleReadIndex = 1
    self.sampleWriteIndex = 1
    self.sampleCount = 0
    self.sampleOverflowCount = 0
    self.totalTStates = 0
    self.totalPSGClocks = 0
    self.totalNoiseShifts = 0
    return self
end

function PSG:reset()
    self.toneRegisters = { 0, 0, 0 }
    self.volumeRegisters = { 15, 15, 15, 15 }
    self.noiseRegister = 0
    self.latchedChannel = 0
    self.latchedVolume = false
    self.toneCounters = { 0, 0, 0 }
    self.toneOutputs = { true, true, true }
    self.noiseCounter = 0x10
    self.noiseDividerOutput = false
    self.noiseLfsr = 0x8000
    self.clockDividerPhase = 0
    self.samplePhase = 0
    self.sampleBuffer = {}
    self.sampleReadIndex = 1
    self.sampleWriteIndex = 1
    self.sampleCount = 0
    self.sampleOverflowCount = 0
    self.totalTStates = 0
    self.totalPSGClocks = 0
    self.totalNoiseShifts = 0
end

function PSG:_resetNoiseGenerator()
    local rate = bit32.band(self.noiseRegister, 0x03)
    if rate == 3 then
        -- Rate 3 is clocked by tone channel 2, not by this local divider.
        self.noiseCounter = 0
    else
        self.noiseCounter = bit32.lshift(0x10, rate)
    end
    self.noiseDividerOutput = false
    self.noiseLfsr = 0x8000
end

function PSG:_writeNoiseRegister(value)
    self.noiseRegister = bit32.band(value, 0x07)
    self:_resetNoiseGenerator()
end

-- The latch/data protocol retains the selected register after data bytes.
-- Tone registers update immediately, including the temporary low-nibble value.
function PSG:write(value)
    assertInteger(value, 0, 0xFF, "PSG data")

    if bit32.band(value, 0x80) ~= 0 then
        self.latchedChannel = bit32.band(bit32.rshift(value, 5), 0x03)
        self.latchedVolume = bit32.band(value, 0x10) ~= 0
        local data = bit32.band(value, 0x0F)

        if self.latchedVolume then
            self.volumeRegisters[self.latchedChannel + 1] = data
        elseif self.latchedChannel == 3 then
            self:_writeNoiseRegister(data)
        else
            local index = self.latchedChannel + 1
            updateToneRegister(self, index, bit32.bor(
                bit32.band(self.toneRegisters[index], 0x3F0), data
            ))
        end
        return
    end

    local data = bit32.band(value, 0x3F)
    if self.latchedVolume then
        self.volumeRegisters[self.latchedChannel + 1] = bit32.band(data, 0x0F)
    elseif self.latchedChannel == 3 then
        self:_writeNoiseRegister(data)
    else
        local index = self.latchedChannel + 1
        updateToneRegister(self, index, bit32.bor(
            bit32.band(self.toneRegisters[index], 0x00F),
            bit32.lshift(data, 4)
        ))
    end
end

function PSG:mapToIOBus(ioBus)
    assert(type(ioBus) == "table" and type(ioBus.mapPort) == "function",
        "PSG requires an I/O port bus with mapPort(port, handler)")
    local psgWriteHandler = {
        write = function(_, _address, _lowPort, value)
            self:write(value)
        end,
    }
    ioBus:mapPort(0x7E, psgWriteHandler)
    ioBus:mapPort(0x7F, {
        write = psgWriteHandler.write,
    })
    return true
end

function PSG:_shiftNoiseLfsr()
    local lowBit = bit32.band(self.noiseLfsr, 1)
    local feedback
    if bit32.band(self.noiseRegister, 0x04) ~= 0 then
        local bitThree = bit32.band(bit32.rshift(self.noiseLfsr, 3), 1)
        feedback = bit32.bxor(lowBit, bitThree)
    else
        feedback = lowBit
    end

    self.noiseLfsr = bit32.bor(
        bit32.rshift(self.noiseLfsr, 1),
        bit32.lshift(feedback, 15)
    )
    self.totalNoiseShifts = self.totalNoiseShifts + 1
end

function PSG:_clockTone(index)
    local period = self.toneRegisters[index]
    if period <= 1 then
        self.toneOutputs[index] = true
        return false
    end

    local counter = self.toneCounters[index]
    if counter <= 1 then
        self.toneCounters[index] = effectiveTonePeriod(period)
        self.toneOutputs[index] = not self.toneOutputs[index]
        return self.toneOutputs[index]
    end

    self.toneCounters[index] = counter - 1
    return false
end

function PSG:_clockNoise()
    local rate = bit32.band(self.noiseRegister, 0x03)
    if rate == 3 then
        return
    end

    if self.noiseCounter <= 1 then
        self.noiseCounter = bit32.lshift(0x10, rate)
        self.noiseDividerOutput = not self.noiseDividerOutput
        if self.noiseDividerOutput then
            self:_shiftNoiseLfsr()
        end
    else
        self.noiseCounter = self.noiseCounter - 1
    end
end

function PSG:_clock()
    self.totalPSGClocks = self.totalPSGClocks + 1
    self:_clockTone(1)
    self:_clockTone(2)
    local toneThreeRising = self:_clockTone(3)
    if bit32.band(self.noiseRegister, 0x03) == 3 then
        if toneThreeRising then
            self:_shiftNoiseLfsr()
        end
    else
        self:_clockNoise()
    end
end

function PSG:getChannelOutput(channel)
    assertInteger(channel, 0, 3, "PSG channel")
    if channel == 3 then
        return bit32.band(self.noiseLfsr, 1) ~= 0
    end
    return self.toneOutputs[channel + 1]
end

function PSG:getMonoSample()
    local mixed = 0
    for index = 1, 3 do
        local amplitude = ATTENUATION[self.volumeRegisters[index] + 1]
        mixed = mixed + (self.toneOutputs[index] and amplitude or -amplitude)
    end

    local noiseAmplitude = ATTENUATION[self.volumeRegisters[4] + 1]
    mixed = mixed + (self:getChannelOutput(3) and noiseAmplitude or -noiseAmplitude)
    return mixed * 0.25
end

function PSG:setSampleRate(sampleRate)
    assertInteger(sampleRate, 0, MAX_SAMPLE_RATE, "Sample rate")
    self.sampleRate = sampleRate
    self.samplePhase = 0
    self.sampleBuffer = {}
    self.sampleReadIndex = 1
    self.sampleWriteIndex = 1
    self.sampleCount = 0
end

function PSG:_pushSample(sample)
    if self.sampleCount == self.sampleBufferCapacity then
        self.sampleBuffer[self.sampleReadIndex] = nil
        self.sampleReadIndex = (self.sampleReadIndex % self.sampleBufferCapacity) + 1
        self.sampleCount = self.sampleCount - 1
        self.sampleOverflowCount = self.sampleOverflowCount + 1
    end

    self.sampleBuffer[self.sampleWriteIndex] = sample
    self.sampleWriteIndex = (self.sampleWriteIndex % self.sampleBufferCapacity) + 1
    self.sampleCount = self.sampleCount + 1
end

function PSG:drainSamples(maxSamples)
    if maxSamples == nil then
        maxSamples = self.sampleCount
    else
        assertInteger(maxSamples, 0, self.sampleBufferCapacity, "Maximum sample count")
    end

    local count = math.min(maxSamples, self.sampleCount)
    local result = {}
    for index = 1, count do
        result[index] = self.sampleBuffer[self.sampleReadIndex]
        self.sampleBuffer[self.sampleReadIndex] = nil
        self.sampleReadIndex = (self.sampleReadIndex % self.sampleBufferCapacity) + 1
    end
    self.sampleCount = self.sampleCount - count
    return result
end

-- Advance by CPU T-states. Without sample capture this processes only PSG
-- divider events. With capture enabled, sample and divider events are merged
-- chronologically and stored in a bounded ring buffer.
function PSG:advanceTStates(tStateCount)
    assertInteger(tStateCount, 0, 0x7FFFFFFF, "T-state count")
    self.totalTStates = self.totalTStates + tStateCount

    if self.sampleRate == 0 then
        local clocks = self.clockDividerPhase + tStateCount
        local ticks = math.floor(clocks / INPUT_DIVIDER)
        self.clockDividerPhase = clocks % INPUT_DIVIDER
        for _ = 1, ticks do
            self:_clock()
        end
        return ticks
    end

    local clocksBefore = self.totalPSGClocks
    local remaining = tStateCount
    while remaining > 0 do
        local untilPSGClock = INPUT_DIVIDER - self.clockDividerPhase
        local untilSample = math.ceil(
            (self.inputClockHz - self.samplePhase) / self.sampleRate
        )
        local delta = math.min(remaining, untilPSGClock, untilSample)

        self.clockDividerPhase = self.clockDividerPhase + delta
        self.samplePhase = self.samplePhase + self.sampleRate * delta
        remaining = remaining - delta

        if self.clockDividerPhase >= INPUT_DIVIDER then
            self.clockDividerPhase = self.clockDividerPhase - INPUT_DIVIDER
            self:_clock()
        end

        if self.samplePhase >= self.inputClockHz then
            self.samplePhase = self.samplePhase - self.inputClockHz
            self:_pushSample(self:getMonoSample())
        end
    end
    return self.totalPSGClocks - clocksBefore
end

function PSG:getSnapshot()
    return {
        region = self.region,
        inputClockHz = self.inputClockHz,
        toneRegisters = copyArray(self.toneRegisters),
        volumeRegisters = copyArray(self.volumeRegisters),
        noiseRegister = self.noiseRegister,
        latchedChannel = self.latchedChannel,
        latchedVolume = self.latchedVolume,
        toneCounters = copyArray(self.toneCounters),
        toneOutputs = copyArray(self.toneOutputs),
        noiseCounter = self.noiseCounter,
        noiseDividerOutput = self.noiseDividerOutput,
        noiseLfsr = self.noiseLfsr,
        clockDividerPhase = self.clockDividerPhase,
        sampleRate = self.sampleRate,
        bufferedSamples = self.sampleCount,
        sampleOverflowCount = self.sampleOverflowCount,
        totalTStates = self.totalTStates,
        totalPSGClocks = self.totalPSGClocks,
        totalNoiseShifts = self.totalNoiseShifts,
    }
end

return PSG
