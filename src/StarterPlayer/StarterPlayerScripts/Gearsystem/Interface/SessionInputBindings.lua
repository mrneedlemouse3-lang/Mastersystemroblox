-- Binds physical keyboard/gamepad keys and ContextActionService touch buttons
-- to a server-authoritative SessionInputSender.
local SessionInputBindings = {}
SessionInputBindings.__index = SessionInputBindings

local BUTTONS = {
    "Up",
    "Down",
    "Left",
    "Right",
    "Button1",
    "Button2",
}

local function isNonEmptyString(value)
    return type(value) == "string"
        and string.match(value, "%S") ~= nil
end

local function validateKeyMap(keyMap)
    if type(keyMap) ~= "table" then
        return false
    end

    for _, button in ipairs(BUTTONS) do
        local keyCodes = keyMap[button]
        if type(keyCodes) ~= "table" or #keyCodes == 0 then
            return false
        end
        for index = 1, #keyCodes do
            if keyCodes[index] == nil then
                return false
            end
        end
    end

    return true
end

local function hasHeldInput(heldInputs)
    return next(heldInputs) ~= nil
end

local function getInputIdentity(inputStates, actionName, inputObject)
    if inputObject == nil then
        return actionName
    end

    local keyCode = inputObject.KeyCode
    if keyCode ~= nil and keyCode ~= inputStates.UnknownKeyCode then
        return keyCode
    end

    local touchId = inputObject.TouchId
    if touchId ~= nil then
        return "touch:" .. tostring(touchId)
    end

    return inputObject
end

function SessionInputBindings.new(options)
    assert(type(options) == "table", "SessionInputBindings options are required")
    local contextActionService = options.contextActionService
    assert(contextActionService ~= nil
        and type(contextActionService.BindAction) == "function"
        and type(contextActionService.UnbindAction) == "function",
        "ContextActionService with BindAction/UnbindAction is required")

    local sender = options.sender
    assert(type(sender) == "table"
        and type(sender.setButton) == "function"
        and type(sender.getSnapshot) == "function",
        "A SessionInputSender is required")

    assert(validateKeyMap(options.keyMap),
        "keyMap must provide at least one KeyCode for every controller button")
    assert(type(options.inputStates) == "table"
        and options.inputStates.Begin ~= nil
        and options.inputStates.End ~= nil
        and options.inputStates.Cancel ~= nil
        and options.inputStates.Sink ~= nil,
        "inputStates must provide Begin, End, Cancel and Sink values")
    if options.createTouchButtons == true then
        assert(options.inputStates.UnknownKeyCode ~= nil,
            "Touch buttons require the Enum.KeyCode.Unknown sentinel")
    end

    local actionNamePrefix = options.actionNamePrefix or "Gearsystem"
    assert(isNonEmptyString(actionNamePrefix),
        "actionNamePrefix must be a non-empty string")

    local self = setmetatable({}, SessionInputBindings)
    self.contextActionService = contextActionService
    self.sender = sender
    self.keyMap = options.keyMap
    self.inputStates = options.inputStates
    self.actionNamePrefix = actionNamePrefix
    self.createTouchButtons = options.createTouchButtons == true
    self.touchButtonOptions = options.touchButtonOptions or {}
    self.heldInputs = {}
    self.ownedButtons = {}
    self.actionNames = {}
    self.boundButtons = {}
    self.bound = false
    self.destroyed = false
    self.lastError = nil

    for _, button in ipairs(BUTTONS) do
        self.heldInputs[button] = {}
        self.ownedButtons[button] = false
        self.actionNames[button] = actionNamePrefix .. "_" .. button
    end

    return self
end

function SessionInputBindings:_syncButton(button)
    local desiredPressed = hasHeldInput(self.heldInputs[button])
    local stateOK, senderState = pcall(
        self.sender.getSnapshot,
        self.sender
    )
    if not stateOK or type(senderState) ~= "table"
        or type(senderState.inputState) ~= "table" then
        self.lastError = "sender_state_unavailable"
        return false, self.lastError
    end
    if senderState.destroyed then
        self.lastError = "sender_destroyed"
        return false, self.lastError
    end
    if not senderState.active then
        -- Physical state is remembered. A caller may invoke refresh() after
        -- a new active-player snapshot, without fabricating an input event.
        return false, "not_an_active_player"
    end
    if senderState.inputState[button] == desiredPressed then
        if not desiredPressed then
            self.ownedButtons[button] = false
        end
        return true
    end

    if not desiredPressed and not self.ownedButtons[button] then
        -- This adapter never created the held state, so it must not release
        -- a button that belongs to another local input source.
        return true
    end

    local callOK, sent, detail = pcall(
        self.sender.setButton,
        self.sender,
        button,
        desiredPressed
    )
    if not callOK then
        self.lastError = "input_sender_failed"
        return false, self.lastError
    end
    if sent ~= true then
        self.lastError = detail or "input_sender_rejected"
        return false, self.lastError
    end

    -- Claim a button only when this adapter actually changed the sender's
    -- state. If another input source already holds it, destroy() must not
    -- release that other source's button.
    self.ownedButtons[button] = desiredPressed
    self.lastError = nil
    return true
