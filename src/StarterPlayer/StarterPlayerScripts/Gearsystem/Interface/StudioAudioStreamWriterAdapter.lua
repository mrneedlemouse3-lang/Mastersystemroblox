-- Studio-only PCM sink for the Roblox AudioStreamWriter API.
-- AudioStreamWriter is not supported in published experiences or Team Create.
-- This adapter accepts an already-created, mono, 48 kHz writer and does not
-- create audio objects or wires. The caller owns the output graph.

local StudioAudioStreamWriterAdapter = {}
StudioAudioStreamWriterAdapter.__index = StudioAudioStreamWriterAdapter

local DEFAULT_MAX_QUEUE_SAMPLES = 12000
local MAX_QUEUE_CAPACITY = 1048576

local function isFinite(value)
    return type(value) == "number"
        and value == value
        and value > -math.huge
        and value < math.huge
end

local function isPositiveInteger(value)
    return isFinite(value) and value % 1 == 0 and value > 0
end

local function isNonNegativeInteger(value)
    return isFinite(value) and value % 1 == 0 and value >= 0
end

function StudioAudioStreamWriterAdapter.new(options)
    assert(type(options) == "table",
        "StudioAudioStreamWriterAdapter options are required")

    local writer = options.writer
    assert(type(writer) == "table" or typeof(writer) == "Instance",
        "An AudioStreamWriter instance is required")
    assert(type(writer.Space) == "function"
        and type(writer.Write) == "function",
        "Writer must implement Space() and Write()")

    local bufferApi = options.buffer
    assert(type(bufferApi) == "table"
        and type(bufferApi.create) == "function"
        and type(bufferApi.writef32) == "function",
        "The Roblox buffer library (create/writef32) is required")

    assert(options.monoLayout ~= nil,
        "Enum.AudioChannelLayout.Mono must be supplied")
    assert(writer.Layout == options.monoLayout,
        "AudioStreamWriter must use the Mono channel layout")
    assert(isPositiveInteger(writer.SampleRate),
        "AudioStreamWriter must expose a positive sample rate")
    if options.sampleRate ~= nil then
        assert(isPositiveInteger(options.sampleRate),
            "PSG sample rate must be a positive integer")
        assert(options.sampleRate == writer.SampleRate,
            "PSG and AudioStreamWriter sample rates must match")
    end

    local maxQueueSamples = options.maxQueueSamples
        or DEFAULT_MAX_QUEUE_SAMPLES
    assert(isPositiveInteger(maxQueueSamples)
        and maxQueueSamples <= MAX_QUEUE_CAPACITY,
        "maxQueueSamples must be a positive bounded integer")

    local self = setmetatable({}, StudioAudioStreamWriterAdapter)
    self.writer = writer
    self.bufferApi = bufferApi
    self.sampleRate = writer.SampleRate
    self.maxQueueSamples = maxQueueSamples
    self.ownsWriter = options.ownsWriter == true
    self.pending = {}
    self.head = 1
    self.count = 0
    self.samplesAccepted = 0
    self.samplesWritten = 0
    self.samplesDropped = 0
    self.samplesClipped = 0
    self.lastError = nil
    self.destroyed = false
    return self
end

function StudioAudioStreamWriterAdapter:_compact()
    if self.head <= self.maxQueueSamples * 2 then
        return
    end

    local compacted = {}
    for index = 1, self.count do
        compacted[index] = self.pending[self.head + index - 1]
    end
    self.pending = compacted
    self.head = 1
end

function StudioAudioStreamWriterAdapter:_enqueue(sample)
    if self.count == self.maxQueueSamples then
        self.pending[self.head] = nil
        self.head = self.head + 1
        self.count = self.count - 1
        self.samplesDropped = self.samplesDropped + 1
        self:_compact()
    end

    self.pending[self.head + self.count] = sample
    self.count = self.count + 1
end

