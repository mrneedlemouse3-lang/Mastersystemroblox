-- Tests server-approved SessionUpdate events against a local Machine adapter.
local SessionInputRouter = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("SessionInputRouter"))

local BUTTONS = {
    "Up",
    "Down",
    "Left",
    "Right",
    "Button1",
    "Button2",
}

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newState(overrides)
    local state = {}
    for _, button in ipairs(BUTTONS) do
        state[button] = false
    end
    for button, pressed in pairs(overrides or {}) do
        state[button] = pressed
    end
    return state
end

local function newSnapshot(sessionId, revision, p1UserId, p1Epoch,
    p1State, p2UserId, p2Epoch, p2State)
    return {
        houseId = "house-a",
        sessionId = sessionId,
        revision = revision,
        playerCount = 2,
        p1UserId = p1UserId,
        p2UserId = p2UserId,
        p1InputEpoch = p1Epoch,
        p2InputEpoch = p2Epoch,
        p1InputSequence = -1,
        p2InputSequence = p2UserId ~= nil and -1 or nil,
        spectatorCount = 0,
        p1InputState = p1State or newState(),
        p2InputState = p2State or newState(),
    }
end

local function newMachine()
    local machine = {
        controllers = {
            newState(),
            newState(),
        },
        updates = {},
    }
    function machine:setControllerButton(player, button, pressed)
        assert(player == 1 or player == 2, "invalid player slot")
        assert(type(self.controllers[player][button]) == "boolean",
            "invalid controller button")
        self.controllers[player][button] = pressed
        table.insert(self.updates, {
            player = player,
            button = button,
            pressed = pressed,
        })
    end
    return machine
end

local function makeInput(sessionId, userId, playerSlot, epoch,
    sequence, button, pressed, revision)
    return {
        eventType = "input",
        houseId = "house-a",
        sessionId = sessionId,
        revision = revision,
        userId = userId,
        playerSlot = playerSlot,
        inputEpoch = epoch,
        sequence = sequence,
        button = button,
        pressed = pressed,
    }
end