end

function SessionInputBindings:_onAction(button, actionName, inputState, inputObject)
    if self.destroyed then
        return self.inputStates.Sink
    end

    local inputIdentity = getInputIdentity(
        self.inputStates,
        actionName,
        inputObject
    )
    if inputState == self.inputStates.Begin then
        self.heldInputs[button][inputIdentity] = true
    elseif inputState == self.inputStates.End
        or inputState == self.inputStates.Cancel then
        self.heldInputs[button][inputIdentity] = nil
    else
        return self.inputStates.Sink
    end

    local applied, reason = self:_syncButton(button)
    if not applied and reason ~= "not_an_active_player" then
        self.lastError = reason
    end

    -- Sink avoids also moving the Roblox character while a console control
    -- is bound. The adapter never decides whether the sender is authorized.
    return self.inputStates.Sink
end

function SessionInputBindings:_unbindBoundActions()
    local firstError
    for _, button in ipairs(self.boundButtons) do
        local actionName = self.actionNames[button]
        local ok = pcall(
            self.contextActionService.UnbindAction,
            self.contextActionService,
            actionName
        )
        if not ok and firstError == nil then
            firstError = "unbind_action_failed"
        end
    end
    self.boundButtons = {}
    self.bound = false
    return firstError == nil, firstError
end

function SessionInputBindings:bind()
    if self.destroyed then
        return false, "destroyed"
    end
    if self.bound then
        return true
    end

    for _, button in ipairs(BUTTONS) do
        local boundButton = button
        local actionName = self.actionNames[boundButton]
        local callback = function(receivedActionName, inputState, inputObject)
            return self:_onAction(
                boundButton,
                receivedActionName,
                inputState,
                inputObject
            )
        end
        local bound = pcall(
            self.contextActionService.BindAction,
            self.contextActionService,
            actionName,
            callback,
            self.createTouchButtons,
            table.unpack(self.keyMap[boundButton])
        )
        if not bound then
            self:_unbindBoundActions()
            self.lastError = "bind_action_failed"
            return false, self.lastError
        end

        table.insert(self.boundButtons, button)

        if self.createTouchButtons then
            local touchOptions = self.touchButtonOptions[boundButton]
            if type(touchOptions) == "table" then
                if type(touchOptions.title) == "string"
                    and type(self.contextActionService.SetTitle) == "function" then
                    pcall(
                        self.contextActionService.SetTitle,
                        self.contextActionService,
                        actionName,
                        touchOptions.title
                    )
                end
                if touchOptions.position ~= nil
                    and type(self.contextActionService.SetPosition) == "function" then
                    pcall(
                        self.contextActionService.SetPosition,
                        self.contextActionService,
                        actionName,
                        touchOptions.position
                    )
                end
            end
        end
    end

    self.bound = true
    self.lastError = nil
    return true
end

-- Reconcile buttons held while the sender was inactive (for example, during
-- a session transition). Call this after applying an active-player snapshot.
function SessionInputBindings:refresh()
    if self.destroyed then
        return false, "destroyed"
    end

    local succeeded = true
    local firstError
    for _, button in ipairs(BUTTONS) do
        local applied, reason = self:_syncButton(button)
        if not applied and reason ~= "not_an_active_player" then
            succeeded = false
            firstError = firstError or reason
        end
    end

    if not succeeded then
        return false, firstError
    end
    return true
end

function SessionInputBindings:getSnapshot()
    local heldButtons = {}
    for _, button in ipairs(BUTTONS) do
        heldButtons[button] = hasHeldInput(self.heldInputs[button])
    end

    return {
        bound = self.bound,
        destroyed = self.destroyed,
        heldButtons = heldButtons,
        lastError = self.lastError,
    }
end

function SessionInputBindings:destroy()
    if self.destroyed then
        return true
    end

    local firstError
    local stateOK, senderState = pcall(
        self.sender.getSnapshot,
        self.sender
    )
    if stateOK and type(senderState) == "table"
        and senderState.active and type(senderState.inputState) == "table" then
        for _, button in ipairs(BUTTONS) do
            if self.ownedButtons[button]
                and senderState.inputState[button] == true then
                local released, detail = pcall(
                    self.sender.setButton,
                    self.sender,
                    button,
                    false
                )
                if (not released or detail ~= true) and firstError == nil then
                    firstError = "controller_release_failed"
                end
            end
        end
    elseif not stateOK and firstError == nil then
        firstError = "sender_state_unavailable"
    end

    for _, button in ipairs(BUTTONS) do
        self.heldInputs[button] = {}
        self.ownedButtons[button] = false
    end

    local unbound, unbindReason = self:_unbindBoundActions()
    if not unbound and firstError == nil then
        firstError = unbindReason
    end

    self.destroyed = true
    self.lastError = firstError
    if firstError ~= nil then
        return false, firstError
    end
    return true
end

return SessionInputBindings
