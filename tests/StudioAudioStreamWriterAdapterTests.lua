-- Test PCM buffering and backpressure with a mock AudioStreamWriter.
local Adapter = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("StudioAudioStreamWriterAdapter"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function expectNear(actual, expected, epsilon, label)
    assert(type(actual) == "number" and math.abs(actual - expected) <= epsilon,
        string.format("%s: expected %.8f, got %s",
            label, expected, tostring(actual)))
end

local function newBufferApi()
    local api = {}
    function api.create(size)
        return { size = size, samples = {} }
    end
    function api.writef32(target, offset, value)
        assert(offset % 4 == 0, "Float32 byte offset must be aligned")
        assert(offset >= 0 and offset + 4 <= target.size,
            "Float32 write outside allocated buffer")
        target.samples[offset / 4 + 1] = value
    end
    return api
end

local function newWriter(capacity)
    local writer = {
        Layout = "Mono",
        SampleRate = 48000,
        capacity = capacity,
        buffered = 0,
        played = {},
        destroyed = false,
    }
    function writer:Space()
        return self.capacity - self.buffered
    end
    function writer:Write(channels)
        assert(#channels == 1, "Mono writer needs one channel buffer")
        local samples = channels[1].samples
        local frames = math.min(self:Space(), #samples)
        for index = 1, frames do
            table.insert(self.played, samples[index])
        end
        self.buffered = self.buffered + frames
        return frames
    end
    function writer:consume(frames)
        self.buffered = math.max(0, self.buffered - frames)
    end
    function writer:Destroy()
        self.destroyed = true
    end
    return writer
end

local function run()
    local writer = newWriter(3)
    local adapter = Adapter.new({
        writer = writer,
        buffer = newBufferApi(),
        monoLayout = "Mono",
        sampleRate = 48000,
        maxQueueSamples = 4,
    })

    local accepted, stats = adapter:writeMonoSamples({ 0.25, -0.5 })
    expectEqual(accepted, true, "PCM batch is accepted")
    expectEqual(stats.accepted, 2, "accepted sample count")
    expectEqual(stats.written, 2, "written sample count")
    expectEqual(stats.pending, 0, "no samples remain pending")
    expectNear(writer.played[1], 0.25, 0.000001, "first Float32 sample")
    expectNear(writer.played[2], -0.5, 0.000001, "second Float32 sample")

    -- A full engine ring buffer causes the adapter to queue without blocking.
    accepted, stats = adapter:writeMonoSamples({ 0.1, 0.2, 0.3 })
    expectEqual(accepted, true, "backpressured PCM batch is accepted")
    expectEqual(stats.written, 1, "only available frame is written")
    expectEqual(stats.pending, 2, "remaining samples are queued")
    writer:consume(2)
    local flushed, written = adapter:flush()
    expectEqual(flushed, true, "queued samples flush after consumption")
    expectEqual(written, 2, "both queued samples are written")
    expectNear(writer.played[4], 0.2, 0.000001, "first deferred sample")
    expectNear(writer.played[5], 0.3, 0.000001, "second deferred sample")

    -- Bounded queue drops the oldest sample so it does not add unbounded latency.
    writer.capacity = 4
    writer.buffered = 4
    accepted, stats = adapter:writeMonoSamples({ 0.4, 0.5, 0.6, 0.7, 0.8 })
    expectEqual(accepted, true, "overflowing batch is accepted")
    expectEqual(stats.pending, 4, "queue remains bounded")
    expectEqual(stats.dropped, 1, "oldest sample is dropped on overflow")
    writer:consume(4)
    flushed, written = adapter:flush()
    expectEqual(flushed, true, "bounded queue flushes")
    expectEqual(written, 4, "retained samples are written")
    expectNear(writer.played[6], 0.5, 0.000001, "oldest retained sample")
    expectNear(writer.played[9], 0.8, 0.000001, "newest retained sample")

    local beforeInvalid = adapter:getSnapshot().samplesAccepted
    local invalid, invalidReason = adapter:writeMonoSamples({ 0.2, 0 / 0 })
    expectEqual(invalid, false, "NaN sample is rejected")
    expectEqual(invalidReason, "invalid_audio_sample", "invalid sample reason")
    expectEqual(adapter:getSnapshot().samplesAccepted, beforeInvalid,
        "invalid batch does not partially enter the queue")

    writer:consume(4)
    local clipped, clipStats = adapter:writeMonoSamples({ -2, 2 })
    expectEqual(clipped, true, "out-of-range samples are clipped")
    expectEqual(adapter:getSnapshot().samplesClipped, 2,
        "clipped sample count is exposed")
    expectEqual(clipStats.pending, 0, "clipped samples are written")

    expectEqual(adapter:getSnapshot().sampleRate, 48000,
        "writer rate is exposed")
    expectEqual(adapter:getSnapshot().samplesWritten, 11,
        "written sample total is exposed")

    local mismatchOK = pcall(function()
        Adapter.new({
            writer = writer,
            buffer = newBufferApi(),
            monoLayout = "Mono",
            sampleRate = 44100,
        })
    end)
    expectEqual(mismatchOK, false,
        "adapter rejects PSG/writer sample-rate mismatch")

    local writerNotOwned = writer
    expectEqual(adapter:destroy(), true, "adapter destroys")
    expectEqual(writerNotOwned.destroyed, false,
        "adapter does not destroy an unowned writer")
    local afterDestroy, destroyReason = adapter:writeMonoSamples({ 0.1 })
    expectEqual(afterDestroy, false, "destroyed adapter rejects writes")
    expectEqual(destroyReason, "destroyed", "destroyed adapter reason")

    local ownedWriter = newWriter(2)
    local ownedAdapter = Adapter.new({
        writer = ownedWriter,
        buffer = newBufferApi(),
        monoLayout = "Mono",
        ownsWriter = true,
    })
    expectEqual(ownedAdapter:destroy(), true,
        "owned adapter destroys cleanly")
    expectEqual(ownedWriter.destroyed, true,
        "owned writer is destroyed")

    return true
end

return { run = run }
