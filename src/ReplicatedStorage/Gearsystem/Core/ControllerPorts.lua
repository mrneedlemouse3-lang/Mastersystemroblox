--[[
    Gearsystem Core - Sega Master System digital controller ports

    Models the active-low two-button joypads on I/O ports $DC/$DD and the
    TH direction/output latch on $3F. Standard SMS mirrored port addresses
    are registered when connected to the I/O bus.

    TH output transitions are exposed for the VDP H-counter latch. Light
    Phaser, Sports Pad, reset-button timing, TR input and full peripheral
    protocols remain outside this digital-pad model.
]]
local ControllerPorts = {}
ControllerPorts.__index = ControllerPorts

local BUTTONS = {
    up = true,
    down = true,
    left = true,
    right = true,
    button1 = true,
    button2 = true,
}

local function assertPlayer(player)
    assert(type(player) == "number" and player % 1 == 0
        and (player == 1 or player == 2),
        "Player must be 1 or 2")
end

local function normalizeButton(button)
    assert(type(button) == "string", "Button name must be a string")
    local normalized = string.lower(button)
    assert(BUTTONS[normalized] == true,
        "Button must be Up, Down, Left, Right, Button1 or Button2")
    return normalized
end

local function clearPressed(value, mask, pressed)
    if pressed then
        return bit32.band(value, bit32.bnot(mask))
    end
    return value
end

function ControllerPorts.new(memoryControl)
    if memoryControl ~= nil then
        assert(type(memoryControl) == "table"
            and type(memoryControl.isControllerIOEnabled) == "function",
            "Memory control must implement isControllerIOEnabled()")
    end
    local self = setmetatable({}, ControllerPorts)
    self.players = {
        { up = false, down = false, left = false, right = false,
            button1 = false, button2 = false },
        { up = false, down = false, left = false, right = false,
            button1 = false, button2 = false },
    }
    -- All four TR/TH pins default to input; output levels default high.
    self.controlRegister = 0xFF
    self.memoryControl = memoryControl
    self.thTransitionCallback = nil
    return self
end

function ControllerPorts:reset()
    for player = 1, 2 do
        for button in pairs(BUTTONS) do
            self.players[player][button] = false
        end
    end
    self.controlRegister = 0xFF
end

function ControllerPorts:setButton(player, button, pressed)
    assertPlayer(player)
    button = normalizeButton(button)
    assert(type(pressed) == "boolean", "Pressed state must be a boolean")
    self.players[player][button] = pressed
end

function ControllerPorts:clearButtons(player)
    if player ~= nil then
        assertPlayer(player)
        for button in pairs(BUTTONS) do
            self.players[player][button] = false
        end
        return
    end

    for index = 1, 2 do
        for button in pairs(BUTTONS) do
            self.players[index][button] = false
        end
    end
end

function ControllerPorts:isEnabled()
    return self.memoryControl == nil
        or self.memoryControl:isControllerIOEnabled()
end

function ControllerPorts:setTHTransitionCallback(callback)
    assert(callback == nil or type(callback) == "function",
        "TH transition callback must be a function or nil")
    self.thTransitionCallback = callback
    return true
end

function ControllerPorts:writeControl(value)
    assert(type(value) == "number" and value % 1 == 0
        and value >= 0 and value <= 0xFF,
        "Controller control value must be an integer from 0 to 255")
    if not self:isEnabled() then
        return false
    end

    local previousPins = self:readPortDD()
    self.controlRegister = value
    local currentPins = self:readPortDD()
    local callback = self.thTransitionCallback
    if callback ~= nil then
        local transitions = {
            { player = 1, mask = 0x40 },
            { player = 2, mask = 0x80 },
        }
        for _, pin in ipairs(transitions) do
            local wasHigh = bit32.band(previousPins, pin.mask) ~= 0
            local isHigh = bit32.band(currentPins, pin.mask) ~= 0
            if wasHigh ~= isHigh then
                callback(pin.player, wasHigh, isHigh)
            end
        end
    end
    return true
end

function ControllerPorts:readPortDC()
    if not self:isEnabled() then
        return 0xFF
    end
    local value = 0xFF
    local playerOne = self.players[1]
    local playerTwo = self.players[2]

    value = clearPressed(value, 0x01, playerOne.up)
    value = clearPressed(value, 0x02, playerOne.down)
    value = clearPressed(value, 0x04, playerOne.left)
    value = clearPressed(value, 0x08, playerOne.right)
    value = clearPressed(value, 0x10, playerOne.button1)
    value = clearPressed(value, 0x20, playerOne.button2)
    value = clearPressed(value, 0x40, playerTwo.up)
    value = clearPressed(value, 0x80, playerTwo.down)
    return value
end

function ControllerPorts:readPortDD()
    if not self:isEnabled() then
        return 0xFF
    end
    local value = 0xFF
    local playerTwo = self.players[2]

    value = clearPressed(value, 0x01, playerTwo.left)
    value = clearPressed(value, 0x02, playerTwo.right)
    value = clearPressed(value, 0x04, playerTwo.button1)
    value = clearPressed(value, 0x08, playerTwo.button2)

    -- RESET and cartridge CONT are high on the ordinary SMS pad-only profile.
    -- TH pins are pulled high while configured as inputs; as outputs they
    -- reflect the corresponding output latch in register $3F.
    local portAThIsInput = bit32.band(self.controlRegister, 0x02) ~= 0
    local portBThIsInput = bit32.band(self.controlRegister, 0x08) ~= 0
    local portATh = portAThIsInput
        or bit32.band(self.controlRegister, 0x20) ~= 0
    local portBTh = portBThIsInput
        or bit32.band(self.controlRegister, 0x80) ~= 0

    if not portATh then
        value = bit32.band(value, bit32.bnot(0x40))
    end
    if not portBTh then
        value = bit32.band(value, bit32.bnot(0x80))
    end
    return value
end

function ControllerPorts:mapToIOBus(ioBus)
    assert(type(ioBus) == "table" and type(ioBus.mapPort) == "function",
        "Controller ports require an I/O bus with mapPort(port, handler)")

    local controlHandler = {
        write = function(_, _address, _lowPort, value)
            self:writeControl(value)
        end,
    }
    local portAHandler = {
        read = function()
            return self:readPortDC()
        end,
    }
    local portBHandler = {
        read = function()
            return self:readPortDD()
        end,
    }

    -- SMS: $3F mirrors across odd ports $01-$3F.
    for port = 0x01, 0x3F, 2 do
        ioBus:mapPort(port, controlHandler)
    end

    -- SMS: $DC mirrors across even ports $C0-$FE; $DD across odd $C1-$FF.
    for port = 0xC0, 0xFE, 2 do
        ioBus:mapPort(port, portAHandler)
    end
    for port = 0xC1, 0xFF, 2 do
        ioBus:mapPort(port, portBHandler)
    end
    return true
end

function ControllerPorts:getSnapshot()
    return {
        playerOne = {
            up = self.players[1].up,
            down = self.players[1].down,
            left = self.players[1].left,
            right = self.players[1].right,
            button1 = self.players[1].button1,
            button2 = self.players[1].button2,
        },
        playerTwo = {
            up = self.players[2].up,
            down = self.players[2].down,
            left = self.players[2].left,
            right = self.players[2].right,
            button1 = self.players[2].button1,
            button2 = self.players[2].button2,
        },
        controlRegister = self.controlRegister,
        portDC = self:readPortDC(),
        portDD = self:readPortDD(),
    }
end

return ControllerPorts
