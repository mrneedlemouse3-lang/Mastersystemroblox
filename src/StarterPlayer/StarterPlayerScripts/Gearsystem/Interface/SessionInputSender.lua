-- Sends local button transitions using server-issued session/epoch baselines.
-- User identity is injected from LocalPlayer and is never sent to the server;
-- SessionService derives UserId from the RemoteEvent's Player argument.

local SessionInputSender = {}
SessionInputSender.__index = SessionInputSender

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

local MAX_SAFE_INTEGER = 9007199254740991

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

function SessionInputSender.new(options)
    assert(type(options) == "table", "SessionInputSender options are required")
    assert(type(options.houseId) == "string"
        and string.match(options.houseId, "%S") ~= nil,
        "A non-empty houseId is required")
    assert(isPositiveInteger(options.userId),
        "A positive LocalPlayer.UserId is required")

    local remote = options.submitInputRemote
    assert(remote ~= nil and type(remote.FireServer) == "function",
        "SubmitInput RemoteEvent is required")

    local self = setmetatable({}, SessionInputSender)
    self.houseId = options.houseId
    self.userId = options.userId
    self.submitInputRemote = remote
    self.sessionId = nil
    self.lastEndedSessionId = 0
    self.revision = -1
    self.playerSlot = nil
    self.inputEpoch = nil
    self.lastSequence = -1
    self.serverSequence = -1
    self.serverInputStates = newInputState()
    self.pendingInputs = {}
    self.inputStates = newInputState()
    self.active = false
    self.destroyed = false
    self.lastError = nil
    return self
end

function SessionInputSender:_rebuildInputState()
    self.inputStates = copyInputState(self.serverInputStates)
    for _, pending in ipairs(self.pendingInputs) do
        self.inputStates[pending.button] = pending.pressed
    end
end

function SessionInputSender:_reconcileServerState(sequence, state)
    if sequence >= self.serverSequence then
        self.serverSequence = sequence
        self.serverInputStates = copyInputState(state)

        local pending = {}
        for _, item in ipairs(self.pendingInputs) do
            if item.sequence > sequence then
                table.insert(pending, item)
            end
        end
        self.pendingInputs = pending
    end

    self.lastSequence = math.max(self.lastSequence, sequence)
    self:_rebuildInputState()
end

function SessionInputSender:applySnapshot(snapshot)
    if self.destroyed then
        return false, "destroyed"
    end

    local valid, reason = validateSnapshot(snapshot, self.houseId)
    if not valid then
        return false, reason
    end
    if snapshot.sessionId <= self.lastEndedSessionId then
        return false, "stale_session"
    end
    if self.sessionId ~= nil and snapshot.sessionId < self.sessionId then
        return false, "stale_session"
    end
    if self.sessionId == snapshot.sessionId
        and snapshot.revision < self.revision then
        return false, "stale_snapshot"
    end

    local newSession = self.sessionId ~= snapshot.sessionId
    local newSlot
    local newEpoch
    local snapshotSequence
    local snapshotInputState

    if snapshot.p1UserId == self.userId then
        newSlot = 1
        newEpoch = snapshot.p1InputEpoch
        snapshotSequence = snapshot.p1InputSequence
        snapshotInputState = snapshot.p1InputState
    elseif snapshot.p2UserId == self.userId then
        newSlot = 2
        newEpoch = snapshot.p2InputEpoch
        snapshotSequence = snapshot.p2InputSequence
        snapshotInputState = snapshot.p2InputState
    end

    if newSlot == nil then
        self.playerSlot = nil
        self.inputEpoch = nil
        self.lastSequence = -1
        self.serverSequence = -1
        self.serverInputStates = newInputState()
        self.pendingInputs = {}
        self.inputStates = newInputState()
        self.active = false
    else
        local sameInputEpoch = not newSession
            and self.active
            and self.inputEpoch == newEpoch
        if not sameInputEpoch then
            self.lastSequence = snapshotSequence
            self.serverSequence = snapshotSequence
            self.serverInputStates = copyInputState(snapshotInputState)
            self.pendingInputs = {}
            self:_rebuildInputState()
        else
            self:_reconcileServerState(snapshotSequence, snapshotInputState)
        end

        -- A same-epoch P2 -> P1 promotion preserves the running sequence.
        self.playerSlot = newSlot
        self.inputEpoch = newEpoch
        self.active = true
    end

    self.sessionId = snapshot.sessionId
    self.revision = snapshot.revision
    self.lastError = nil
    return true
end

