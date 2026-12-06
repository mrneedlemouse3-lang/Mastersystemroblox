-- Tests ContextActionService keyboard/gamepad/touch bindings with a fake sender.
local SessionInputBindings = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("SessionInputBindings"))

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

local function copyState(state)
    local copy = {}
    for _, button in ipairs(BUTTONS) do
        copy[button] = state[button]
    end
    return copy
end

local function newState()
    local state = {}
    for _, button in ipairs(BUTTONS) do
        state[button] = false
    end
    return state
end

local function newSender()
    local sender = {
        active = true,
        inputState = newState(),
        calls = {},
    }

    function sender:setButton(button, pressed)
        if not self.active then
            return false, "not_an_active_player"
        end
        if self.inputState[button] == pressed then
            return true, #self.calls
        end
        self.inputState[button] = pressed
        table.insert(self.calls, {
            button = button,
            pressed = pressed,
        })
        return true, #self.calls - 1
    end

    function sender:getSnapshot()
        return {
            active = self.active,
            destroyed = false,
            inputState = copyState(self.inputState),
        }
    end

    return sender
end

local function newContextActionService()
    local service = {
        actions = {},
        titles = {},
        positions = {},
        unbound = {},
    }

    function service:BindAction(actionName, callback, createTouchButton, ...)
        assert(self.actions[actionName] == nil, "duplicate action name")
        self.actions[actionName] = {
            callback = callback,
            createTouchButton = createTouchButton,
            keyCodes = { ... },
        }
    end

    function service:UnbindAction(actionName)
        self.actions[actionName] = nil
        table.insert(self.unbound, actionName)
    end

    function service:SetTitle(actionName, title)
        self.titles[actionName] = title
    end

    function service:SetPosition(actionName, position)
        self.positions[actionName] = position
    end

    function service:fire(actionName, state, inputObject)
        local action = self.actions[actionName]
        assert(action ~= nil, "action is not bound: " .. actionName)
        return action.callback(actionName, state, inputObject)
    end

    return service
end

local function newKeyMap()
    return {
        Up = { "W", "ArrowUp", "GamepadDPadUp" },
        Down = { "S", "ArrowDown", "GamepadDPadDown" },
        Left = { "A", "ArrowLeft", "GamepadDPadLeft" },
        Right = { "D", "ArrowRight", "GamepadDPadRight" },
        Button1 = { "Z", "GamepadA" },
        Button2 = { "X", "GamepadB" },
    }
end

local function newBindings(sender, service)
    return SessionInputBindings.new({
        contextActionService = service,
        sender = sender,
        keyMap = newKeyMap(),
        actionNamePrefix = "HouseOne",
        createTouchButtons = true,
        touchButtonOptions = {
            Up = { title = "↑", position = "dpad_up" },
            Button1 = { title = "1", position = "button_1" },
        },
        inputStates = {
            Begin = "Begin",
            End = "End",
            Cancel = "Cancel",
            UnknownKeyCode = "Unknown",
            Sink = "Sink",
        },
    })
end