local function run()
    local machine = newMachine()
    local router = SessionInputRouter.new({
        machine = machine,
        houseId = "house-a",
    })

    -- The initial server snapshot initializes both active-low controller ports.
    local p1State = newState({ Up = true })
    local initial = newSnapshot(8, 1, 101, 15, p1State)
    expectEqual(router:applySnapshot(initial), true,
        "initial session snapshot is applied")
    expectEqual(router:getSnapshot().active, true,
        "router becomes active")
    expectEqual(machine.controllers[1].Up, true,
        "snapshot restores P1 held buttons")
    expectEqual(machine.controllers[2].Up, false,
        "empty P2 slot remains released")

    local wrongHouse, wrongHouseReason = router:applyUpdate(
        "house-b",
        { eventType = "spectator_joined", snapshot = initial },
        initial
    )
    expectEqual(wrongHouse, false, "updates for other houses are ignored")
    expectEqual(wrongHouseReason, "house_mismatch", "house mismatch reason")

    local unsafeSnapshot = newSnapshot(8, 2, 101, 15, newState())
    unsafeSnapshot.p1InputSequence = 9007199254740992
    local unsafeAccepted, unsafeReason = router:applySnapshot(unsafeSnapshot)
    expectEqual(unsafeAccepted, false,
        "router rejects sequence baselines outside exact integer range")
    expectEqual(unsafeReason, "invalid_session_snapshot",
        "unsafe sequence baseline rejection reason")

    -- Input events are checked against the current slot, epoch and sequence.
    local p1InputState = newState({ Up = true, Button1 = true })
    local p1InputSnapshot = newSnapshot(8, 2, 101, 15, p1InputState)
    p1InputSnapshot.p1InputSequence = 0
    local p1Button = makeInput(8, 101, 1, 15, 0, "Button1", true, 2)
    local inputUpdate = {
        eventType = "input",
        input = p1Button,
    }
    expectEqual(router:applyUpdate("house-a", inputUpdate, p1InputSnapshot), true,
        "first P1 input is accepted")
    expectEqual(machine.controllers[1].Button1, true,
        "P1 input reaches local Machine")

    local duplicate, duplicateReason = router:applyUpdate(
        "house-a",
        inputUpdate,
        p1InputSnapshot
    )
    expectEqual(duplicate, false, "duplicate input is rejected")
    expectEqual(duplicateReason, "stale_input_sequence",
        "duplicate input rejection reason")

    -- The server snapshot includes P1's accepted Button1 state before P2 joins.
    p1State.Button1 = true

    -- A P2 join changes the snapshot identity and initializes the second pad.
    local p2State = newState({ Down = true })
    local joined = newSnapshot(8, 3, 101, 15, p1State, 202, 22, p2State)
    joined.p1InputSequence = 0
    expectEqual(router:applyUpdate("house-a", {
        eventType = "player2_joined",
        snapshot = joined,
    }, joined), true, "P2 join snapshot is applied")
    expectEqual(machine.controllers[1].Button1, true,
        "P1 state is retained across P2 join")
    expectEqual(machine.controllers[2].Down, true,
        "P2 snapshot state is restored")

    local p2InputState = newState({ Down = true, Left = true })
    local p2InputSnapshot = newSnapshot(
        8, 4, 101, 15, p1State, 202, 22, p2InputState
    )
    p2InputSnapshot.p1InputSequence = 0
    p2InputSnapshot.p2InputSequence = 0
    local p2Left = makeInput(8, 202, 2, 22, 0, "Left", true, 4)
    expectEqual(router:applyUpdate("house-a", {
        eventType = "input",
        input = p2Left,
    }, p2InputSnapshot), true, "P2 input is accepted")
    expectEqual(machine.controllers[2].Left, true,
        "P2 input reaches local Machine")

    -- Promotion moves P2's held state to P1 and clears the old P2 port.
    local promotedState = newState({ Down = true, Left = true })
    local promoted = newSnapshot(8, 5, 202, 22, promotedState)
    promoted.p1InputSequence = 0
    expectEqual(router:applyUpdate("house-a", {
        eventType = "player_promoted",
        snapshot = promoted,
    }, promoted), true, "P2 promotion snapshot is applied")
    expectEqual(machine.controllers[1].Down, true,
        "promoted player's down button moves to P1")
    expectEqual(machine.controllers[1].Left, true,
        "promoted player's left button moves to P1")
    expectEqual(machine.controllers[1].Button1, false,
        "departed P1 button state is cleared")
    expectEqual(machine.controllers[2].Down, false,
        "old P2 port is cleared after promotion")
    expectEqual(machine.controllers[2].Left, false,
        "old P2 left input is cleared")

    local promotedInputState = newState({
        Down = true,
        Left = true,
        Button2 = true,
    })
    local promotedInputSnapshot = newSnapshot(
        8, 6, 202, 22, promotedInputState
    )
    promotedInputSnapshot.p1InputSequence = 1
    local promotedInput = makeInput(
        8, 202, 1, 22, 1, "Button2", true, 6
    )
    expectEqual(router:applyUpdate("house-a", {
        eventType = "input",
        input = promotedInput,
    }, promotedInputSnapshot), true,
        "promoted player's sequence continues in the P1 slot")
    expectEqual(machine.controllers[1].Button2, true,
        "promoted player's new input is applied")

    local staleEpochSnapshot = newSnapshot(
        8, 7, 202, 22, promotedInputState
    )
    staleEpochSnapshot.p1InputSequence = 1
    local staleEpoch = makeInput(8, 202, 1, 21, 2, "Up", true, 7)
    local epochAccepted, epochReason = router:applyUpdate("house-a", {
        eventType = "input",
        input = staleEpoch,
    }, staleEpochSnapshot)
    expectEqual(epochAccepted, false, "stale input epoch is rejected")
    expectEqual(epochReason, "stale_input_epoch",
        "stale input epoch rejection reason")

    local latestState = newState()
    local latestSnapshot = newSnapshot(8, 9, 202, 22, latestState)
    latestSnapshot.p1InputSequence = 1
    expectEqual(router:applySnapshot(latestSnapshot), true,
        "newer snapshot supersedes earlier input revisions")
    local delayedState = newState({ Button1 = true })
    local delayedSnapshot = newSnapshot(8, 8, 202, 22, delayedState)
    delayedSnapshot.p1InputSequence = 1
    local delayedInput = makeInput(
        8, 202, 1, 22, 99, "Button1", true, 8
    )
    local delayedAccepted, delayedReason = router:applyUpdate("house-a", {
        eventType = "input",
        input = delayedInput,
    }, delayedSnapshot)
    expectEqual(delayedAccepted, false,
        "delayed event cannot override a newer snapshot")
    expectEqual(delayedReason, "stale_input_revision",
        "older event is rejected by session revision")
    expectEqual(machine.controllers[1].Button1, false,
        "newer snapshot remains the active controller state")

    -- Session end releases every button and makes late old-session input inert.
    expectEqual(router:applyUpdate("house-a", {
        eventType = "session_ended",
        sessionId = 8,
    }), true, "session end is handled")
    expectEqual(router:getSnapshot().active, false,
        "router becomes inactive after session end")
    for player = 1, 2 do
        for _, button in ipairs(BUTTONS) do
            expectEqual(machine.controllers[player][button], false,
                "session end releases " .. button)
        end
    end

    local lateInput = makeInput(8, 202, 1, 22, 2, "Up", true, 10)
    local lateAccepted, lateReason = router:applyUpdate("house-a", {
        eventType = "input",
        input = lateInput,
    }, promoted)
    expectEqual(lateAccepted, false, "late input from ended session is rejected")
    expectEqual(lateReason, "stale_session",
        "late input rejection reason")

    -- A new session clears old state and starts a fresh input epoch.
    local nextSessionState = newState()
    local nextSession = newSnapshot(9, 1, 303, 31, nextSessionState)
    expectEqual(router:applySnapshot(nextSession), true,
        "new session snapshot is accepted")
    expectEqual(router:getSnapshot().sessionId, 9,
        "router tracks the new session id")
    expectEqual(machine.controllers[1].Button2, false,
        "new session starts with released controls")

    local oldSnapshotAccepted, oldSnapshotReason = router:applySnapshot(initial)
    expectEqual(oldSnapshotAccepted, false,
        "snapshot from older session is rejected")
    expectEqual(oldSnapshotReason, "stale_session",
        "old session snapshot rejection reason")

    -- Explicit clear also fences late snapshots for the detached session.
    expectEqual(router:clear(), true, "router clears current session")
    expectEqual(router:getSnapshot().active, false,
        "manual clear deactivates the router")
    local staleAfterClear, staleAfterClearReason = router:applySnapshot(nextSession)
    expectEqual(staleAfterClear, false,
        "manual clear rejects the prior session snapshot")
    expectEqual(staleAfterClearReason, "stale_session",
        "manual clear stale-session reason")

    expectEqual(router:destroy(), true, "router destroys")
    expectEqual(router:getSnapshot().destroyed, true, "destroyed state is exposed")
    local afterDestroy, afterDestroyReason = router:applySnapshot(nextSession)
    expectEqual(afterDestroy, false, "destroyed router cannot be reused")
    expectEqual(afterDestroyReason, "destroyed", "destroyed reason")

    return true
end

return { run = run }
