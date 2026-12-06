-- Rebuild a fresh local Machine from a complete server-timestamped
-- controller timeline. This replays input checkpoints, not CPU/VDP/PSG savestates.
local SessionInputTimelineReplayer = {}
SessionInputTimelineReplayer.__index = SessionInputTimelineReplayer

local MAX_SAFE_INTEGER = 9007199254740991

local REGION_CLOCKS = {
    ntsc = 3579545,
    pal = 3546893,
}

local BUTTONS = {
    "Up",
    "Down",
    "Left",
    "Right",
    "Button1",
    "Button2",
}

local function isFiniteNonNegative(value)
    return type(value) == "number"
        and value == value
        and value >= 0
        and value < math.huge
end

local function isSafeInteger(value)
    return type(value) == "number"
        and value % 1 == 0
        and math.abs(value) <= MAX_SAFE_INTEGER
end

local function isPositiveSafeInteger(value)
    return isSafeInteger(value) and value > 0
end

local function newInputState()
    return {
        Up = false,
        Down = false,
        Left = false,
        Right = false,
        Button1 = false,
        Button2 = false,
    }
end

local function copyInputState(state)
    local copy = {}
    for _, button in ipairs(BUTTONS) do
        copy[button] = state[button]
    end
    return copy
end

local function validateInputState(state)
    if type(state) ~= "table" then
        return false
    end
    for _, button in ipairs(BUTTONS) do
        if type(state[button]) ~= "boolean" then
            return false
        end
    end
    return true
end

local function statesEqual(left, right)
    for _, button in ipairs(BUTTONS) do
        if left[button] ~= right[button] then
            return false
        end
    end
    return true
end

local function copyCheckpoint(event)
    return {
        sequence = event.sequence,
        serverTime = event.serverTime,
        revision = event.revision,
        p1UserId = event.p1UserId,
        p2UserId = event.p2UserId,
        p1InputState = copyInputState(event.p1InputState),
        p2InputState = copyInputState(event.p2InputState),
    }
end

local function checkpointsEqual(left, right)
    return left.sequence == right.sequence
        and left.serverTime == right.serverTime
        and left.revision == right.revision
        and left.p1UserId == right.p1UserId
        and left.p2UserId == right.p2UserId
        and statesEqual(left.p1InputState, right.p1InputState)
        and statesEqual(left.p2InputState, right.p2InputState)
end

local function copyTimeline(events)
    local copy = {}
    for index, event in ipairs(events) do
        copy[index] = copyCheckpoint(event)
    end
    return copy
end

local function validateCheckpoint(event, expectedSequence, previousTime, previousRevision, startedAt, serverTime)
    if type(event) ~= "table"
        or not isSafeInteger(event.sequence)
        or event.sequence ~= expectedSequence
        or not isFiniteNonNegative(event.serverTime)
        or event.serverTime < previousTime
        or event.serverTime > serverTime
        or not isPositiveSafeInteger(event.revision)
        or event.revision <= previousRevision
        or not isPositiveSafeInteger(event.p1UserId)
        or (event.p2UserId ~= nil
            and (not isPositiveSafeInteger(event.p2UserId)
                or event.p2UserId == event.p1UserId))
        or not validateInputState(event.p1InputState)
        or not validateInputState(event.p2InputState) then
        return false
    end

    if expectedSequence == 0 and event.serverTime ~= startedAt then
        return false
    end
    return true
end

