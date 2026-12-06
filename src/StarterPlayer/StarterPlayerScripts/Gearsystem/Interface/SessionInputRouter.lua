-- Applies server-validated house-session inputs to one local Machine.
-- This module consumes SessionService.SessionUpdate messages. It does not send
-- input requests, load ROMs, create sessions or synchronize emulation clocks.

local SessionInputRouter = {}
SessionInputRouter.__index = SessionInputRouter

local MAX_SAFE_INTEGER = 9007199254740991

local BUTTONS = {
    "Up",
    "Down",
    "Left",
    "Right",
    "Button1",
    "Button2",
}

local BUTTON_SET = {
    Up = true,
    Down = true,
    Left = true,
    Right = true,
    Button1 = true,
    Button2 = true,
}

local function isPositiveInteger(value)
    return type(value) == "number"
        and value % 1 == 0
        and value > 0
        and value <= MAX_SAFE_INTEGER
end

local function isNonNegativeInteger(value)
    return type(value) == "number"
        and value % 1 == 0
        and value >= 0
        and value <= MAX_SAFE_INTEGER
end

local function isInputSequence(value)
    return type(value) == "number"
        and value % 1 == 0
        and value >= -1
        and value <= MAX_SAFE_INTEGER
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

local function validateSnapshot(snapshot, houseId)
    if type(snapshot) ~= "table" or snapshot.houseId ~= houseId
        or not isPositiveInteger(snapshot.sessionId)
        or not isNonNegativeInteger(snapshot.revision)
        or not isPositiveInteger(snapshot.p1UserId)
        or (snapshot.playerCount ~= 1 and snapshot.playerCount ~= 2)
        or not isPositiveInteger(snapshot.p1InputEpoch)
        or not isInputSequence(snapshot.p1InputSequence)
        or not validateInputState(snapshot.p1InputState)
        or not validateInputState(snapshot.p2InputState) then
        return false, "invalid_session_snapshot"
    end

    if snapshot.p2UserId ~= nil then
        if snapshot.playerCount ~= 2
            or not isPositiveInteger(snapshot.p2UserId)
            or snapshot.p2UserId == snapshot.p1UserId
            or not isPositiveInteger(snapshot.p2InputEpoch)
            or not isInputSequence(snapshot.p2InputSequence) then
            return false, "invalid_session_snapshot"
        end
    elseif snapshot.p2InputEpoch ~= nil or snapshot.p2InputSequence ~= nil then
        return false, "invalid_session_snapshot"
    end

    return true
end

function SessionInputRouter.new(options)
    assert(type(options) == "table", "SessionInputRouter options are required")
    assert(type(options.houseId) == "string"
        and string.match(options.houseId, "%S") ~= nil,
        "A non-empty houseId is required")

    local machine = options.machine
    assert(type(machine) == "table"
        and type(machine.setControllerButton) == "function",
        "Machine must implement setControllerButton()")

    local self = setmetatable({}, SessionInputRouter)
    self.machine = machine
    self.houseId = options.houseId
    self.sessionId = nil
    self.lastEndedSessionId = 0
    self.revision = -1
    self.slotUsers = {}
    self.slotEpochs = {}
    self.inputStates = {
        newInputState(),
        newInputState(),
    }
    self.lastInputSequences = {}
    self.active = false
    self.destroyed = false
    return self
end

function SessionInputRouter:_setButton(playerSlot, button, pressed, force)
    if not force and self.inputStates[playerSlot][button] == pressed then
        return true
    end

    local applied = pcall(
        self.machine.setControllerButton,
        self.machine,
        playerSlot,
        button,
        pressed
    )
    if not applied then
        return false, "controller_update_failed"
    end

    self.inputStates[playerSlot][button] = pressed
    return true
end

function SessionInputRouter:_clearSlot(playerSlot, force)
    local succeeded = true
    for _, button in ipairs(BUTTONS) do
        local applied = self:_setButton(playerSlot, button, false, force)
        if not applied then
            succeeded = false
        end
    end
    if not succeeded then
        return false, "controller_update_failed"
    end
    return true
end

function SessionInputRouter:_clearAll(force)
    local firstError
    for playerSlot = 1, 2 do
        local cleared, reason = self:_clearSlot(playerSlot, force)
        if not cleared and firstError == nil then
            firstError = reason
        end
    end
    return firstError == nil, firstError
