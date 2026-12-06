-- Tests client input sequencing without a live RemoteEvent.
local SessionInputSender = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("SessionInputSender"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newState(overrides)
    local state = {
        Up = false,
        Down = false,
        Left = false,
        Right = false,
        Button1 = false,
        Button2 = false,
    }
    for button, pressed in pairs(overrides or {}) do
        state[button] = pressed
    end
    return state
end

local function newSnapshot(sessionId, revision, p1UserId, p1Epoch,
    p1Sequence, p1State, p2UserId, p2Epoch, p2Sequence, p2State)
    return {
        houseId = "house-a",
        sessionId = sessionId,
        revision = revision,
        playerCount = 2,
        p1UserId = p1UserId,
        p2UserId = p2UserId,
        p1InputEpoch = p1Epoch,
        p2InputEpoch = p2Epoch,
        p1InputSequence = p1Sequence,
        p2InputSequence = p2Sequence,
        p1InputState = p1State or newState(),
        p2InputState = p2State or newState(),
    }
end

local function newRemote()
    local remote = { calls = {}, shouldFail = false }
    function remote:FireServer(...)
        if self.shouldFail then
            error("synthetic remote failure")
        end
        table.insert(self.calls, { ... })
    end
    return remote
end

local function run()
    local remote = newRemote()
    local sender = SessionInputSender.new({
        houseId = "house-a",
        userId = 101,
        submitInputRemote = remote,
    })

    local p1 = newSnapshot(12, 1, 101, 50, -1, newState())
    expectEqual(sender:applySnapshot(p1), true, "P1 snapshot is applied")
    expectEqual(sender:getSnapshot().active, true, "P1 becomes active")
    local sent, sequence = sender:setButton("Up", true)
    expectEqual(sent, true, "P1 sends a press")
    expectEqual(sequence, 0, "P1 starts at sequence zero")
    expectEqual(#remote.calls, 1, "one RemoteEvent call is issued")
    expectEqual(remote.calls[1][1], "house-a", "house id is first argument")
    expectEqual(remote.calls[1][2], 50, "input epoch is sent")
    expectEqual(remote.calls[1][3], 0, "sequence is sent")
    expectEqual(remote.calls[1][4], "Up", "button is sent")
    expectEqual(remote.calls[1][5], true, "pressed state is sent")
    expectEqual(remote.calls[1][6], nil, "UserId is never sent to server")

    -- An older same-epoch snapshot cannot roll back the sequence or held state.
    local delayed = newSnapshot(12, 1, 101, 50, -1, newState())
    expectEqual(sender:applySnapshot(delayed), true,
        "older sequence snapshot is tolerated without rollback")
    expectEqual(sender:getSnapshot().lastSequence, 0,
        "older snapshot cannot decrease the sequence")
    expectEqual(sender:getSnapshot().inputState.Up, true,
        "older snapshot cannot release a locally held button")

    -- The canonical server echo confirms the locally sent sequence.
    local echo = {
        houseId = "house-a",
        sessionId = 12,
        revision = 2,
        userId = 101,
        playerSlot = 1,
        inputEpoch = 50,
        sequence = 0,
        button = "Up",
        pressed = true,
    }
    expectEqual(sender:applyUpdate("house-a", {
        eventType = "input",
        input = echo,
    }, newSnapshot(12, 2, 101, 50, 0, newState({ Up = true }))), true,
        "server input echo is accepted")
    sent, sequence = sender:setButton("Up", false)
    expectEqual(sent, true, "P1 releases the button")
    expectEqual(sequence, 1, "P1 sequence advances after echo")
    sent, sequence = sender:setButton("Button1", true)
    expectEqual(sent, true, "P1 can queue another button before echo")
    expectEqual(sequence, 2, "later optimistic input advances local sequence")
    local firstEcho = {
        houseId = "house-a",
        sessionId = 12,
        revision = 3,
        userId = 101,
        playerSlot = 1,
        inputEpoch = 50,
        sequence = 1,
        button = "Up",
        pressed = false,
    }
    local firstEchoSnapshot = newSnapshot(
        12, 3, 101, 50, 1, newState({ Button1 = true })
    )
    firstEchoSnapshot.p1InputState.Up = false
    expectEqual(sender:applyUpdate("house-a", {
        eventType = "input",
        input = firstEcho,
    }, firstEchoSnapshot), true,
        "valid echo is accepted while a later sequence is pending")
    expectEqual(sender:getSnapshot().pendingInputCount, 1,
        "later optimistic command remains pending after earlier echo")

    -- A P2 can resume its sequence after being promoted into P1.
    local p2Remote = newRemote()
    local p2Sender = SessionInputSender.new({
        houseId = "house-a",
        userId = 202,
        submitInputRemote = p2Remote,
    })
    local p2Snapshot = newSnapshot(
        12, 4, 101, 50, 1, newState(),
        202, 62, 4, newState({ Down = true })
    )
    expectEqual(p2Sender:applySnapshot(p2Snapshot), true,
        "P2 snapshot is applied")
    local p2Sent, p2Sequence = p2Sender:setButton("Down", false)
    expectEqual(p2Sent, true, "P2 releases a held direction")
    expectEqual(p2Sequence, 5, "P2 advances from server sequence four")

    local promoted = newSnapshot(
        12, 5, 202, 62, 5, newState(),
        nil, nil, nil, newState()
    )
    expectEqual(p2Sender:applySnapshot(promoted), true,
        "promoted player snapshot is applied")
    expectEqual(p2Sender:getSnapshot().playerSlot, 1,
        "promoted player now owns P1")
    expectEqual(p2Sender:getSnapshot().lastSequence, 5,
        "promotion preserves the input sequence")
    local promotedSent, promotedSequence = p2Sender:setButton("Button1", true)
    expectEqual(promotedSent, true, "promoted P1 sends the next input")
    expectEqual(promotedSequence, 6, "promoted P1 continues from sequence five")
    expectEqual(p2Remote.calls[2][3], 6,
        "promoted sequence is sent to RemoteEvent")

    -- A new input epoch resets the sequence baseline, even in the same session.
    local renewed = newSnapshot(
        12, 6, 202, 63, -1, newState(),
        nil, nil, nil, newState()
    )
    expectEqual(p2Sender:applySnapshot(renewed), true,
        "renewed membership epoch is applied")
    expectEqual(p2Sender:getSnapshot().lastSequence, -1,
        "new epoch resets the sequence baseline")
    local renewedSent, renewedSequence = p2Sender:setButton("Left", true)
    expectEqual(renewedSent, true, "renewed P1 can send input")
    expectEqual(renewedSequence, 0, "renewed epoch starts at sequence zero")

    -- Spectators may watch a session but cannot submit controller input.
    local spectatorRemote = newRemote()
    local spectatorSender = SessionInputSender.new({
        houseId = "house-a",
        userId = 303,
        submitInputRemote = spectatorRemote,
    })
    expectEqual(spectatorSender:applySnapshot(renewed), true,
        "spectator receives a session snapshot")
    local spectatorSent, spectatorReason = spectatorSender:setButton("Up", true)
    expectEqual(spectatorSent, false, "spectator cannot send controller input")
    expectEqual(spectatorReason, "not_an_active_player",
        "spectator input rejection reason")
    expectEqual(#spectatorRemote.calls, 0, "spectator sends no RemoteEvent")

    local wrongHouse = newSnapshot(12, 7, 202, 63, -1)
    wrongHouse.houseId = "house-b"
    local wrongAccepted, wrongReason = p2Sender:applySnapshot(wrongHouse)
    expectEqual(wrongAccepted, false, "sender rejects snapshots for other houses")
    expectEqual(wrongReason, "invalid_session_snapshot",
        "wrong-house snapshot reason")

    local oldSession = newSnapshot(11, 9, 202, 63, 7)
    local oldAccepted, oldReason = p2Sender:applySnapshot(oldSession)
    expectEqual(oldAccepted, false, "sender rejects older sessions")
    expectEqual(oldReason, "stale_session", "older session rejection reason")

    local rejected, rejectionReason = sender:handleRequestResult(
        "input", false, "not_allowed_to_control_from_here"
    )
    expectEqual(rejected, false, "input rejection is surfaced")
    expectEqual(rejectionReason, "not_allowed_to_control_from_here",
        "input rejection reason is preserved")
    expectEqual(sender:getSnapshot().lastSequence, 1,
        "a rejected in-flight sequence is not reused")
    expectEqual(sender:handleRequestResult("input", true), true,
        "successful result clears the error")

    -- A newer controller_reset snapshot updates confirmed state even while
    -- multiple optimistic transitions are pending. A rejection removes only
    -- the exact request, preserving any later transition still in flight.
    sent, sequence = sender:setButton("Up", true)
    expectEqual(sent, true, "sender can queue a new press")
    expectEqual(sequence, 2, "new press consumes the next monotonic sequence")
    sent, sequence = sender:setButton("Button1", true)
    expectEqual(sent, true, "sender can queue a second button")
    expectEqual(sequence, 3, "second pending input has its own sequence")
    local resetSnapshot = newSnapshot(
        12, 3, 101, 50, 0, newState({ Up = true }),
        nil, nil, nil, newState()
    )
    expectEqual(sender:applyUpdate("house-a", {
        eventType = "controller_reset",
        snapshot = resetSnapshot,
    }, resetSnapshot), true, "controller reset snapshot is applied")
    expectEqual(sender:getSnapshot().pendingInputCount, 2,
        "snapshot retains transitions newer than server baseline")
    expectEqual(sender:getSnapshot().inputState.Button1, true,
        "later pending transition remains optimistic")
    rejected, rejectionReason = sender:handleRequestResult(
        "input", false, {
            reason = "not_allowed_to_control_from_here",
            inputEpoch = 50,
            sequence = 2,
        }
    )
    expectEqual(rejected, false, "precise input rejection is surfaced")
    expectEqual(rejectionReason, "not_allowed_to_control_from_here",
        "structured rejection reason is preserved")
    expectEqual(sender:getSnapshot().pendingInputCount, 1,
        "only the rejected sequence is removed")
    expectEqual(sender:getSnapshot().inputState.Up, true,
        "rejected press returns to confirmed server state")
    expectEqual(sender:getSnapshot().inputState.Button1, true,
        "unrelated pending button remains active")
    local serverAck = newSnapshot(
        12, 4, 101, 50, 3, newState({ Up = true, Button1 = true }),
        nil, nil, nil, newState()
    )
    expectEqual(sender:applySnapshot(serverAck), true,
        "later accepted state is reconciled")
    expectEqual(sender:getSnapshot().pendingInputCount, 0,
        "server snapshot acknowledges the remaining pending transition")

    -- A newer controller_reset snapshot updates confirmed state even while a
    -- later optimistic input is pending. The rejected request then discards it.
    sent, sequence = sender:setButton("Button1", true)
    expectEqual(sent, true, "sender can queue a later press")
    expectEqual(sequence, 2, "pending press retains monotonic sequence")
    expectEqual(sender:getSnapshot().pendingInputCount, 1,
        "local press is tracked as pending")
    local resetSnapshot = newSnapshot(
        12, 3, 101, 50, 0, newState(),
        nil, nil, nil, newState()
    )
    expectEqual(sender:applyUpdate("house-a", {
        eventType = "controller_reset",
        snapshot = resetSnapshot,
    }, resetSnapshot), true, "controller reset snapshot is applied")
    expectEqual(sender:getSnapshot().inputState.Button1, true,
        "unconfirmed press stays optimistic until request rejection")
    rejected, rejectionReason = sender:handleRequestResult(
        "input", false, "not_allowed_to_control_from_here"
    )
    expectEqual(rejected, false, "controller reset rejection is surfaced")
    expectEqual(sender:getSnapshot().pendingInputCount, 0,
        "rejection clears pending input transitions")
    expectEqual(sender:getSnapshot().inputState.Button1, false,
        "rejection returns to the server-confirmed released state")
    sent, sequence = sender:setButton("Button1", true)
    expectEqual(sent, true, "sender can retry after the reset")
    expectEqual(sequence, 3, "retry skips rather than reuses rejected sequence")

    -- Local RemoteEvent errors do not consume a sequence or mutate button state.
    local failingRemote = newRemote()
    local failingSender = SessionInputSender.new({
        houseId = "house-a",
        userId = 404,
        submitInputRemote = failingRemote,
    })
    expectEqual(failingSender:applySnapshot(
        newSnapshot(13, 1, 404, 70, -1)
    ), true, "failing sender gets active snapshot")
    failingRemote.shouldFail = true
    local remoteAccepted, remoteReason = failingSender:setButton("Right", true)
    expectEqual(remoteAccepted, false, "RemoteEvent failure is reported")
    expectEqual(remoteReason, "input_remote_failed", "remote error reason")
    expectEqual(failingSender:getSnapshot().lastSequence, -1,
        "failed remote call does not consume sequence")
    expectEqual(failingSender:getSnapshot().inputState.Right, false,
        "failed remote call does not change held state")

    -- Session end fences late snapshots from resurrecting the sender.
    expectEqual(sender:applyUpdate("house-a", {
        eventType = "session_ended",
        sessionId = 12,
    }), true, "session end deactivates the sender")
    local late, lateReason = sender:applySnapshot(p1)
    expectEqual(late, false, "late old snapshot is rejected")
    expectEqual(lateReason, "stale_session", "late snapshot rejection reason")
    expectEqual(sender:destroy(), true, "sender destroys")
    expectEqual(sender:getSnapshot().destroyed, true, "destroy state is exposed")

    return true
end

return { run = run }
