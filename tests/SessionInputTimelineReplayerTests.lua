-- Tests deterministic reconstruction from a complete timestamped controller timeline.
local SessionInputTimelineReplayer = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("SessionInputTimelineReplayer"))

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

local function copyState(state)
    local result = {}
    for _, button in ipairs(BUTTONS) do
        result[button] = state[button]
    end
    return result
end

local function newCheckpoint(sequence, serverTime, revision,
    p1UserId, p1State, p2UserId, p2State)
    return {
        sequence = sequence,
        serverTime = serverTime,
        revision = revision,
        p1UserId = p1UserId,
        p2UserId = p2UserId,
        p1InputState = p1State or newState(),
        p2InputState = p2State or newState(),
    }
end

local function newReplay()
    local events = {
        newCheckpoint(0, 100, 1, 101, newState()),
        newCheckpoint(1, 101, 2, 101, newState(), 202, newState({ Up = true })),
        newCheckpoint(2, 102, 3, 202, newState({ Up = true })),
    }
    return {
        houseId = "house-a",
        sessionId = 9,
        startedAt = 100,
        serverTime = 102.5,
        historyComplete = true,
        firstEventSequence = 0,
        latestEventSequence = 2,
        events = events,
        snapshot = {
            houseId = "house-a",
            sessionId = 9,
            revision = 3,
            playerCount = 2,
            p1UserId = 202,
            p2UserId = nil,
            p1InputState = copyState(events[3].p1InputState),
            p2InputState = newState(),
        },
    }
end

local function newMachine(region)
    local machine = {
        vdp = { region = region or "ntsc" },
        totalTStates = 0,
        stepCount = 0,
        resetCount = 0,
        controllers = {
            newState(),
            newState(),
        },
        controllerCalls = {},
        drainedSamples = 0,
    }
    function machine:reset()
        self.totalTStates = 0
        self.stepCount = 0
        self.controllers = { newState(), newState() }
        self.resetCount = self.resetCount + 1
    end
    function machine:step()
        self.totalTStates = self.totalTStates + 4
        self.stepCount = self.stepCount + 1
        return 4
    end
    function machine:getTotalTStates()
        return self.totalTStates
    end
    function machine:setControllerButton(playerSlot, button, pressed)
        self.controllers[playerSlot][button] = pressed
        table.insert(self.controllerCalls, {
            playerSlot = playerSlot,
            button = button,
            pressed = pressed,
        })
    end
    function machine:drainAudioSamples()
        return {}
    end
    return machine
end