local function validateReplay(replay)
    if type(replay) ~= "table"
        or type(replay.houseId) ~= "string"
        or string.match(replay.houseId, "%S") == nil
        or not isPositiveSafeInteger(replay.sessionId)
        or replay.historyComplete ~= true
        or not isFiniteNonNegative(replay.startedAt)
        or not isFiniteNonNegative(replay.serverTime)
        or replay.serverTime < replay.startedAt
        or not isSafeInteger(replay.firstEventSequence)
        or replay.firstEventSequence ~= 0
        or not isSafeInteger(replay.latestEventSequence)
        or type(replay.events) ~= "table"
        or #replay.events == 0
        or replay.latestEventSequence ~= #replay.events - 1
        or type(replay.snapshot) ~= "table" then
        return false, replay ~= nil and replay.historyComplete == false
            and "history_incomplete" or "invalid_replay_snapshot"
    end

    local snapshot = replay.snapshot
    if snapshot.houseId ~= replay.houseId
        or snapshot.sessionId ~= replay.sessionId
        or not isPositiveSafeInteger(snapshot.p1UserId)
        or (snapshot.p2UserId ~= nil
            and (not isPositiveSafeInteger(snapshot.p2UserId)
                or snapshot.p2UserId == snapshot.p1UserId))
        or not isPositiveSafeInteger(snapshot.revision)
        or not validateInputState(snapshot.p1InputState)
        or not validateInputState(snapshot.p2InputState) then
        return false, "invalid_replay_snapshot"
    end

    local previousTime = replay.startedAt
    local previousRevision = 0
    for index, event in ipairs(replay.events) do
        local expectedSequence = index - 1
        if not validateCheckpoint(
            event,
            expectedSequence,
            previousTime,
            previousRevision,
            replay.startedAt,
            replay.serverTime
        ) then
            return false, "invalid_replay_timeline"
        end
        previousTime = event.serverTime
        previousRevision = event.revision
    end

    local lastEvent = replay.events[#replay.events]
    if snapshot.revision < lastEvent.revision
        or snapshot.p1UserId ~= lastEvent.p1UserId
        or snapshot.p2UserId ~= lastEvent.p2UserId
        or not statesEqual(snapshot.p1InputState, lastEvent.p1InputState)
        or not statesEqual(snapshot.p2InputState, lastEvent.p2InputState) then
        return false, "replay_snapshot_mismatch"
    end

    local elapsed = replay.serverTime - replay.startedAt
    local estimatedTStates = elapsed * REGION_CLOCKS.ntsc
    if not isFiniteNonNegative(estimatedTStates)
        or estimatedTStates > MAX_SAFE_INTEGER then
        return false, "replay_duration_out_of_range"
    end

    return true
end

function SessionInputTimelineReplayer.new(options)
    assert(type(options) == "table",
        "SessionInputTimelineReplayer options are required")

    local machine = options.machine
    assert(type(machine) == "table"
        and type(machine.step) == "function"
        and type(machine.reset) == "function"
        and type(machine.getTotalTStates) == "function"
        and type(machine.setControllerButton) == "function",
        "Machine must implement reset(), step(), getTotalTStates() and setControllerButton()")
    assert(type(machine.vdp) == "table",
        "Machine must expose its VDP region")

    local region = options.region or machine.vdp.region or "ntsc"
    local cpuClockHz = options.cpuClockHz or REGION_CLOCKS[region]
    assert(REGION_CLOCKS[region] ~= nil,
        "Region must be 'ntsc' or 'pal'")
    assert(type(cpuClockHz) == "number"
        and cpuClockHz % 1 == 0
        and cpuClockHz > 0
        and cpuClockHz <= MAX_SAFE_INTEGER,
        "cpuClockHz must be a positive safe integer")
    if machine.vdp.region ~= nil then
        assert(machine.vdp.region == region,
            "Replayer region must match the Machine VDP region")
    end

    local self = setmetatable({}, SessionInputTimelineReplayer)
    self.machine = machine
    self.region = region
    self.cpuClockHz = cpuClockHz
    self.loaded = false
    self.done = false
    self.destroyed = false
    self.failed = false
    self.lastError = nil
    self.houseId = nil
    self.sessionId = nil
    self.startedAt = nil
    self.serverTime = nil
    self.targetTStates = 0
    self.nextEventIndex = 1
    self.events = nil
    self.appliedEvents = 0
    self.executedInstructions = 0
    self.discardedAudioSamples = 0
    self.controllerStates = {
        newInputState(),
        newInputState(),
    }
    return self
end

function SessionInputTimelineReplayer:_fail(reason)
    self.failed = true
    self.done = false
    self.lastError = reason
    return false, reason
end

function SessionInputTimelineReplayer:_targetForTime(serverTime)
    local elapsed = serverTime - self.startedAt
    local target = math.floor(elapsed * self.cpuClockHz)
    if not isSafeInteger(target) or target < 0 then
        return nil
    end
    return target
end

function SessionInputTimelineReplayer:_applyCheckpoint(event)
    local slotData = {
        { event.p1InputState, 1 },
        { event.p2InputState, 2 },
    }

    for _, data in ipairs(slotData) do
        local state = data[1]
        local playerSlot = data[2]
        for _, button in ipairs(BUTTONS) do
            local pressed = state[button]
            if self.controllerStates[playerSlot][button] ~= pressed then
                local ok = pcall(
                    self.machine.setControllerButton,
                    self.machine,
                    playerSlot,
                    button,
                    pressed
                )
                if not ok then
                    return false, "controller_restore_failed"
                end
                self.controllerStates[playerSlot][button] = pressed
            end
        end
    end

    self.appliedEvents = self.appliedEvents + 1
    return true
end

function SessionInputTimelineReplayer:_drainDiscardedAudio()
    if type(self.machine.drainAudioSamples) ~= "function" then
        return true
    end

    local ok, samples = pcall(
        self.machine.drainAudioSamples,
        self.machine
    )
    if not ok then
        return false, "audio_drain_failed"
    end
    if type(samples) == "table" then
        self.discardedAudioSamples = self.discardedAudioSamples + #samples
    end
    return true
end

function SessionInputTimelineReplayer:load(replay)
    if self.destroyed then
        return false, "destroyed"
    end

    local valid, reason = validateReplay(replay)
    if not valid then
        return false, reason
    end
    if self.loaded and not self.done then
        return false, "replay_already_running"
    end

    local resetOK = pcall(self.machine.reset, self.machine)
    if not resetOK then
        return self:_fail("machine_reset_failed")
    end
    local clockOK, totalTStates = pcall(
        self.machine.getTotalTStates,
        self.machine
    )
    if not clockOK or totalTStates ~= 0 then
        return self:_fail("machine_reset_clock_invalid")
    end

    self.loaded = true
    self.done = false
    self.failed = false
    self.lastError = nil
    self.houseId = replay.houseId
    self.sessionId = replay.sessionId
    self.startedAt = replay.startedAt
    self.serverTime = replay.serverTime
    self.targetTStates = self:_targetForTime(replay.serverTime)
    if self.targetTStates == nil then
        return self:_fail("replay_duration_out_of_range")
    end
    self.events = copyTimeline(replay.events)
    self.nextEventIndex = 1
    self.appliedEvents = 0
    self.executedInstructions = 0
    self.discardedAudioSamples = 0
    self.controllerStates = {
        newInputState(),
        newInputState(),
    }
    return true
end

-- Append a newer server snapshot without resetting the already reconstructed
-- Machine. Earlier checkpoints are immutable; a changed or missing prefix
-- would make deterministic continuation unsafe and is rejected.
function SessionInputTimelineReplayer:extend(replay)
    if self.destroyed then
        return false, "destroyed"
    end
    if not self.loaded then
        return false, "not_loaded"
    end
    if self.failed then
        return false, self.lastError or "replay_failed"
    end

    local valid, reason = validateReplay(replay)
    if not valid then
        return false, reason
    end
    if replay.houseId ~= self.houseId
        or replay.sessionId ~= self.sessionId
        or replay.startedAt ~= self.startedAt then
        return false, "replay_identity_mismatch"
    end
    if replay.serverTime < self.serverTime then
        return false, "replay_time_regressed"
    end

    local previousCount = #self.events
    if #replay.events < previousCount then
        return false, "replay_history_rewound"
    end
    for index = 1, previousCount do
        if not checkpointsEqual(self.events[index], replay.events[index]) then
            return false, "replay_history_prefix_mismatch"
        end
    end
    for index = previousCount + 1, #replay.events do
        if replay.events[index].serverTime < self.serverTime then
            return false, "replay_event_before_previous_snapshot"
        end
    end

    local targetTStates = self:_targetForTime(replay.serverTime)
    if targetTStates == nil then
        return false, "replay_duration_out_of_range"
    end
    local clockOK, currentTStates = pcall(
        self.machine.getTotalTStates,
        self.machine
    )
    if not clockOK or not isSafeInteger(currentTStates)
        or currentTStates < 0 then
        return false, "machine_clock_unavailable"
    end

    self.events = copyTimeline(replay.events)
    self.serverTime = replay.serverTime
    self.targetTStates = math.max(
        self.targetTStates,
        targetTStates,
        currentTStates
    )
    self.done = false
    return true, {
        appendedEvents = #self.events - previousCount,
        eventCount = #self.events,
        serverTime = self.serverTime,
        targetTStates = self.targetTStates,
    }
end

function SessionInputTimelineReplayer:advance(maxInstructions)
    if self.destroyed then
        return false, "destroyed"
    end
    if not self.loaded then
        return false, "not_loaded"
    end
    if self.failed then
        return false, self.lastError or "replay_failed"
    end
    if self.done then
        return true, true, self:getSnapshot()
    end

    maxInstructions = maxInstructions or 2000
    if not isPositiveSafeInteger(maxInstructions) then
        return self:_fail("invalid_instruction_budget")
    end

    local executed = 0
    while self.nextEventIndex <= #self.events do
        local event = self.events[self.nextEventIndex]
        local targetTStates = self:_targetForTime(event.serverTime)
        if targetTStates == nil then
            return self:_fail("replay_duration_out_of_range")
        end

        while true do
            local clockOK, currentTStates = pcall(
                self.machine.getTotalTStates,
                self.machine
            )
            if not clockOK or not isSafeInteger(currentTStates)
                or currentTStates < 0 then
                return self:_fail("machine_clock_unavailable")
            end
            if currentTStates >= targetTStates then
                break
            end
            if executed >= maxInstructions then
                break
            end

            local before = currentTStates
            local stepped, consumed = pcall(self.machine.step, self.machine)
            if not stepped or not isPositiveSafeInteger(consumed) then
                return self:_fail("machine_step_failed")
            end
            local afterOK, afterTStates = pcall(
                self.machine.getTotalTStates,
                self.machine
            )
            if not afterOK or afterTStates ~= before + consumed then
                return self:_fail("machine_clock_mismatch")
            end

            executed = executed + 1
            self.executedInstructions = self.executedInstructions + 1
        end

        local clockOK, currentTStates = pcall(
            self.machine.getTotalTStates,
            self.machine
        )
        if not clockOK then
            return self:_fail("machine_clock_unavailable")
        end
        if currentTStates < targetTStates then
            break
        end

        local applied, applyReason = self:_applyCheckpoint(event)
        if not applied then
            return self:_fail(applyReason)
        end
        self.nextEventIndex = self.nextEventIndex + 1
        if executed >= maxInstructions then
            break
        end
    end

    if self.nextEventIndex > #self.events then
        while true do
            local clockOK, currentTStates = pcall(
                self.machine.getTotalTStates,
                self.machine
            )
            if not clockOK or not isSafeInteger(currentTStates) then
                return self:_fail("machine_clock_unavailable")
            end
            if currentTStates >= self.targetTStates then
                self.done = true
                break
            end
            if executed >= maxInstructions then
                break
            end

            local before = currentTStates
            local stepped, consumed = pcall(self.machine.step, self.machine)
            if not stepped or not isPositiveSafeInteger(consumed) then
                return self:_fail("machine_step_failed")
            end
            local afterOK, afterTStates = pcall(
                self.machine.getTotalTStates,
                self.machine
            )
            if not afterOK or afterTStates ~= before + consumed then
                return self:_fail("machine_clock_mismatch")
            end
            executed = executed + 1
            self.executedInstructions = self.executedInstructions + 1
        end
    end

    local audioOK, audioReason = self:_drainDiscardedAudio()
    if not audioOK then
        return self:_fail(audioReason)
    end

    return true, self.done, self:getSnapshot()
end

function SessionInputTimelineReplayer:getSnapshot()
    local totalTStates = nil
    if type(self.machine.getTotalTStates) == "function" then
        local ok, value = pcall(self.machine.getTotalTStates, self.machine)
        if ok then
            totalTStates = value
        end
    end

    return {
        loaded = self.loaded,
        done = self.done,
        destroyed = self.destroyed,
        failed = self.failed,
        houseId = self.houseId,
        sessionId = self.sessionId,
        region = self.region,
        cpuClockHz = self.cpuClockHz,
        serverTime = self.serverTime,
        targetTStates = self.targetTStates,
        totalTStates = totalTStates,
        nextEventIndex = self.nextEventIndex,
        eventCount = self.events ~= nil and #self.events or 0,
        appliedEvents = self.appliedEvents,
        executedInstructions = self.executedInstructions,
        discardedAudioSamples = self.discardedAudioSamples,
        lastError = self.lastError,
    }
end

function SessionInputTimelineReplayer:destroy()
    if self.destroyed then
        return true
    end
    self.events = nil
    self.loaded = false
    self.done = false
    self.destroyed = true
    return true
end

return SessionInputTimelineReplayer
