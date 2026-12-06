-- Server-authoritative house session registry.
-- This module owns roles and input ordering only. Each client owns its local
-- deterministic Machine; the server relays accepted input/session events and
-- never streams rendered frames or PCM audio.

local SessionManager = {}
SessionManager.__index = SessionManager

-- Luau numbers are IEEE-754 doubles; integer sequence values must stay exact.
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

local function isValidHouseId(houseId)
    return type(houseId) == "string" and string.match(houseId, "%S") ~= nil
end

local function isValidUserId(userId)
    return type(userId) == "number"
        and userId >= 1
        and userId % 1 == 0
        and userId < math.huge
end

local function isValidGameId(gameId)
    return type(gameId) == "string" and string.match(gameId, "%S") ~= nil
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

local function copyInputState(inputState)
    local copy = {}
    for _, button in ipairs(BUTTONS) do
        copy[button] = inputState ~= nil and inputState[button] == true
    end
    return copy
end

local function countSpectators(spectators)
    local count = 0
    for _ in pairs(spectators) do
        count = count + 1
    end
    return count
end

local function authorized(callback, ...)
    local ok, allowed = pcall(callback, ...)
    if not ok then
        return false, "authorization_check_failed"
    end
    if allowed ~= true then
        return false, "not_authorized"
    end
    return true
end

function SessionManager.new(options)
    assert(type(options) == "table", "Session manager options are required")
    assert(type(options.isHouseOwner) == "function",
        "isHouseOwner callback is required")
    assert(type(options.resolveGame) == "function",
        "resolveGame callback is required")
    assert(type(options.canJoinPlayer2) == "function",
        "canJoinPlayer2 callback is required")
    assert(type(options.canWatchHouse) == "function",
        "canWatchHouse callback is required")

    local self = setmetatable({}, SessionManager)
    self.isHouseOwner = options.isHouseOwner
    self.resolveGame = options.resolveGame
    self.canJoinPlayer2 = options.canJoinPlayer2
    self.canWatchHouse = options.canWatchHouse
    self.sessions = {}
    self.activePlayerHouseByUserId = {}
    self.nextSessionId = 0
    self.nextInputEpoch = 0
    return self
end

function SessionManager:_allocateInputEpoch()
    self.nextInputEpoch = self.nextInputEpoch + 1
    return self.nextInputEpoch
end

function SessionManager:startSession(houseId, ownerUserId, gameId)
    if not isValidHouseId(houseId) then
        return false, "invalid_house_id"
    end
    if not isValidUserId(ownerUserId) then
        return false, "invalid_user_id"
    end
    if not isValidGameId(gameId) then
        return false, "invalid_game_id"
    end
    if self.sessions[houseId] ~= nil then
        return false, "session_exists"
    end
    if self.activePlayerHouseByUserId[ownerUserId] ~= nil then
        return false, "player_already_in_session"
    end

    local ownerAuthorized, ownerReason = authorized(
        self.isHouseOwner, houseId, ownerUserId
    )
    if not ownerAuthorized then
        if ownerReason == "not_authorized" then
            return false, "not_house_owner"
        end
        return false, ownerReason
    end

    local lookupOK, gameMetadata = pcall(self.resolveGame, gameId)
    if not lookupOK then
        return false, "game_lookup_failed"
    end
    if type(gameMetadata) ~= "table"
        or gameMetadata.gameId ~= gameId
        or (gameMetadata.playerCount ~= 1 and gameMetadata.playerCount ~= 2) then
        return false, "game_unavailable"
    end

    self.nextSessionId = self.nextSessionId + 1
    local ownerInputEpoch = self:_allocateInputEpoch()
    local session = {
        houseId = houseId,
        sessionId = self.nextSessionId,
        gameId = gameId,
        gameTitle = type(gameMetadata.title) == "string"
            and gameMetadata.title or gameId,
        playerCount = gameMetadata.playerCount,
        p1UserId = ownerUserId,
        p2UserId = nil,
        spectators = {},
        inputStates = {
            [ownerUserId] = newInputState(),
        },
        lastInputSequences = {
            [ownerUserId] = -1,
        },
        inputEpochs = {
            [ownerUserId] = ownerInputEpoch,
        },
        revision = 1,
    }

    self.sessions[houseId] = session
    self.activePlayerHouseByUserId[ownerUserId] = houseId
    return true, self:getSnapshot(houseId)
end