end

function SessionInputRouter:applySnapshot(snapshot)
    if self.destroyed then
        return false, "destroyed"
    end

    local valid, validationReason = validateSnapshot(snapshot, self.houseId)
    if not valid then
        return false, validationReason
    end

    if snapshot.sessionId <= self.lastEndedSessionId then
        return false, "stale_session"
    end
    if self.sessionId ~= nil and snapshot.sessionId < self.sessionId then
        return false, "stale_session"
    end

    local newSession = self.sessionId ~= snapshot.sessionId
    if not newSession and snapshot.revision < self.revision then
        return false, "stale_snapshot"
    end

    if newSession then
        local cleared, reason = self:_clearAll(true)
        if not cleared then
            return false, reason
        end
        self.slotUsers = {}
        self.slotEpochs = {}
        self.lastInputSequences = {}
        self.revision = -1
    end

    local users = {
        [snapshot.p1UserId] = snapshot.p1InputEpoch,
    }
    if snapshot.p2UserId ~= nil then
        users[snapshot.p2UserId] = snapshot.p2InputEpoch
    end

    local slotData = {
        {
            userId = snapshot.p1UserId,
            inputEpoch = snapshot.p1InputEpoch,
            inputSequence = snapshot.p1InputSequence,
            inputState = snapshot.p1InputState,
        },
        {
            userId = snapshot.p2UserId,
            inputEpoch = snapshot.p2InputEpoch,
            inputSequence = snapshot.p2InputSequence,
            inputState = snapshot.p2InputState,
        },
    }

    for playerSlot = 1, 2 do
        local data = slotData[playerSlot]
        local previousUserId = self.slotUsers[playerSlot]
        local previousEpoch = self.slotEpochs[playerSlot]
        local identityChanged = previousUserId ~= data.userId
            or previousEpoch ~= data.inputEpoch

        if identityChanged then
            local cleared, reason = self:_clearSlot(playerSlot, false)
            if not cleared then
                return false, reason
            end
        end

        self.slotUsers[playerSlot] = data.userId
        self.slotEpochs[playerSlot] = data.inputEpoch

        if data.userId ~= nil then
            local sequenceRecord = self.lastInputSequences[data.userId]
            local canApplySnapshotState = sequenceRecord == nil
                or sequenceRecord.epoch ~= data.inputEpoch
                or data.inputSequence >= sequenceRecord.sequence

            if canApplySnapshotState then
                for _, button in ipairs(BUTTONS) do
                    local applied, reason = self:_setButton(
                        playerSlot,
                        button,
                        data.inputState[button],
                        false
                    )
                    if not applied then
                        return false, reason
                    end
                end
            end

            if sequenceRecord == nil or sequenceRecord.epoch ~= data.inputEpoch then
                self.lastInputSequences[data.userId] = {
                    epoch = data.inputEpoch,
                    sequence = data.inputSequence,
                }
            else
                sequenceRecord.sequence = math.max(
                    sequenceRecord.sequence,
                    data.inputSequence
                )
            end
        end
    end

    -- A promoted P2 retains its input epoch and sequence even though its
    -- physical controller slot changes from 2 to 1.
    for userId, sequenceRecord in pairs(self.lastInputSequences) do
        if users[userId] ~= sequenceRecord.epoch then
            self.lastInputSequences[userId] = nil
        end
    end

    self.sessionId = snapshot.sessionId
    self.revision = snapshot.revision
    self.active = true
    return true
end

