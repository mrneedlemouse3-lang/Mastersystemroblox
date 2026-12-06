-- Deterministic tests for server-authoritative house session rules.
local SessionManager = require(game:GetService("ServerScriptService")
    :WaitForChild("Gearsystem")
    :WaitForChild("World")
    :WaitForChild("SessionManager"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function run()
    local owners = {
        ["house-one"] = 101,
        ["house-two"] = 111,
        ["house-three"] = 121,
        ["house-four"] = 202,
    }
    local games = {
        duo = {
            gameId = "duo",
            title = "Two Player Test",
            playerCount = 2,
        },
        solo = {
            gameId = "solo",
            title = "Single Player Test",
            playerCount = 1,
        },
    }

    local serverNow = 100
    local manager = SessionManager.new({
        getServerTimeNow = function()
            return serverNow
        end,
        inputHistoryCapacity = 32,
        isHouseOwner = function(houseId, userId)
            return owners[houseId] == userId
        end,
        resolveGame = function(gameId)
            return games[gameId]
        end,
        canJoinPlayer2 = function(houseId, userId)
            return houseId ~= "closed-house" and userId ~= 999
        end,
        canWatchHouse = function(houseId, userId)
            return houseId ~= "closed-house" and userId ~= 999
        end,
    })

    local allowed, reason = manager:startSession("house-one", 202, "duo")
    expectEqual(allowed, false, "non-owner cannot start a house session")
    expectEqual(reason, "not_house_owner", "non-owner rejection reason")
    expectEqual(manager:getSnapshot("house-one"), nil,
        "unauthorized start does not create a session")

    allowed, reason = manager:startSession("house-one", 101, "missing-game")
    expectEqual(allowed, false, "unknown game cannot start")
    expectEqual(reason, "game_unavailable", "unknown game rejection reason")

    local started, snapshot = manager:startSession("house-one", 101, "duo")
    expectEqual(started, true, "house owner starts a catalogued game")
    expectEqual(snapshot.gameId, "duo", "snapshot game id")
    expectEqual(snapshot.p1UserId, 101, "session owner occupies P1")
    expectEqual(snapshot.p2UserId, nil, "P2 starts empty")
    expectEqual(snapshot.playerCount, 2, "trusted catalog supplies player count")
    expectEqual(snapshot.spectatorCount, 0, "new session has no spectators")
    expectEqual(snapshot.startedAt, serverNow, "session start uses server time")
    expectEqual(snapshot.timelineEventCount, 1,
        "session starts with an initial input-state checkpoint")
    expectEqual(snapshot.timelineTruncated, false,
        "new session history is complete")

    local originalSessionId = snapshot.sessionId
    local p1InputEpoch = snapshot.p1InputEpoch
    expectEqual(type(p1InputEpoch), "number", "P1 receives an input epoch")
    expectEqual(snapshot.p1InputSequence, -1,
        "P1 starts with an empty input sequence baseline")
    expectEqual(snapshot.p2InputSequence, nil,
        "an empty P2 slot has no input sequence baseline")
    allowed, reason = manager:startSession("house-one", 101, "solo")
    expectEqual(allowed, false, "house cannot create a second concurrent session")
    expectEqual(reason, "session_exists", "duplicate session rejection reason")

    allowed, reason = manager:joinPlayer2("house-one", 999)
    expectEqual(allowed, false, "unauthorized user cannot claim P2")
    expectEqual(reason, "not_allowed_to_join", "P2 authorization rejection")

    local watched
    watched, snapshot = manager:addSpectator("house-one", 303)
    expectEqual(watched, true, "visitor joins as a spectator")
    expectEqual(manager:getRole("house-one", 303), "spectator",
        "spectator role is recorded")
    watched, reason = manager:addSpectator("house-one", 999)
    expectEqual(watched, false, "unauthorized user cannot watch the house")
    expectEqual(reason, "not_allowed_to_watch", "spectator authorization rejection")

    watched = manager:addSpectator("house-one", 202)
    expectEqual(watched, true, "future P2 can initially be a spectator")
    local joined
    joined, snapshot = manager:joinPlayer2("house-one", 202)
    expectEqual(joined, true, "visitor claims the free P2 slot")
    expectEqual(manager:getRole("house-one", 202), "P2",
        "player role replaces spectator role")
    expectEqual(snapshot.spectatorCount, 1,
        "claiming P2 removes only that user's spectator role")
    expectEqual(snapshot.p2UserId, 202, "P2 slot records the new player")
    local firstP2InputEpoch = snapshot.p2InputEpoch
    expectEqual(type(firstP2InputEpoch), "number", "P2 receives an input epoch")

    serverNow = 101
    local beforeP1InputRevision = manager:getSnapshot("house-one").revision
    local inputAccepted, inputEvent = manager:submitInput(
        "house-one", 101, p1InputEpoch, 0, "Up", true
    )
    expectEqual(inputAccepted, true, "P1 input is accepted")
    expectEqual(inputEvent.revision, beforeP1InputRevision + 1,
        "accepted P1 input advances the session revision")
    expectEqual(manager:getSnapshot("house-one").revision, inputEvent.revision,
        "P1 input event revision matches the canonical snapshot")
    expectEqual(inputEvent.playerSlot, 1, "P1 input is routed to controller one")
    expectEqual(inputEvent.sessionId, originalSessionId,
        "input event is bound to the active session")
    expectEqual(inputEvent.serverTime, serverNow,
        "accepted controller event carries server time")
    expectEqual(manager:getSnapshot("house-one").p1InputSequence, 0,
        "P1 snapshot exposes its last accepted sequence")

    serverNow = 102
    local beforeP2InputRevision = manager:getSnapshot("house-one").revision
    inputAccepted, inputEvent = manager:submitInput(
        "house-one", 202, firstP2InputEpoch, 0, "Button1", true
    )
    expectEqual(inputAccepted, true, "P2 input is accepted")
    expectEqual(inputEvent.revision, beforeP2InputRevision + 1,
        "accepted P2 input advances the session revision")
    expectEqual(inputEvent.playerSlot, 2, "P2 input is routed to controller two")
    expectEqual(manager:getSnapshot("house-one").p2InputSequence, 0,
        "P2 snapshot exposes its last accepted sequence")

    local replay, replayReason = manager:getReplaySnapshot("house-one")
    expectEqual(replay ~= nil, true, "active session exposes a replay history")
    expectEqual(replayReason, nil, "replay lookup succeeds")
    expectEqual(replay.historyComplete, true,
        "history is complete before its capacity is exceeded")
    expectEqual(replay.startedAt, 100, "history retains the session start time")
    expectEqual(#replay.events, 4,
        "history records start, P2 join and both controller changes")
    expectEqual(replay.events[1].serverTime, 100,
        "first checkpoint is anchored at session start")
    expectEqual(replay.events[3].p1InputState.Up, true,
        "history captures accepted P1 input state")
    expectEqual(replay.events[4].p2InputState.Button1, true,
        "history captures accepted P2 input state")
    expectEqual(replay.snapshot.revision, manager:getSnapshot("house-one").revision,
        "history includes the canonical current snapshot")

    inputAccepted, reason = manager:submitInput(
        "house-one", 202, firstP2InputEpoch, 9007199254740992, "Right", true
    )
    expectEqual(inputAccepted, false,
        "sequence values beyond the exact integer range are rejected")
    expectEqual(reason, "invalid_sequence",
        "unsafe sequence rejection reason")
    inputAccepted, reason = manager:submitInput(
        "house-one", 202, 9007199254740992, 1, "Right", true
    )
    expectEqual(inputAccepted, false,
        "input epochs beyond the exact integer range are rejected")
    expectEqual(reason, "invalid_input_epoch",
        "unsafe input epoch rejection reason")
    expectEqual(manager:getSnapshot("house-one").p2InputSequence, 0,
        "invalid large values do not advance the server baseline")

    inputAccepted, reason = manager:submitInput(
        "house-one", 202, firstP2InputEpoch, 0, "Button1", false
    )
    expectEqual(inputAccepted, false, "duplicate input sequence is rejected")
    expectEqual(reason, "stale_input_sequence", "sequence rejection reason")

    inputAccepted, reason = manager:submitInput(
        "house-one", 202, firstP2InputEpoch, 1, "Fire", true
    )
    expectEqual(inputAccepted, false, "unknown button is rejected")
    expectEqual(reason, "invalid_button", "button rejection reason")
    inputAccepted, reason = manager:submitInput(
        "house-one", 303, 1, 1, "Up", true
    )
    expectEqual(inputAccepted, false, "spectator cannot submit controller input")
    expectEqual(reason, "not_an_active_player", "spectator input rejection")

    local left, leaveEvent = manager:leave("house-one", 202)
    expectEqual(left, true, "P2 can leave the session")
    expectEqual(leaveEvent.releasedPlayerSlot, 2, "P2 leave releases controller two")
    expectEqual(leaveEvent.snapshot.p2UserId, nil, "P2 slot is free after leaving")
    expectEqual(leaveEvent.snapshot.p2InputState.Button1, false,
        "leaving P2 clears its held buttons")
    expectEqual(leaveEvent.snapshot.p2InputSequence, nil,
        "leaving P2 removes its sequence baseline")
    expectEqual(manager:getRole("house-one", 101), "P1",
        "P1 remains in control when P2 leaves")

    joined, snapshot = manager:joinPlayer2("house-one", 202)
    expectEqual(joined, true, "vacated P2 slot can be claimed again")
    local rejoinedP2InputEpoch = snapshot.p2InputEpoch
    expectEqual(rejoinedP2InputEpoch ~= firstP2InputEpoch, true,
        "a new P2 membership receives a different input epoch")
    expectEqual(snapshot.p2InputSequence, -1,
        "rejoined P2 receives a fresh sequence baseline")
    inputAccepted, reason = manager:submitInput(
        "house-one", 202, firstP2InputEpoch, 5, "Right", true
    )
    expectEqual(inputAccepted, false,
        "delayed input from an earlier P2 membership is rejected")
    expectEqual(reason, "stale_input_epoch", "old membership epoch rejection")
    inputAccepted = manager:submitInput(
        "house-one", 202, rejoinedP2InputEpoch, 0, "Right", true
    )
    expectEqual(inputAccepted, true, "rejoined P2 starts a new input sequence")
    inputAccepted = manager:submitInput(
        "house-one", 101, p1InputEpoch, 1, "Up", true
    )
    expectEqual(inputAccepted, true, "P1 updates a held direction")

    local beforePromotion = manager:getSnapshot("house-one")
    expectEqual(beforePromotion.p1InputSequence, 1,
        "P1 snapshot exposes the latest sequence before promotion")
    expectEqual(beforePromotion.p2InputSequence, 0,
        "P2 snapshot exposes the latest sequence before promotion")
    left, leaveEvent = manager:leave("house-one", 101)
    expectEqual(left, true, "P1 can leave while P2 is present")
    expectEqual(leaveEvent.eventType, "player_promoted",
        "P1 departure promotes P2")
    expectEqual(leaveEvent.promotedUserId, 202, "P2 is promoted")
    expectEqual(leaveEvent.sessionId, originalSessionId,
        "promotion preserves the active session identity")
    expectEqual(leaveEvent.snapshot.sessionId, beforePromotion.sessionId,
        "promotion does not create a replacement session")
    expectEqual(leaveEvent.snapshot.p1UserId, 202,
        "former P2 now owns controller one")
    expectEqual(leaveEvent.snapshot.p1InputEpoch, rejoinedP2InputEpoch,
        "promotion preserves the P2 input epoch")
    expectEqual(leaveEvent.snapshot.p1InputSequence, 0,
        "promotion transfers P2's input sequence baseline to P1")
    expectEqual(leaveEvent.snapshot.p2UserId, nil,
        "promotion frees controller two")
    expectEqual(leaveEvent.snapshot.p1InputState.Right, true,
        "held P2 input is transferred to P1")
    expectEqual(leaveEvent.snapshot.p1InputState.Up, false,
        "departing P1 held inputs are not inherited")
    expectEqual(leaveEvent.snapshot.p2InputState.Right, false,
        "vacated P2 controller state is cleared")
    expectEqual(manager:getRole("house-one", 202), "P1",
        "promoted player role is updated")
    expectEqual(manager:getRole("house-one", 101), nil,
        "departed P1 no longer has a role")
    expectEqual(manager:getRole("house-one", 303), "spectator",
        "spectators remain attached to the same session")

    inputAccepted, inputEvent = manager:submitInput(
        "house-one", 202, rejoinedP2InputEpoch, 1, "Right", false
    )
    expectEqual(inputAccepted, true, "promoted P1 continues its input sequence")
    expectEqual(inputEvent.playerSlot, 1, "promoted player's input targets P1")
    expectEqual(manager:getSnapshot("house-one").p1InputSequence, 1,
        "promoted P1 advances the retained sequence baseline")
    inputAccepted, reason = manager:submitInput(
        "house-one", 101, p1InputEpoch, 2, "Up", true
    )
    expectEqual(inputAccepted, false, "departed P1 cannot submit more input")
    expectEqual(reason, "not_an_active_player", "departed player input rejection")

    local soloStarted, soloSnapshot = manager:startSession(
        "house-two", 111, "solo"
    )
    expectEqual(soloStarted, true, "another house starts an independent session")
    expectEqual(soloSnapshot.sessionId, originalSessionId + 1,
        "sessions receive distinct identities")
    local soloJoin
    soloJoin, reason = manager:joinPlayer2("house-two", 112)
    expectEqual(soloJoin, false, "single-player title rejects P2")
    expectEqual(reason, "single_player_game", "single-player rejection reason")
    expectEqual(manager:getSnapshot("house-one").p1UserId, 202,
        "a second house does not alter the first session")

    left, leaveEvent = manager:leave("house-two", 111)
    expectEqual(left, true, "P1 can end a session without P2")
    expectEqual(leaveEvent.eventType, "session_ended",
        "last active player departure ends the session")
    expectEqual(manager:getSnapshot("house-two"), nil,
        "ended session is removed from the registry")
    expectEqual(manager:getSnapshot("house-one").sessionId, originalSessionId,
        "ending another house does not affect the first session")

    -- One player cannot control two houses at once, but spectators may watch
    -- more than one session and are removed from every session on disconnect.
    local thirdStarted, thirdSnapshot = manager:startSession(
        "house-three", 121, "duo"
    )
    expectEqual(thirdStarted, true, "third house starts an independent duo session")
    expectEqual(manager:getActivePlayerHouseId(202), "house-one",
        "promoted player remains assigned to the first house")
    local crossHouseJoin, crossHouseReason = manager:joinPlayer2(
        "house-three", 202
    )
    expectEqual(crossHouseJoin, false,
        "active P1 cannot join another house as P2")
    expectEqual(crossHouseReason, "player_already_in_session",
        "cross-house player role rejection")
    local crossHouseStart
    crossHouseStart, crossHouseReason = manager:startSession(
        "house-four", 202, "duo"
    )
    expectEqual(crossHouseStart, false,
        "active P1 cannot start another house session")
    expectEqual(crossHouseReason, "player_already_in_session",
        "cross-house session start rejection")

    local secondWatch
    secondWatch, snapshot = manager:addSpectator("house-three", 303)
    expectEqual(secondWatch, true, "spectator can watch a second house")
    expectEqual(snapshot.spectatorCount, 1, "second house spectator registered")
    local cleaned, disconnectEvents = manager:removeUserFromAllSessions(303)
    expectEqual(cleaned, true, "disconnect cleanup accepts a valid user")
    expectEqual(#disconnectEvents, 2,
        "disconnect cleanup removes spectator from both houses")
    expectEqual(manager:getRole("house-one", 303), nil,
        "disconnected spectator is removed from the first house")
    expectEqual(manager:getRole("house-three", 303), nil,
        "disconnected spectator is removed from the third house")
    expectEqual(manager:getSnapshot("house-one").spectatorCount, 0,
        "first house spectator count is updated")
    expectEqual(manager:getSnapshot("house-three").spectatorCount, 0,
        "third house spectator count is updated")

    -- Once the active player leaves, the P2 slot in another house can be used.
    left, leaveEvent = manager:leave("house-one", 202)
    expectEqual(left, true, "final active player can leave first house")
    expectEqual(leaveEvent.eventType, "session_ended",
        "first house session ends after its last player leaves")
    expectEqual(manager:getActivePlayerHouseId(202), nil,
        "ending a session releases the player's active-house lock")
    joined, snapshot = manager:joinPlayer2("house-three", 202)
    expectEqual(joined, true, "released player can join another house")
    expectEqual(manager:getActivePlayerHouseId(202), "house-three",
        "new P2 membership is tracked globally")

    cleaned, disconnectEvents = manager:removeUserFromAllSessions(121)
    expectEqual(cleaned, true, "P1 disconnect cleanup succeeds")
    expectEqual(#disconnectEvents, 1, "P1 disconnect reports its house event")
    expectEqual(disconnectEvents[1].event.eventType, "player_promoted",
        "disconnect promotes P2 instead of ending the game")
    expectEqual(manager:getActivePlayerHouseId(121), nil,
        "departing P1 active-house lock is released")
    expectEqual(manager:getActivePlayerHouseId(202), "house-three",
        "promoted P2 retains the active-house lock")

    cleaned, disconnectEvents = manager:removeUserFromAllSessions(202)
    expectEqual(cleaned, true, "promoted player's disconnect cleanup succeeds")
    expectEqual(disconnectEvents[1].event.eventType, "session_ended",
        "last player's disconnect ends the remaining session")
    expectEqual(manager:getActivePlayerHouseId(202), nil,
        "last player disconnect releases the active-house lock")

    local boundedNow = 10
    local boundedManager = SessionManager.new({
        getServerTimeNow = function()
            return boundedNow
        end,
        inputHistoryCapacity = 2,
        isHouseOwner = function(houseId, userId)
            return owners[houseId] == userId
        end,
        resolveGame = function(gameId)
            return games[gameId]
        end,
        canJoinPlayer2 = function()
            return true
        end,
        canWatchHouse = function()
            return true
        end,
    })
    local boundedStarted, boundedStart = boundedManager:startSession(
        "house-one", 101, "duo"
    )
    expectEqual(boundedStarted, true, "bounded history test session starts")
    boundedNow = 11
    expectEqual(boundedManager:submitInput(
        "house-one", 101, boundedStart.p1InputEpoch, 0, "Up", true
    ), true, "bounded history accepts first controller change")
    boundedNow = 12
    expectEqual(boundedManager:submitInput(
        "house-one", 101, boundedStart.p1InputEpoch, 1, "Up", false
    ), true, "bounded history accepts second controller change")
    local boundedReplay = boundedManager:getReplaySnapshot("house-one")
    expectEqual(boundedReplay.historyComplete, false,
        "ring buffer marks evicted start history incomplete")
    expectEqual(#boundedReplay.events, 2,
        "ring buffer retains only configured capacity")
    expectEqual(boundedReplay.events[1].serverTime, 11,
        "ring buffer remains chronological after wraparound")

    return true
end

return { run = run }