function StudioAudioStreamWriterAdapter:_consume(count)
    for index = 0, count - 1 do
        self.pending[self.head + index] = nil
    end
    self.head = self.head + count
    self.count = self.count - count

    if self.count == 0 then
        self.pending = {}
        self.head = 1
    else
        self:_compact()
    end
end

-- Flush queued samples to AudioStreamWriter. Returns (success, framesWritten).
function StudioAudioStreamWriterAdapter:flush()
    if self.destroyed then
        return false, "destroyed"
    end

    local spaceOK, available = pcall(self.writer.Space, self.writer)
    if not spaceOK then
        self.lastError = "audio_space_failed"
        return false, self.lastError
    end
    if not isNonNegativeInteger(available) then
        self.lastError = "invalid_audio_space"
        return false, self.lastError
    end

    local frames = math.min(self.count, available)
    if frames == 0 then
        return true, 0
    end

    local bufferOK, sampleBuffer = pcall(
        self.bufferApi.create,
        frames * 4
    )
    if not bufferOK or sampleBuffer == nil then
        self.lastError = "audio_buffer_create_failed"
        return false, self.lastError
    end

    for index = 0, frames - 1 do
        local sample = self.pending[self.head + index]
        local writeBufferOK = pcall(
            self.bufferApi.writef32,
            sampleBuffer,
            index * 4,
            sample
        )
        if not writeBufferOK then
            self.lastError = "audio_buffer_write_failed"
            return false, self.lastError
        end
    end

    local writeOK, written = pcall(
        self.writer.Write,
        self.writer,
        { sampleBuffer }
    )
    if not writeOK then
        self.lastError = "audio_stream_write_failed"
        return false, self.lastError
    end
    if not isNonNegativeInteger(written) or written > frames then
        self.lastError = "invalid_audio_write_result"
        return false, self.lastError
    end

    self:_consume(written)
    self.samplesWritten = self.samplesWritten + written
    self.lastError = nil
    return true, written
end

-- Entry point expected by EmulationRunner.onAudioSamples.
-- If the engine buffer is full, a bounded queue retains the newest audio and
-- drops the oldest samples rather than growing latency without limit.
function StudioAudioStreamWriterAdapter:writeMonoSamples(samples)
    if self.destroyed then
        return false, "destroyed"
    end
    if type(samples) ~= "table" then
        return false, "invalid_audio_samples"
    end

    local sampleCount = #samples
    for index = 1, sampleCount do
        if not isFinite(samples[index]) then
            return false, "invalid_audio_sample"
        end
    end

    for index = 1, sampleCount do
        local sample = samples[index]
        if sample < -1 then
            sample = -1
            self.samplesClipped = self.samplesClipped + 1
        elseif sample > 1 then
            sample = 1
            self.samplesClipped = self.samplesClipped + 1
        end
        self:_enqueue(sample)
        self.samplesAccepted = self.samplesAccepted + 1
    end

    local flushed, writtenOrReason = self:flush()
    if not flushed then
        return false, writtenOrReason
    end

    return true, {
        accepted = sampleCount,
        written = writtenOrReason,
        pending = self.count,
        dropped = self.samplesDropped,
    }
end

function StudioAudioStreamWriterAdapter:getSnapshot()
    return {
        sampleRate = self.sampleRate,
        maxQueueSamples = self.maxQueueSamples,
        pendingSamples = self.count,
        samplesAccepted = self.samplesAccepted,
        samplesWritten = self.samplesWritten,
        samplesDropped = self.samplesDropped,
        samplesClipped = self.samplesClipped,
        lastError = self.lastError,
        destroyed = self.destroyed,
    }
end

function StudioAudioStreamWriterAdapter:destroy()
    if self.destroyed then
        return true
    end

    self.pending = {}
    self.head = 1
    self.count = 0

    if self.ownsWriter and type(self.writer.Destroy) == "function" then
        local destroyed = pcall(self.writer.Destroy, self.writer)
        if not destroyed then
            self.lastError = "audio_writer_destroy_failed"
            return false, self.lastError
        end
    end

    self.destroyed = true
    return true
end

return StudioAudioStreamWriterAdapter