function SessionInputRouter:_applyInput(input, snapshot)
    if type(input) ~= "table"
        or input.houseId ~= self.houseId
        or not isPositiveInteger(input.sessionId)
        or not isPositiveInteger(input.revision)
        or not isPositiveInteger(input.userId)
        or (input.playerSlot ~= 1 and input.playerSlot ~= 2)
        or not isPositiveInteger(input.inputEpoch)
        or not isNonNegativeInteger(input.sequence)
        or BUTTON_SET[input.button] ~= true
        or type(input.pressed) ~= "boolean" then
        return false, "invalid_input_event"
    end

    local valid, reason = validateSnapshot(snapshot, self.houseId)
    if not valid then
        return false, reason
    end
    if snapshot.sessionId ~= input.sessionId then
        return false, "stale_session"
    end
    if input.sessionId <= self.lastEndedSessionId
        or (self.sessionId ~= nil and input.sessionId < self.sessionId) then
        return false, "stale_session"
    end
    if snapshot.revision < input.revision then
        return false, "invalid_input_event"
    end

    local previousRevision = -1
    if self.sessionId == input.sessionId then
        previousRevision = self.revision
    end

    local previous = self.lastInputSequences[input.userId]
    if previous ~= nil and previous.epoch == input.inputEpoch
        and input.sequence <= previous.sequence then
        return false, "stale_input_sequence"
    end
    if input.revision <= previousRevision then
        return false, "stale_input_revision"
    end

    -- A full snapshot carries the input event's resulting button state. Apply
    -- it before accepting the event; never replay an event over a newer snapshot.
    if self.sessionId == nil or input.sessionId > self.sessionId
        or snapshot.revision > self.revision then
        local applied, snapshotReason = self:applySnapshot(snapshot)
        if not applied then
            return false, snapshotReason
        end
    end

    if self.sessionId ~= input.sessionId then
        return false, "stale_session"
    end
    if self.slotUsers[input.playerSlot] ~= input.userId
        or self.slotEpochs[input.playerSlot] ~= input.inputEpoch then
        return false, "stale_input_epoch"
    end
    if self.revision ~= input.revision then
        -- The supplied snapshot is newer than this input. Its state wins.
        return false, "stale_input_revision"
    end

    local snapshotState = input.playerSlot == 1
        and snapshot.p1InputState or snapshot.p2InputState
    if snapshotState[input.button] ~= input.pressed then
        return false, "invalid_input_event"
    end

    self.lastInputSequences[input.userId] = {
        epoch = input.inputEpoch,
        sequence = input.sequence,
    }
    return true
end

function SessionInputRouter:_endSession(sessionId)
    if not isPositiveInteger(sessionId) or self.sessionId ~= sessionId then
        return false, "stale_session_event"
    end

    local cleared, reason = self:_clearAll(true)
    if not cleared then
        return false, reason
    end

    self.lastEndedSessionId = math.max(self.lastEndedSessionId, sessionId)
    self.sessionId = nil
    self.revision = -1
    self.slotUsers = {}
    self.slotEpochs = {}
    self.lastInputSequences = {}
    self.active = false
    return true
end

-- Signature mirrors SessionUpdate.OnClientEvent(houseId, eventData, snapshot).
function SessionInputRouter:applyUpdate(houseId, eventData, snapshot)
    if self.destroyed then
        return false, "destroyed"
    end
    if houseId ~= self.houseId then
        return false, "house_mismatch"
    end
    if type(eventData) ~= "table" or type(eventData.eventType) ~= "string" then
        return false, "invalid_session_event"
    end

    if eventData.eventType == "session_ended" then
        return self:_endSession(eventData.sessionId)
    end

    local currentSnapshot = snapshot or eventData.snapshot
    if eventData.eventType == "input" then
        return self:_applyInput(eventData.input, currentSnapshot)
    end

    return self:applySnapshot(currentSnapshot)
end

function SessionInputRouter:clear()
    local cleared, reason = self:_clearAll(true)
    if not cleared then
        return false, reason
    end
    -- A caller-initiated clear ends this local attachment too. Remember the
    -- session id so a delayed snapshot cannot resurrect stale controller state.
    if self.sessionId ~= nil then
        self.lastEndedSessionId = math.max(
            self.lastEndedSessionId,
            self.sessionId
        )
    end
    self.sessionId = nil
    self.revision = -1
    self.slotUsers = {}
    self.slotEpochs = {}
    self.lastInputSequences = {}
    self.active = false
    return true
end

function SessionInputRouter:getSnapshot()
    return {
        houseId = self.houseId,
        sessionId = self.sessionId,
        revision = self.revision,
        p1UserId = self.slotUsers[1],
        p2UserId = self.slotUsers[2],
        p1InputEpoch = self.slotEpochs[1],
        p2InputEpoch = self.slotEpochs[2],
        p1InputState = copyInputState(self.inputStates[1]),
        p2InputState = copyInputState(self.inputStates[2]),
        active = self.active,
        destroyed = self.destroyed,
    }
end

function SessionInputRouter:destroy()
    if self.destroyed then
        return true
    end
    local cleared, reason = self:clear()
    if not cleared then
        return false, reason
    end
    self.destroyed = true
    return true
end

return SessionInputRouter
