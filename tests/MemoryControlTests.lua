-- Deterministic tests for the Master System memory-enable register ($3E).
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Core = ReplicatedStorage:WaitForChild("Gearsystem"):WaitForChild("Core")
local MemoryControl = require(Core:WaitForChild("MemoryControl"))
local IOPortBus = require(Core:WaitForChild("IOPortBus"))
local ControllerPorts = require(Core:WaitForChild("ControllerPorts"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function run()
    -- The standalone emulator starts in the familiar BIOS-post-boot state
    -- with cartridge, system RAM and controller I/O enabled ($AB).
    do
        local control = MemoryControl.new()
        expectEqual(control:getValue(), 0xAB, "default cartridge-run profile")
        expectEqual(control:isCartridgeSlotEnabled(), true, "default cartridge enabled")
        expectEqual(control:isSystemRAMEnabled(), true, "default work RAM enabled")
        expectEqual(control:isControllerIOEnabled(), true, "default controller I/O enabled")
        expectEqual(control:isSystemBIOSEnabled(), false, "default BIOS disabled")
        expectEqual(control:isCardSlotEnabled(), false, "default card slot disabled")
        expectEqual(control:isExpansionSlotEnabled(), false, "default expansion slot disabled")
    end

    -- Active-low bits are decoded independently.
    do
        local control = MemoryControl.new(0xAB)
        control:write(0xEB)
        expectEqual(control:isCartridgeSlotEnabled(), false,
            "bit 6 disables cartridge")
        expectEqual(control:isSystemRAMEnabled(), true,
            "cartridge disable leaves RAM enabled")
        expectEqual(control:isControllerIOEnabled(), true,
            "cartridge disable leaves controller I/O enabled")

        control:write(0xBB)
        expectEqual(control:isCartridgeSlotEnabled(), true,
            "RAM disable leaves cartridge enabled")
        expectEqual(control:isSystemRAMEnabled(), false,
            "bit 4 disables internal RAM")

        control:write(0xAF)
        expectEqual(control:isControllerIOEnabled(), false,
            "bit 2 disables controller I/O")
    end

    -- The memory control register is mirrored over even ports $00-$3E.
    do
        local control = MemoryControl.new()
        local ioBus = IOPortBus.new()
        control:mapToIOBus(ioBus)
        local controllers = ControllerPorts.new(control)
        controllers:mapToIOBus(ioBus)
        ioBus:write(0xAB00, 0xEB)
        expectEqual(control:getValue(), 0xEB, "port $00 mirror")
        ioBus:write(0xAB02, 0xBB)
        expectEqual(control:getValue(), 0xBB, "port $02 mirror")
        ioBus:write(0xAB3E, 0xAF)
        expectEqual(control:getValue(), 0xAF, "port $3E register")
        expectEqual(ioBus:write(0xAB3F, 0x00), true,
            "$3F remains independently mapped by controller device")
    end

    -- Reset restores the constructor-selected profile.
    do
        local control = MemoryControl.new(0xAB)
        control:write(0xFF)
        control:reset()
        expectEqual(control:getValue(), 0xAB, "reset restores selected initial profile")
        control:reset(0xA8)
        expectEqual(control:getValue(), 0xA8, "reset can install another profile")
    end

    assert(not pcall(function()
        MemoryControl.new(0x100)
    end), "out-of-range initial value must fail")
    assert(not pcall(function()
        local control = MemoryControl.new()
        control:write(-1)
    end), "negative register value must fail")

    return true
end

return { run = run }
