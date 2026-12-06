-- Deterministic tests for the Master System SN76489 PSG model.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Core = ReplicatedStorage:WaitForChild("Gearsystem"):WaitForChild("Core")
local PSG = require(Core:WaitForChild("PSG"))
local IOPortBus = require(Core:WaitForChild("IOPortBus"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function expectNear(actual, expected, tolerance, label)
    assert(math.abs(actual - expected) <= tolerance, string.format(
        "%s: expected %.8f ± %.8f, got %.8f",
        label, expected, tolerance, actual
    ))
end

local function run()
    -- SMS latch/data protocol: channel 0 receives a 10-bit divider of $0FE.
    do
        local psg = PSG.new()
        psg:write(0x8E)
        expectEqual(psg:getSnapshot().toneRegisters[1], 0x00E,
            "tone low nibble is applied immediately")
        psg:write(0x0F)
        expectEqual(psg:getSnapshot().toneRegisters[1], 0x0FE,
            "tone high six bits complete frequency")
        expectEqual(psg:getSnapshot().toneCounters[1], 0,
            "frequency writes preserve the live countdown")
        expectEqual(psg:getSnapshot().latchedChannel, 0,
            "data byte retains the selected channel")
        expectEqual(psg:getSnapshot().latchedVolume, false,
            "tone register remains latched")

        psg:write(0x84)
        expectEqual(psg:getSnapshot().toneRegisters[1], 0x0F4,
            "new tone latch immediately replaces low nibble")
    end

    -- Volume latches are four bits wide and value 15 is silence.
    do
        local psg = PSG.new()
        psg:write(0x90)
        expectEqual(psg:getSnapshot().volumeRegisters[1], 0,
            "volume zero is maximum amplitude")
        psg:write(0x9F)
        expectEqual(psg:getSnapshot().volumeRegisters[1], 15,
            "volume fifteen mutes channel")
        psg:write(0xB3)
        expectEqual(psg:getSnapshot().volumeRegisters[2], 3,
            "channel 1 volume latch")
        psg:write(0x05)
        expectEqual(psg:getSnapshot().volumeRegisters[2], 5,
            "volume data byte updates low four bits")
    end

    -- Noise register writes expose white/periodic mode and reset its LFSR.
    do
        local psg = PSG.new()
        psg:write(0xE5) -- white noise, rate 1
        local state = psg:getSnapshot()
        expectEqual(state.noiseRegister, 5, "noise register latch")
        expectEqual(state.noiseLfsr, 0x8000, "noise write resets SMS LFSR")
        psg:write(0x02) -- periodic, rate 2
        state = psg:getSnapshot()
        expectEqual(state.noiseRegister, 2, "noise data continuation")
        expectEqual(state.noiseCounter, 0x40, "noise rate 2 divider reload")
        expectEqual(state.noiseLfsr, 0x8000, "noise data write resets LFSR")
    end

    -- The noise counter uses the SMS divider values /16, /32, /64,
    -- or tone channel 2 as its source; every noise write restarts the LFSR.
    do
        local psg = PSG.new()
        local cases = {
            { 0xE0, 0x10, "noise rate zero" },
            { 0xE1, 0x20, "noise rate one" },
            { 0xE2, 0x40, "noise rate two" },
            { 0xE3, 0x00, "noise rate uses tone channel two" },
        }
        for _, item in ipairs(cases) do
            psg:write(item[1])
            expectEqual(psg:getSnapshot().noiseCounter, item[2], item[3])
        end
    end

    -- One PSG internal clock occurs per 16 CPU T-states. SMS dividers 0/1
    -- hold a positive output; divider writes do not restart the live counter.
    do
        local psg = PSG.new()
        psg:write(0x90) -- channel 0 maximum volume
        psg:write(0x81) -- channel 0 tone divider = 1 (constant high)
        psg:advanceTStates(512)
        expectEqual(psg:getChannelOutput(0), true,
            "tone divider one holds the SMS output high")
        expectNear(psg:getMonoSample(), 0.25, 0.000001,
            "mono mix includes constant positive channel output")

        psg:write(0x82) -- channel 0 tone divider = 2
        psg:advanceTStates(15)
        expectEqual(psg:getChannelOutput(0), true,
            "tone does not clock before divide-by-16 boundary")
        psg:advanceTStates(1)
        expectEqual(psg:getChannelOutput(0), false,
            "zero live counter expires on first PSG clock")
        psg:advanceTStates(32)
        expectEqual(psg:getChannelOutput(0), true,
            "reloaded divider two expires after two further PSG clocks")
        expectNear(psg:getMonoSample(), 0.25, 0.000001,
            "mono mix includes positive channel output after reload")
    end

    -- NTSC and PAL use distinct master clocks for sample-rate conversion.
    do
        local ntsc = PSG.new()
        local pal = PSG.new({ region = "pal" })
        expectEqual(ntsc:getSnapshot().inputClockHz, 3579545,
            "NTSC PSG input clock")
        expectEqual(pal:getSnapshot().inputClockHz, 3546893,
            "PAL PSG input clock")
    end

    -- SMS white-noise feedback taps are bits 0 and 3 of a 16-bit LFSR.
    do
        local psg = PSG.new()
        psg:write(0xE4) -- white noise, fastest fixed rate
        psg:advanceTStates(256)
        local state = psg:getSnapshot()
        expectEqual(state.totalNoiseShifts, 1,
            "noise LFSR clocks on first divider rising edge")
        expectEqual(state.noiseLfsr, 0x4000,
            "SMS LFSR shifts right with 16-bit seed")
        psg:advanceTStates(256)
        expectEqual(psg:getSnapshot().totalNoiseShifts, 1,
            "LFSR does not shift on divider falling edge")
        psg:advanceTStates(256)
        expectEqual(psg:getSnapshot().totalNoiseShifts, 2,
            "next divider rising edge advances LFSR")
    end

    -- The PSG can be mapped to the ordinary Z80 I/O bus at port $7F.
    do
        local psg = PSG.new()
        local ioBus = IOPortBus.new()
        psg:mapToIOBus(ioBus)
        expectEqual(ioBus:write(0xAB7F, 0x92), true,
            "PSG handles high-byte aliases of port $7F")
        expectEqual(psg:getSnapshot().volumeRegisters[1], 2,
            "I/O bus forwards PSG data")
    end

    -- Optional PCM capture uses CPU-clock-derived sample timing and a bounded
    -- ring buffer. Overflow drops the oldest samples instead of growing memory.
    do
        local psg = PSG.new({
            sampleRate = 44100,
            sampleBufferCapacity = 2,
        })
        psg:advanceTStates(1000)
        local snapshot = psg:getSnapshot()
        expectEqual(snapshot.bufferedSamples, 2,
            "sample ring never exceeds configured capacity")
        expectEqual(snapshot.sampleOverflowCount, 10,
            "sample ring records dropped oldest samples")
        local samples = psg:drainSamples()
        expectEqual(#samples, 2, "sample drain returns queued data")
        expectEqual(psg:getSnapshot().bufferedSamples, 0,
            "sample drain empties ring")
        psg:setSampleRate(0)
        expectEqual(psg:getSnapshot().sampleRate, 0,
            "sample capture can be disabled")
    end

    -- Reset restores deterministic PSG state and clears captured audio.
    do
        local psg = PSG.new({ sampleRate = 44100 })
        psg:write(0x90)
        psg:write(0x81)
        psg:advanceTStates(100)
        psg:reset()
        local state = psg:getSnapshot()
        expectEqual(state.toneRegisters[1], 0, "PSG reset tone")
        expectEqual(state.volumeRegisters[1], 15, "PSG reset attenuation")
        expectEqual(state.noiseLfsr, 0x8000, "PSG reset noise LFSR")
        expectEqual(state.totalTStates, 0, "PSG reset T-state counter")
        expectEqual(state.bufferedSamples, 0, "PSG reset sample queue")
        expectEqual(state.sampleRate, 44100, "PSG reset preserves sample configuration")
    end

    return true
end

return { run = run }