function SessionInputSender:applyServerInput(input)
    if self.destroyed then
        return false, "destroyed"
    end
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

    if input.userId ~= self.userId then
        return true, false
    end
    if not self.active or input.sessionId ~= self.sessionId then
        return false, "stale_session"
    end
    if input.playerSlot ~= self.playerSlot or input.inputEpoch ~= self.inputEpoch then
        return false, "stale_input_epoch"
    end
    if input.revision < self.revision then
        return false, "stale_input_revision"
    end
    if input.revision > self.revision then
        return false, "missing_session_snapshot"
    end
    if input.sequence < self.serverSequence then
        return false, "stale_input_sequence"
    end
    if input.sequence == self.serverSequence then
        if self.serverInputStates[input.button] ~= input.pressed then
            return false, "invalid_input_event"
        end
        -- applySnapshot() already supplied the authoritative state for this
        -- revision. Treat the matching event as an idempotent confirmation.
        return true, false
    end

    -- The event and snapshot must describe the same accepted transition.
    return false, "missing_session_snapshot"
end

function SessionInputSender:applyUpdate(houseId, eventData, snapshot)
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
        if not isPositiveInteger(eventData.sessionId)
            or eventData.sessionId ~= self.sessionId then
            return false, "stale_session_event"
        end
        self.lastEndedSessionId = math.max(
            self.lastEndedSessionId,
            eventData.sessionId
        )
        self.sessionId = nil
        self.revision = -1
        self.playerSlot = nil
        self.inputEpoch = nil
        self.lastSequence = -1
        self.serverSequence = -1
        self.serverInputStates = newInputState()
        self.pendingInputs = {}
        self.inputStates = newInputState()
        self.active = false
        return true
    end

    local currentSnapshot = snapshot or eventData.snapshot
    if currentSnapshot ~= nil then
        local applied, reason = self:applySnapshot(currentSnapshot)
        if not applied and reason ~= "stale_snapshot" then
            return false, reason
        end
    end

    if eventData.eventType == "input" then
        if currentSnapshot == nil then
            return false, "missing_session_snapshot"
        end
        return self:applyServerInput(eventData.input)
    end

    return true
end

function SessionInputSender:setButton(button, pressed)
    if self.destroyed then
        return false, "destroyed"
    end
    if BUTTON_SET[button] ~= true or type(pressed) ~= "boolean" then
        return false, "invalid_button"
    end
    if not self.active or self.sessionId == nil or self.inputEpoch == nil then
        return false, "not_an_active_player"
    end
    if self.inputStates[button] == pressed then
        return true, self.lastSequence
    end
    if self.lastSequence >= MAX_SAFE_INTEGER then
        return false, "input_sequence_exhausted"
    end

    local sequence = self.lastSequence + 1
    local sent = pcall(
        self.submitInputRemote.FireServer,
        self.submitInputRemote,
        self.houseId,
        self.inputEpoch,
        sequence,
        button,
        pressed
    )
    if not sent then
        self.lastError = "input_remote_failed"
        return false, self.lastError
    end

    self.lastSequence = sequence
    table.insert(self.pendingInputs, {
        sequence = sequence,
        button = button,
        pressed = pressed,
    })
    self:_rebuildInputState()
    self.lastError = nil
    return true, sequence
end

function SessionInputSender:handleRequestResult(operation, succeeded, value)
    if self.destroyed then
        return false, "destroyed"
    end
    if operation ~= "input" then
        return false, "not_an_input_result"
    end
    if succeeded == true then
        self.lastError = nil
        return true
    end
    local reason = type(value) == "table" and value.reason or value
    self.lastError = type(reason) == "string" and reason or "input_rejected"

    if type(value) == "table"
        and value.inputEpoch == self.inputEpoch
        and isNonNegativeInteger(value.sequence) then
        local pending = {}
        for _, item in ipairs(self.pendingInputs) do
            if item.sequence ~= value.sequence then
                table.insert(pending, item)
            end
        end
        self.pendingInputs = pending
    else
        -- Compatibility fallback for legacy rejection payloads without an
        -- epoch/sequence identity. New SessionService responses are precise.
        self.pendingInputs = {}
    end

    self:_rebuildInputState()
    return false, self.lastError
end

function SessionInputSender:clear()
    if self.sessionId ~= nil then
        self.lastEndedSessionId = math.max(
            self.lastEndedSessionId,
            self.sessionId
        )
    end
    self.sessionId = nil
    self.revision = -1
    self.playerSlot = nil
    self.inputEpoch = nil
    self.lastSequence = -1
    self.serverSequence = -1
    self.serverInputStates = newInputState()
    self.pendingInputs = {}
    self.inputStates = newInputState()
    self.active = false
    self.lastError = nil
    return true
end

function SessionInputSender:getSnapshot()
    return {
        houseId = self.houseId,
        userId = self.userId,
        sessionId = self.sessionId,
        revision = self.revision,
        playerSlot = self.playerSlot,
        inputEpoch = self.inputEpoch,
        lastSequence = self.lastSequence,
        serverSequence = self.serverSequence,
        pendingInputCount = #self.pendingInputs,
        inputState = copyInputState(self.inputStates),
        active = self.active,
        lastError = self.lastError,
        destroyed = self.destroyed,
    }
end

function SessionInputSender:destroy()
    if self.destroyed then
        return true
    end
    self:clear()
    self.destroyed = true
    return true
end

return SessionInputSender