local function run()
    local machine = newMachine("ntsc")
    local replayer = SessionInputTimelineReplayer.new({
        machine = machine,
        cpuClockHz = 4,
    })

    expectEqual(replayer:load(newReplay()), true,
        "complete replay timeline loads")
    expectEqual(machine.resetCount, 1,
        "replay starts from a reset Machine")
    expectEqual(replayer:getSnapshot().appliedEvents, 0,
        "load defers checkpoint application to bounded advance")

    local advanced, done, progress = replayer:advance(1)
    expectEqual(advanced, true, "first bounded advance succeeds")
    expectEqual(done, false, "first bounded advance yields before replay end")
    expectEqual(machine.stepCount, 1,
        "instruction budget bounds the first advance to one step")
    expectEqual(machine.controllers[2].Up, true,
        "P2 join checkpoint applies after reaching its timestamp")
    expectEqual(progress.appliedEvents, 2,
        "start and P2 join checkpoints are applied")

    advanced, done = replayer:advance(1)
    expectEqual(advanced, true, "second bounded advance succeeds")
    expectEqual(done, false, "second advance reaches promotion but not target time")
    expectEqual(machine.controllers[1].Up, true,
        "promotion restores former P2 held state to P1")
    expectEqual(machine.controllers[2].Up, false,
        "promotion releases the vacated P2 controller")

    advanced, done, progress = replayer:advance(1)
    expectEqual(advanced, true, "final bounded advance succeeds")
    expectEqual(done, true, "replay completes at server snapshot time")
    expectEqual(progress.totalTStates, 12,
        "whole-instruction overshoot is reported rather than hidden")
    expectEqual(progress.targetTStates, 10,
        "replay target uses the NTSC CPU clock")
    expectEqual(progress.executedInstructions, 3,
        "replay performs exactly three fake Z80 instructions")
    expectEqual(progress.appliedEvents, 3,
        "all server controller checkpoints are applied")
    expectEqual(machine.controllers[1].Up, true,
        "latest P1 state matches the server snapshot")
    expectEqual(machine.controllers[2].Up, false,
        "latest P2 state remains released")
    expectEqual(machine.drainedSamples, 0,
        "synthetic replay has no audio backlog to discard")

    local completeAgain, completeValue = replayer:advance(1)
    expectEqual(completeAgain, true, "completed replay is idempotent")
    expectEqual(completeValue, true, "completed replay remains complete")

    -- A later authorized server snapshot appends checkpoints without resetting
    -- the CPU/VDP state already reconstructed from the complete original prefix.
    local extended = newReplay()
    extended.events = {
        newCheckpoint(0, 100, 1, 101, newState()),
        newCheckpoint(1, 101, 2, 101, newState(), 202, newState({ Up = true })),
        newCheckpoint(2, 102, 3, 202, newState({ Up = true })),
        newCheckpoint(3, 103, 4, 202,
            newState({ Up = true, Button1 = true })),
    }
    extended.serverTime = 103.5
    extended.latestEventSequence = 3
    extended.snapshot = {
        houseId = "house-a",
        sessionId = 9,
        revision = 4,
        playerCount = 1,
        p1UserId = 202,
        p2UserId = nil,
        p1InputState = newState({ Up = true, Button1 = true }),
        p2InputState = newState(),
    }
    local extendedOK, extension = replayer:extend(extended)
    expectEqual(extendedOK, true,
        "new complete server history extends an existing reconstructed Machine")
    expectEqual(extension.appendedEvents, 1,
        "extension reports the appended checkpoint count")
    expectEqual(machine.resetCount, 1,
        "extension never resets the existing Machine")
    local extendedAdvanced, extendedDone, extendedProgress = replayer:advance(1)
    expectEqual(extendedAdvanced, true, "extended timeline advances")
    expectEqual(extendedDone, true, "extended timeline catches up to the new server time")
    expectEqual(extendedProgress.appliedEvents, 4,
        "new checkpoint is applied after the preserved prefix")
    expectEqual(machine.controllers[1].Button1, true,
        "newly appended controller state reaches the Machine")
    expectEqual(machine.resetCount, 1,
        "continued replay preserves CPU/VDP state")

    local prefixMismatch = {
        houseId = "house-a",
        sessionId = 9,
        startedAt = 100,
        serverTime = 104,
        historyComplete = true,
        firstEventSequence = 0,
        latestEventSequence = 3,
        events = {
            newCheckpoint(0, 100, 1, 101, newState()),
            newCheckpoint(1, 101, 2, 101, newState(), 202, newState()),
            newCheckpoint(2, 102, 3, 202, newState({ Up = true })),
            newCheckpoint(3, 103, 4, 202,
                newState({ Up = true, Button1 = true })),
        },
        snapshot = extended.snapshot,
    }
    local prefixOK, prefixReason = replayer:extend(prefixMismatch)
    expectEqual(prefixOK, false, "changed historical prefix is rejected")
    expectEqual(prefixReason, "replay_history_prefix_mismatch",
        "changed historical prefix rejection is explicit")
    expectEqual(machine.resetCount, 1,
        "rejected extension leaves the Machine untouched")

    local otherSession = {
        houseId = "house-a",
        sessionId = 10,
        startedAt = 100,
        serverTime = 104,
        historyComplete = true,
        firstEventSequence = 0,
        latestEventSequence = 3,
        events = extended.events,
        snapshot = {
            houseId = "house-a", sessionId = 10, revision = 4,
            playerCount = 1, p1UserId = 202, p2UserId = nil,
            p1InputState = newState({ Up = true, Button1 = true }),
            p2InputState = newState(),
        },
    }
    local identityOK, identityReason = replayer:extend(otherSession)
    expectEqual(identityOK, false, "another session cannot extend the timeline")
    expectEqual(identityReason, "replay_identity_mismatch",
        "session identity rejection is explicit")

    -- Truncated history cannot be used to reconstruct a console from power-on.
    local incompleteMachine = newMachine("ntsc")
    local incompleteReplayer = SessionInputTimelineReplayer.new({
        machine = incompleteMachine,
        cpuClockHz = 4,
    })
    local incomplete = newReplay()
    incomplete.historyComplete = false
    local loaded, loadReason = incompleteReplayer:load(incomplete)
    expectEqual(loaded, false, "truncated history is rejected")
    expectEqual(loadReason, "history_incomplete",
        "truncated history rejection is explicit")
    expectEqual(incompleteMachine.resetCount, 0,
        "invalid replay does not mutate the supplied Machine")

    -- A sequence gap or state mismatch is rejected before Machine reset.
    local gapMachine = newMachine("ntsc")
    local gapReplayer = SessionInputTimelineReplayer.new({
        machine = gapMachine,
        cpuClockHz = 4,
    })
    local gap = newReplay()
    gap.events[2].sequence = 5
    local gapLoaded, gapReason = gapReplayer:load(gap)
    expectEqual(gapLoaded, false, "non-contiguous replay sequence is rejected")
    expectEqual(gapReason, "invalid_replay_timeline",
        "sequence gap rejection reason")
    expectEqual(gapMachine.resetCount, 0,
        "malformed history does not reset Machine")

    local mismatchMachine = newMachine("ntsc")
    local mismatchReplayer = SessionInputTimelineReplayer.new({
        machine = mismatchMachine,
        cpuClockHz = 4,
    })
    local mismatch = newReplay()
    mismatch.snapshot.p1InputState.Up = false
    local mismatchLoaded, mismatchReason = mismatchReplayer:load(mismatch)
    expectEqual(mismatchLoaded, false, "snapshot/checkpoint mismatch is rejected")
    expectEqual(mismatchReason, "replay_snapshot_mismatch",
        "snapshot mismatch rejection reason")
    expectEqual(mismatchMachine.resetCount, 0,
        "mismatched snapshot does not reset Machine")

    -- PAL replay uses its independent Master System CPU clock.
    local palMachine = newMachine("pal")
    local palReplayer = SessionInputTimelineReplayer.new({
        machine = palMachine,
    })
    local palReplay = newReplay()
    palReplay.serverTime = 100 + (2 / 3546893)
    palReplay.events = {
        newCheckpoint(0, 100, 1, 101, newState()),
    }
    palReplay.latestEventSequence = 0
    palReplay.snapshot = {
        houseId = "house-a",
        sessionId = 9,
        revision = 1,
        playerCount = 1,
        p1UserId = 101,
        p2UserId = nil,
        p1InputState = newState(),
        p2InputState = newState(),
    }
    expectEqual(palReplayer:load(palReplay), true,
        "PAL timeline loads with matching machine region")
    local palAdvanced, palDone = palReplayer:advance(1)
    expectEqual(palAdvanced, true, "PAL replay advances")
    expectEqual(palDone, true, "PAL replay reaches its two-T-state target")
    expectEqual(palReplayer:getSnapshot().targetTStates, 2,
        "PAL target uses PAL CPU clock")

    expectEqual(replayer:destroy(), true, "replayer destroys")
    expectEqual(replayer:getSnapshot().destroyed, true,
        "destroyed state is exposed")
    local afterDestroy, destroyReason = replayer:advance(1)
    expectEqual(afterDestroy, false, "destroyed replayer cannot advance")
    expectEqual(destroyReason, "destroyed", "destroyed reason")

    return true
end

return { run = run }
