-- Deterministic tests for the Z80 memory bus.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Core = ReplicatedStorage:WaitForChild("Gearsystem"):WaitForChild("Core")
local Memory = require(Core:WaitForChild("Memory"))
local SegaMapper = require(Core:WaitForChild("SegaMapper"))
local Bus = require(Core:WaitForChild("Bus"))
local MemoryControl = require(Core:WaitForChild("MemoryControl"))

local BANK_SIZE = 0x4000

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function makeBankTaggedROM(bankCount)
    local rom = table.create and table.create(bankCount * BANK_SIZE) or {}
    for bank = 0, bankCount - 1 do
        for offset = 0, BANK_SIZE - 1 do
            rom[bank * BANK_SIZE + offset + 1] = bank
        end
    end
    return rom
end

local function run()
    local memory = Memory.new()
    local mapper = SegaMapper.new(makeBankTaggedROM(4))
    local bus = Bus.new(memory, mapper)

    expectEqual(bus:read(0x0000), 0, "read fixed cartridge ROM")
    expectEqual(bus:read(0x4000), 1, "read cartridge slot 1")
    expectEqual(bus:read(0x8000), 2, "read cartridge slot 2")
    expectEqual(bus:read(0xC000), 0, "read system RAM")
    expectEqual(bus:read(0xE000), 0, "read mirrored system RAM")

    expectEqual(bus:write(0xC000, 0xA5), true, "write system RAM")
    expectEqual(bus:read(0xC000), 0xA5, "read written system RAM")
    expectEqual(bus:read(0xE000), 0xA5, "RAM write is visible in mirror")

    expectEqual(bus:write(0xFFFD, 3), true, "mapper register write")
    expectEqual(bus:read(0x0400), 3, "mapper write changes ROM slot")
    expectEqual(bus:read(0xFFFD), 3, "mapper write is also stored in RAM")
    expectEqual(bus:read(0xDFFD), 3, "mapper register RAM mirror")

    expectEqual(bus:write(0xFFFC, 0x0C), true, "mapper control write")
    expectEqual(mapper:getControlRegister(), 0x0C, "mapper receives control byte")
    expectEqual(bus:read(0xFFFC), 0x0C, "control byte remains readable from RAM")

    expectEqual(bus:write(0x4000, 0x55), false, "ordinary cartridge ROM write")
    expectEqual(bus:read(0x4000), 1, "ROM data remains unchanged")

    -- Port $3E gates the cartridge slot and internal work RAM independently.
    do
        local gatedMemory = Memory.new()
        local gatedMapper = SegaMapper.new(makeBankTaggedROM(4))
        local memoryControl = MemoryControl.new(0xAB)
        local gatedBus = Bus.new(gatedMemory, gatedMapper, memoryControl)

        expectEqual(gatedBus:read(0x0000), 0, "enabled cartridge passes ROM data")
        gatedBus:write(0xC000, 0xA5)
        memoryControl:write(0xEB) -- Disable cartridge, keep RAM enabled.
        expectEqual(gatedBus:read(0x0000), 0xFF, "disabled cartridge reads open bus")
        expectEqual(gatedBus:write(0xFFFD, 3), true,
            "disabled mapper write still reaches enabled work RAM")
        expectEqual(gatedMapper:getBankRegister(0), 0,
            "disabled cartridge does not receive mapper register writes")
        expectEqual(gatedBus:read(0xDFFD), 3,
            "mapper register address remains RAM when cartridge is disabled")

        memoryControl:write(0xAB)
        expectEqual(gatedBus:read(0x0000), 0, "re-enabled cartridge responds")

        memoryControl:write(0xBB) -- Disable internal RAM, keep cartridge enabled.
        expectEqual(gatedBus:read(0xC000), 0xFF, "disabled RAM reads open bus")
        expectEqual(gatedBus:write(0xC000, 0x55), false,
            "disabled RAM rejects writes")
        memoryControl:write(0xAB)
        expectEqual(gatedBus:read(0xC000), 0xA5,
            "reenabling RAM restores the previous contents")
    end

    -- Cartridge SRAM overlays slot 2 and, when the internal RAM is
    -- disabled by $3E, the C000-FFFF work-RAM window. The bus must not
    -- double-write the onboard RAM while the cartridge SRAM overlay is active.
    do
        local sramMemory = Memory.new(0xCC)
        local sramMapper = SegaMapper.new(makeBankTaggedROM(4), {
            cartridgeRAMSize = 0x8000,
            cartridgeRAMFillValue = 0xEE,
        })
        local sramControl = MemoryControl.new(0xBB) -- Disable onboard RAM.
        local sramBus = Bus.new(sramMemory, sramMapper, sramControl)

        sramBus:write(0xFFFC, 0x08)
        expectEqual(sramBus:read(0x8000), 0xEE,
            "bus routes slot 2 reads to cartridge SRAM")
        sramBus:write(0x8000, 0xA5)
        expectEqual(sramBus:read(0x8000), 0xA5,
            "bus routes slot 2 writes to cartridge SRAM")

        sramBus:write(0xFFFC, 0x0C)
        expectEqual(sramBus:read(0x8000), 0xEE,
            "bus selects second SRAM bank through bit 2")
        sramBus:write(0x8000, 0x5A)
        sramBus:write(0xFFFC, 0x08)
        expectEqual(sramBus:read(0x8000), 0xA5,
            "bus preserves first SRAM bank when switching")

        -- $FFFC bit 4 maps the first SRAM bank over $C000-$FFFF. The
        -- console's own RAM must be disabled by setting port $3E bit 4.
        sramBus:write(0xFFFC, 0x10)
        expectEqual(sramBus:read(0xC000), 0xA5,
            "C000 overlay exposes the same first SRAM bank already written through slot 2")
        sramBus:write(0xC000, 0x5B)
        expectEqual(sramBus:read(0xC000), 0x5B,
            "bus routes C000 writes to cartridge SRAM")
        expectEqual(sramMemory:read(0xC000), 0xCC,
            "SRAM overlay does not also alter internal work RAM")

        -- The C000 window is fixed to SRAM bank zero. Slot 2 selects bank
        -- zero or one independently, and aliases the C000 window only at zero.
        sramBus:write(0xFFFC, 0x18)
        expectEqual(sramBus:read(0x8000), 0x5B,
            "slot-2 bank zero sees data written through the C000 overlay")
        sramBus:write(0xFFFC, 0x1C)
        expectEqual(sramBus:read(0xC000), 0x5B,
            "slot-2 bank selection does not change the fixed C000 SRAM bank")
        expectEqual(sramBus:read(0x8000), 0x5A,
            "slot-2 bank one retains its independent contents")
        sramBus:write(0xFFFC, 0x10)

        -- Disabling the cartridge returns the address to internal RAM,
        -- provided the onboard RAM enable is set.
        sramControl:write(0xEB)
        expectEqual(sramBus:read(0xC000), 0xCC,
            "disabled cartridge reveals the original system RAM")
    end

    local noCartridgeBus = Bus.new(Memory.new(), nil)
    expectEqual(noCartridgeBus:read(0x0000), 0xFF, "empty cartridge window")
    expectEqual(noCartridgeBus:write(0x0000, 0x12), false, "write with no cartridge")

    expectEqual(bus:read(0x1C000), 0xA5, "bus wraps CPU address to 16 bits")
    return true
end

return { run = run }
