-- Deterministic tests for SMS active-low joypad I/O ports.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Core = ReplicatedStorage:WaitForChild("Gearsystem"):WaitForChild("Core")
local ControllerPorts = require(Core:WaitForChild("ControllerPorts"))
local IOPortBus = require(Core:WaitForChild("IOPortBus"))
local MemoryControl = require(Core:WaitForChild("MemoryControl"))

local function formatValue(value)
    if type(value) == "number" then
        return string.format("0x%02X", value)
    end
    return tostring(value)
end

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, formatValue(expected), formatValue(actual)
    ))
end

local function run()
    local ports = ControllerPorts.new()
    expectEqual(ports:readPortDC(), 0xFF, "unpressed port A")
    expectEqual(ports:readPortDD(), 0xFF, "unpressed port B")

    -- Player 1 maps to bits 0-5 on $DC.
    local playerOneMasks = {
        { "Up", 0xFE }, { "Down", 0xFD }, { "Left", 0xFB },
        { "Right", 0xF7 }, { "Button1", 0xEF }, { "Button2", 0xDF },
    }
    for _, item in ipairs(playerOneMasks) do
        ports:setButton(1, item[1], true)
        expectEqual(ports:readPortDC(), item[2], "player 1 " .. item[1])
        ports:setButton(1, item[1], false)
    end

    -- Player 2 direction bits are split across $DC and $DD.
    ports:setButton(2, "Up", true)
    expectEqual(ports:readPortDC(), 0xBF, "player 2 up")
    ports:setButton(2, "Up", false)
    ports:setButton(2, "Down", true)
    expectEqual(ports:readPortDC(), 0x7F, "player 2 down")
    ports:setButton(2, "Down", false)

    local playerTwoMasks = {
        { "Left", 0xFE }, { "Right", 0xFD },
        { "Button1", 0xFB }, { "Button2", 0xF7 },
    }
    for _, item in ipairs(playerTwoMasks) do
        ports:setButton(2, item[1], true)
        expectEqual(ports:readPortDD(), item[2], "player 2 " .. item[1])
        ports:setButton(2, item[1], false)
    end

    -- $3F directions select input (1) or output (0); TH outputs follow
    -- bits 5 and 7, while input-configured TH pins are pulled high.
    ports:writeControl(0xDD) -- P1 TH output-low, P2 TH input.
    expectEqual(ports:readPortDD(), 0xBF, "P1 TH output low")
    ports:writeControl(0x55) -- both TH pins output-low.
    expectEqual(ports:readPortDD(), 0x3F, "both TH outputs low")
    ports:writeControl(0xFF)
    expectEqual(ports:readPortDD(), 0xFF, "TH pins return high as inputs")

    -- H-counter latch pulses are emitted only when an externally visible TH
    -- level changes, including changes caused by direction switching.
    do
        local transitions = {}
        ports:setTHTransitionCallback(function(player, wasHigh, isHigh)
            table.insert(transitions, {
                player = player,
                wasHigh = wasHigh,
                isHigh = isHigh,
            })
        end)
        ports:writeControl(0xDD)
        expectEqual(#transitions, 1, "P1 TH high-to-low creates one edge")
        expectEqual(transitions[1].player, 1, "P1 TH edge identity")
        expectEqual(transitions[1].wasHigh, true, "P1 TH previous high")
        expectEqual(transitions[1].isHigh, false, "P1 TH new low")

        ports:writeControl(0xDD)
        expectEqual(#transitions, 1, "unchanged TH level creates no edge")
        ports:writeControl(0xFD)
        expectEqual(#transitions, 2, "P1 TH low-to-high creates another edge")
        expectEqual(transitions[2].wasHigh, false, "P1 TH old low")
        expectEqual(transitions[2].isHigh, true, "P1 TH new high")

        ports:writeControl(0xFF)
        expectEqual(#transitions, 2,
            "switching high output to high input creates no TH edge")
        ports:writeControl(0x55)
        expectEqual(#transitions, 4,
            "simultaneous P1 and P2 TH transitions are both reported")
        expectEqual(transitions[3].player, 1, "simultaneous P1 edge order")
        expectEqual(transitions[4].player, 2, "simultaneous P2 edge order")

        expectEqual(ports:setTHTransitionCallback(nil), true,
            "TH transition callback can be removed")
        ports:writeControl(0xFF)
        expectEqual(#transitions, 4,
            "removed callback receives no further TH edges")
    end

    -- Official SMS mirror ranges are supported by the bus mapping.
    do
        local ioBus = IOPortBus.new()
        local mappedPorts = ControllerPorts.new()
        mappedPorts:mapToIOBus(ioBus)
        mappedPorts:setButton(1, "Up", true)
        expectEqual(ioBus:read(0xC2), 0xFE, "$DC even-port mirror")
        expectEqual(ioBus:read(0x00FE), 0xFE, "$DC final mirror")
        mappedPorts:setButton(2, "Left", true)
        expectEqual(ioBus:read(0xC1), 0xFE, "$DD odd-port mirror")
        ioBus:write(0x0001, 0x55)
        expectEqual(mappedPorts:readPortDD(), 0x3E, "$3F odd-port mirror write")
        expectEqual(ioBus:write(0x0002, 0xFF), false,
            "even port outside the $3F mirror is unmapped")
    end

    -- Port $3E bit 2 disables controller-chip reads and ignores $3F writes.
    do
        local memoryControl = MemoryControl.new(0xAB)
        local gatedPorts = ControllerPorts.new(memoryControl)
        local ioBus = IOPortBus.new()
        gatedPorts:mapToIOBus(ioBus)
        gatedPorts:setButton(1, "Up", true)
        expectEqual(ioBus:read(0xDC), 0xFE,
            "controller responds while memory-control I/O bit is enabled")
        memoryControl:write(0xAF)
        expectEqual(ioBus:read(0xDC), 0xFF,
            "disabled controller chip returns inactive lines")
        ioBus:write(0x3F, 0x55)
        expectEqual(gatedPorts:getSnapshot().controlRegister, 0xFF,
            "disabled controller chip ignores control writes")
        memoryControl:write(0xAB)
        expectEqual(ioBus:read(0xDC), 0xFE,
            "re-enabling controller chip restores held input")
    end

    -- Reset returns control lines to input and releases all buttons.
    ports:setButton(1, "Button1", true)
    ports:writeControl(0x55)
    ports:reset()
    expectEqual(ports:readPortDC(), 0xFF, "controller reset releases buttons")
    expectEqual(ports:readPortDD(), 0xFF, "controller reset restores TH")
    expectEqual(ports:getSnapshot().controlRegister, 0xFF,
        "controller reset restores $3F register")

    assert(not pcall(function()
        ports:setButton(3, "Up", true)
    end), "invalid player index must fail explicitly")
    assert(not pcall(function()
        ports:setButton(1, "Start", true)
    end), "unsupported button name must fail explicitly")

    return true
end

return { run = run }