local function run()
    local sender = newSender()
    local service = newContextActionService()
    local bindings = newBindings(sender, service)

    expectEqual(bindings:bind(), true, "bindings start")
    expectEqual(bindings:bind(), true, "binding start is idempotent")
    expectEqual(bindings:getSnapshot().bound, true, "bound state is exposed")
    expectEqual(#service.unbound, 0, "no action is unbound on start")

    for _, button in ipairs(BUTTONS) do
        local actionName = "HouseOne_" .. button
        expectEqual(service.actions[actionName] ~= nil, true,
            button .. " action is registered")
        expectEqual(service.actions[actionName].createTouchButton, true,
            button .. " enables ContextActionService touch button")
        expectEqual(#service.actions[actionName].keyCodes,
            #newKeyMap()[button], button .. " key/gamepad mappings are passed")
    end
    expectEqual(service.titles.HouseOne_Up, "↑",
        "touch button title is applied")
    expectEqual(service.positions.HouseOne_Up, "dpad_up",
        "touch button position is applied")

    local firstKey = { KeyCode = "W" }
    local secondKey = { KeyCode = "ArrowUp" }
    expectEqual(service:fire("HouseOne_Up", "Begin", firstKey), "Sink",
        "begin is sunk to the Roblox character controller")
    expectEqual(sender.inputState.Up, true,
        "keyboard press reaches SessionInputSender")
    expectEqual(#sender.calls, 1, "one command is sent for first physical key")

    service:fire("HouseOne_Up", "Begin", secondKey)
    expectEqual(sender.inputState.Up, true,
        "second mapped key keeps the same direction held")
    expectEqual(#sender.calls, 1,
        "multiple physical keys do not duplicate a held-button transition")

    service:fire("HouseOne_Up", "End", firstKey)
    expectEqual(sender.inputState.Up, true,
        "releasing one key does not release another held key")
    expectEqual(#sender.calls, 1, "partial release sends no controller command")

    service:fire("HouseOne_Up", "Cancel", secondKey)
    expectEqual(sender.inputState.Up, false,
        "cancel releases the last held physical key")
    expectEqual(#sender.calls, 2, "final physical release sends one command")

    service:fire("HouseOne_Button1", "Begin", { KeyCode = "Z" })
    expectEqual(sender.inputState.Button1, true,
        "action button one reaches SessionInputSender")
    service:fire("HouseOne_Button1", "End", { KeyCode = "Z" })
    expectEqual(sender.inputState.Button1, false,
        "action button one release reaches SessionInputSender")

    local touchBegin = { KeyCode = "Unknown", TouchId = 44 }
    local touchEnd = { KeyCode = "Unknown", TouchId = 44 }
    service:fire("HouseOne_Button2", "Begin", touchBegin)
    expectEqual(sender.inputState.Button2, true,
        "touch begin uses its independent touch identity")
    service:fire("HouseOne_Button2", "End", touchEnd)
    expectEqual(sender.inputState.Button2, false,
        "touch end with the same TouchId releases the action")

    for _, button in ipairs({ "Left", "Right", "Button2" }) do
        local physicalInput = { KeyCode = button }
        service:fire("HouseOne_" .. button, "Begin", physicalInput)
        expectEqual(sender.inputState[button], true,
            button .. " action drives its own controller button")
        service:fire("HouseOne_" .. button, "End", physicalInput)
        expectEqual(sender.inputState[button], false,
            button .. " action releases its own controller button")
    end

    -- An inactive sender remembers physical state without sending. refresh()
    -- can reconcile a still-held key after a later active-player snapshot.
    sender.active = false
    service:fire("HouseOne_Down", "Begin", { KeyCode = "S" })
    expectEqual(sender.inputState.Down, false,
        "spectator/inactive sender does not emit input")
    expectEqual(bindings:getSnapshot().heldButtons.Down, true,
        "physical state is remembered while inactive")
    sender.active = true
    expectEqual(bindings:refresh(), true,
        "refresh sends currently held controls after activation")
    expectEqual(sender.inputState.Down, true,
        "held key is reconciled to the active sender")

    -- Destruction releases active controls and removes every action binding.
    expectEqual(bindings:destroy(), true, "bindings destroy")
    expectEqual(sender.inputState.Down, false,
        "destroy releases controls that were held")

    local otherSender = newSender()
    otherSender.inputState.Up = true
    local otherService = newContextActionService()
    local otherBindings = newBindings(otherSender, otherService)
    expectEqual(otherBindings:bind(), true,
        "second binding source can be registered")
    otherService:fire("HouseOne_Up", "Begin", { KeyCode = "W" })
    expectEqual(#otherSender.calls, 0,
        "existing held state is not resent or claimed by this adapter")
    otherService:fire("HouseOne_Up", "End", { KeyCode = "W" })
    expectEqual(otherSender.inputState.Up, true,
        "releasing an unowned binding preserves another source's held button")
    expectEqual(otherBindings:destroy(), true,
        "second binding source destroys")
    expectEqual(otherSender.inputState.Up, true,
        "destroy does not release a button owned by another input source")
    expectEqual(bindings:getSnapshot().bound, false,
        "destroy clears bound state")
    expectEqual(bindings:getSnapshot().destroyed, true,
        "destroyed state is exposed")
    expectEqual(#service.unbound, 6,
        "destroy unbinds all six controller actions")
    expectEqual(bindings:destroy(), true, "destroy is idempotent")

    -- A mid-bind failure removes earlier registrations instead of leaking them.
    local failingService = newContextActionService()
    function failingService:BindAction(actionName, callback, createTouchButton, ...)
        if actionName == "Broken_Button1" then
            error("simulated bind failure")
        end
        self.actions[actionName] = {
            callback = callback,
            createTouchButton = createTouchButton,
            keyCodes = { ... },
        }
    end
    local failing = SessionInputBindings.new({
        contextActionService = failingService,
        sender = newSender(),
        keyMap = newKeyMap(),
        actionNamePrefix = "Broken",
        inputStates = {
            Begin = "Begin",
            End = "End",
            Cancel = "Cancel",
            UnknownKeyCode = "Unknown",
            Sink = "Sink",
        },
    })
    local missingTouchSentinel = pcall(function()
        SessionInputBindings.new({
            contextActionService = newContextActionService(),
            sender = newSender(),
            keyMap = newKeyMap(),
            createTouchButtons = true,
            inputStates = {
                Begin = "Begin",
                End = "End",
                Cancel = "Cancel",
                Sink = "Sink",
            },
        })
    end)
    expectEqual(missingTouchSentinel, false,
        "touch bindings require an Unknown KeyCode sentinel")

    local failed, failureReason = failing:bind()
    expectEqual(failed, false, "partial binding failure is reported")
    expectEqual(failureReason, "bind_action_failed",
        "partial binding failure reason is stable")
    expectEqual(next(failingService.actions), nil,
        "partial bind cleans earlier action registrations")

    return true
end

return { run = run }