function SessionManager:joinPlayer2(houseId, userId)
    if not isValidHouseId(houseId) or not isValidUserId(userId) then
        return false, "invalid_identity"
    end

    local session = self.sessions[houseId]
    if session == nil then
        return false, "session_not_found"
    end
    if session.p1UserId == userId or session.p2UserId == userId then
        return false, "already_a_player"
    end
    if session.playerCount < 2 then
        return false, "single_player_game"
    end
    if session.p2UserId ~= nil then
        return false, "player2_occupied"
    end
    if self.activePlayerHouseByUserId[userId] ~= nil then
        return false, "player_already_in_session"
    end

    local joinAuthorized, joinReason = authorized(
        self.canJoinPlayer2, houseId, userId
    )
    if not joinAuthorized then
        if joinReason == "not_authorized" then
            return false, "not_allowed_to_join"
        end
        return false, joinReason
    end

    session.spectators[userId] = nil
    session.p2UserId = userId
    session.inputStates[userId] = newInputState()
    session.lastInputSequences[userId] = -1
    session.inputEpochs[userId] = self:_allocateInputEpoch()
    self.activePlayerHouseByUserId[userId] = houseId
    session.revision = session.revision + 1
    return true, self:getSnapshot(houseId)
end

function SessionManager:addSpectator(houseId, userId)
    if not isValidHouseId(houseId) or not isValidUserId(userId) then
        return false, "invalid_identity"
    end

    local session = self.sessions[houseId]
    if session == nil then
        return false, "session_not_found"
    end
    if session.p1UserId == userId or session.p2UserId == userId then
        return false, "already_a_player"
    end

    local watchAuthorized, watchReason = authorized(
        self.canWatchHouse, houseId, userId
    )
    if not watchAuthorized then
        if watchReason == "not_authorized" then
            return false, "not_allowed_to_watch"
        end
        return false, watchReason
    end

    if session.spectators[userId] ~= true then
        session.spectators[userId] = true
        session.revision = session.revision + 1
    end
    return true, self:getSnapshot(houseId)
end

function SessionManager:submitInput(houseId, userId, inputEpoch, sequence, button, pressed)
    if not isValidHouseId(houseId) or not isValidUserId(userId) then
        return false, "invalid_identity"
    end
    if type(button) ~= "string" or BUTTON_SET[button] ~= true then
        return false, "invalid_button"
    end
    if type(pressed) ~= "boolean" then
        return false, "invalid_button_state"
    end

    local session = self.sessions[houseId]
    if session == nil then
        return false, "session_not_found"
    end

    local playerSlot
    if session.p1UserId == userId then
        playerSlot = 1
    elseif session.p2UserId == userId then
        playerSlot = 2
    else
        return false, "not_an_active_player"
    end

    if type(inputEpoch) ~= "number" or inputEpoch < 1
        or inputEpoch % 1 ~= 0 or inputEpoch > MAX_SAFE_INTEGER then
        return false, "invalid_input_epoch"
    end
    if inputEpoch ~= session.inputEpochs[userId] then
        return false, "stale_input_epoch"
    end
    if type(sequence) ~= "number" or sequence < 0
        or sequence % 1 ~= 0 or sequence > MAX_SAFE_INTEGER then
        return false, "invalid_sequence"
    end

    local lastSequence = session.lastInputSequences[userId] or -1
    if sequence <= lastSequence then
        return false, "stale_input_sequence"
    end

    session.inputStates[userId][button] = pressed
    session.lastInputSequences[userId] = sequence
    -- Revision versions the complete controller snapshot, so a delayed
    -- input event cannot overwrite a newer state already received by a client.
    session.revision = session.revision + 1

    -- The server caller broadcasts this validated event to every client
    -- running the house session. No video or audio payload is generated here.
    return true, {
        eventType = "input",
        houseId = houseId,
        sessionId = session.sessionId,
        revision = session.revision,
        userId = userId,
        playerSlot = playerSlot,
        inputEpoch = inputEpoch,
        sequence = sequence,
        button = button,
        pressed = pressed,
    }
end

-- Clear held controls when an active player loses permission to control
-- from their current location. This is a snapshot update, not a client input,
-- so it does not consume or desynchronize the player's input sequence.
function SessionManager:releaseUserInputs(houseId, userId)
    if not isValidHouseId(houseId) or not isValidUserId(userId) then
        return false, "invalid_identity"
    end

    local session = self.sessions[houseId]
    if session == nil then
        return false, "session_not_found"
    end
    if session.p1UserId ~= userId and session.p2UserId ~= userId then
        return false, "not_an_active_player"
    end

    local inputState = session.inputStates[userId]
    local changed = false
    for _, button in ipairs(BUTTONS) do
        if inputState[button] then
            inputState[button] = false
            changed = true
        end
    end

    if not changed then
        return true, false
    end

    session.revision = session.revision + 1
    return true, true, self:getSnapshot(houseId)
end

function SessionManager:leave(houseId, userId)
    if not isValidHouseId(houseId) or not isValidUserId(userId) then
        return false, "invalid_identity"
    end

    local session = self.sessions[houseId]
    if session == nil then
        return false, "session_not_found"
    end

    if session.spectators[userId] == true then
        session.spectators[userId] = nil
        session.revision = session.revision + 1
        return true, {
            eventType = "spectator_left",
            snapshot = self:getSnapshot(houseId),
        }
    end

    if session.p2UserId == userId then
        session.p2UserId = nil
        session.inputStates[userId] = nil
        session.lastInputSequences[userId] = nil
        session.inputEpochs[userId] = nil
        self.activePlayerHouseByUserId[userId] = nil
        session.revision = session.revision + 1
        return true, {
            eventType = "player2_left",
            releasedPlayerSlot = 2,
            snapshot = self:getSnapshot(houseId),
        }
    end

    if session.p1UserId ~= userId then
        return false, "not_a_session_member"
    end

    local promotedUserId = session.p2UserId
    if promotedUserId ~= nil then
        local promotedState = copyInputState(session.inputStates[promotedUserId])
        session.p1UserId = promotedUserId
        session.p2UserId = nil
        session.inputStates[userId] = nil
        session.lastInputSequences[userId] = nil
        session.inputEpochs[userId] = nil
        self.activePlayerHouseByUserId[userId] = nil
        session.inputStates[promotedUserId] = promotedState
        session.revision = session.revision + 1

        return true, {
            eventType = "player_promoted",
            previousP1UserId = userId,
            promotedUserId = promotedUserId,
            sessionId = session.sessionId,
            snapshot = self:getSnapshot(houseId),
        }
    end

    self.activePlayerHouseByUserId[userId] = nil
    self.sessions[houseId] = nil
    return true, {
        eventType = "session_ended",
        houseId = houseId,
        sessionId = session.sessionId,
    }
end

function SessionManager:removeUserFromAllSessions(userId)
    if not isValidUserId(userId) then
        return false, "invalid_user_id"
    end

    -- Collect first so leave() can safely remove sessions while processing.
    local houseIds = {}
    for houseId, session in pairs(self.sessions) do
        if session.p1UserId == userId or session.p2UserId == userId
            or session.spectators[userId] == true then
            table.insert(houseIds, houseId)
        end
    end

    local changes = {}
    for _, houseId in ipairs(houseIds) do
        local removed, event = self:leave(houseId, userId)
        if removed then
            table.insert(changes, {
                houseId = houseId,
                event = event,
            })
        end
    end

    return true, changes
end

function SessionManager:getActivePlayerHouseId(userId)
    if not isValidUserId(userId) then
        return nil
    end
    return self.activePlayerHouseByUserId[userId]
end

function SessionManager:getRole(houseId, userId)
    if not isValidHouseId(houseId) or not isValidUserId(userId) then
        return nil
    end

    local session = self.sessions[houseId]
    if session == nil then
        return nil
    end
    if session.p1UserId == userId then
        return "P1"
    end
    if session.p2UserId == userId then
        return "P2"
    end
    if session.spectators[userId] == true then
        return "spectator"
    end
    return nil
end

function SessionManager:getSnapshot(houseId)
    if not isValidHouseId(houseId) then
        return nil
    end

    local session = self.sessions[houseId]
    if session == nil then
        return nil
    end

    return {
        houseId = session.houseId,
        sessionId = session.sessionId,
        gameId = session.gameId,
        gameTitle = session.gameTitle,
        playerCount = session.playerCount,
        p1UserId = session.p1UserId,
        p2UserId = session.p2UserId,
        p1InputEpoch = session.inputEpochs[session.p1UserId],
        p2InputEpoch = session.p2UserId ~= nil
            and session.inputEpochs[session.p2UserId] or nil,
        p1InputSequence = session.lastInputSequences[session.p1UserId] or -1,
        p2InputSequence = session.p2UserId ~= nil
            and (session.lastInputSequences[session.p2UserId] or -1) or nil,
        spectatorCount = countSpectators(session.spectators),
        p1InputState = copyInputState(session.inputStates[session.p1UserId]),
        p2InputState = copyInputState(
            session.p2UserId ~= nil and session.inputStates[session.p2UserId] or nil
        ),
        revision = session.revision,
    }
end

return SessionManager
