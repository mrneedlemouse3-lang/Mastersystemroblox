-- Deterministic tests for the initial Sega standard ROM mapper.
local SegaMapper = require(game:GetService("ReplicatedStorage")
    :WaitForChild("Gearsystem")
    :WaitForChild("Core")
    :WaitForChild("SegaMapper"))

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
    local mapper = SegaMapper.new(makeBankTaggedROM(4))

    expectEqual(mapper:read(0x0000), 0, "fixed reset vector bank")
    expectEqual(mapper:read(0x03FF), 0, "last byte of fixed 1 KiB")
    expectEqual(mapper:read(0x0400), 0, "initial slot 0")
    expectEqual(mapper:read(0x4000), 1, "initial slot 1")
    expectEqual(mapper:read(0x8000), 2, "initial slot 2")

    expectEqual(mapper:write(0xFFFD, 3), true, "write slot 0 register")
    expectEqual(mapper:read(0x0400), 3, "slot 0 changes bank")
    expectEqual(mapper:read(0x0000), 0, "fixed 1 KiB does not move")

    expectEqual(mapper:write(0xFFFE, 2), true, "write slot 1 register")
    expectEqual(mapper:read(0x4000), 2, "slot 1 changes bank")

    expectEqual(mapper:write(0xFFFF, 5), true, "write slot 2 register")
    expectEqual(mapper:getBankRegister(2), 5, "raw slot 2 bank register")
    expectEqual(mapper:read(0x8000), 1, "bank selection wraps for four-bank ROM")

    expectEqual(mapper:write(0xFFFC, 0x0C), true, "write control register")
    expectEqual(mapper:getControlRegister(), 0x0C, "control register retained")
    expectEqual(mapper:write(0x4000, 0x12), false, "ROM data write ignored")

    mapper:reset()
    expectEqual(mapper:read(0x4000), 1, "reset restores slot 1 default")
    expectEqual(mapper:read(0x8000), 2, "reset restores slot 2 default")

    local partialROM = {}
    for index = 1, BANK_SIZE + 4 do
        partialROM[index] = 0x5A
    end
    local partialMapper = SegaMapper.new(partialROM)
    expectEqual(partialMapper:read(0x4000), 0x5A, "partial second bank data")
    expectEqual(partialMapper:read(0x4004), 0xFF, "unpopulated ROM bytes")

    -- Optional cartridge SRAM maps over slot 2 through $FFFC bits 3/2.
    do
        local sramMapper = SegaMapper.new(makeBankTaggedROM(4), {
            cartridgeRAMSize = 0x8000,
            cartridgeRAMFillValue = 0xEE,
        })
        expectEqual(sramMapper:getCartridgeRAMSize(), 0x8000,
            "configured cartridge SRAM capacity")
        expectEqual(sramMapper:getSnapshot().cartridgeRAMSize, 0x8000,
            "mapper snapshot reports SRAM capacity")
        expectEqual(sramMapper:read(0x8000), 2,
            "slot 2 remains ROM until SRAM enable bit is set")

        sramMapper:write(0xFFFC, 0x08)
        expectEqual(sramMapper:read(0x8000), 0xEE,
            "bit 3 maps SRAM bank zero over slot 2")
        expectEqual(sramMapper:getSnapshot().slot2RAMEnabled, true,
            "mapper snapshot reports slot 2 SRAM overlay")
        expectEqual(sramMapper:write(0x8000, 0xA5), true,
            "write SRAM bank zero")
        expectEqual(sramMapper:read(0x8000), 0xA5,
            "read SRAM bank zero")

        sramMapper:write(0xFFFC, 0x0C)
        expectEqual(sramMapper:read(0x8000), 0xEE,
            "bit 2 selects SRAM bank one")
        expectEqual(sramMapper:write(0x8000, 0x5A), true,
            "write SRAM bank one")
        sramMapper:write(0xFFFC, 0x08)
        expectEqual(sramMapper:read(0x8000), 0xA5,
            "switching banks preserves bank zero")
        sramMapper:write(0xFFFC, 0x0C)
        expectEqual(sramMapper:read(0x8000), 0x5A,
            "switching banks preserves bank one")

        -- Bit 4 maps the first 16 KiB SRAM window over $C000-$FFFF.
        sramMapper:write(0xFFFC, 0x10)
        expectEqual(sramMapper:isCartridgeRAMMapped(0xC000), true,
            "system RAM overlay reports mapped")
        expectEqual(sramMapper:isCartridgeRAMMapped(0xBFFF), false,
            "system RAM overlay does not affect slot 2")
        expectEqual(sramMapper:read(0xC000), 0xA5,
            "system RAM window aliases the first 16 KiB already written as slot-2 bank zero")
        expectEqual(sramMapper:write(0xC000, 0x7B), true,
            "write system-window SRAM")
        expectEqual(sramMapper:read(0xC000), 0x7B,
            "read system-window SRAM")

        -- The fixed $C000-$FFFF window shares physical SRAM bank zero with
        -- slot 2. Bit 2 changes only the selectable slot-2 half.
        sramMapper:write(0xFFFC, 0x18)
        expectEqual(sramMapper:read(0x8000), 0x7B,
            "slot-2 bank zero aliases writes through the system-RAM overlay")
        sramMapper:write(0xFFFC, 0x1C)
        expectEqual(sramMapper:read(0xC000), 0x7B,
            "slot-2 bank select does not change the fixed system-RAM SRAM window")
        expectEqual(sramMapper:read(0x8000), 0x5A,
            "slot 2 independently selects SRAM bank one")

        sramMapper:write(0xFFFC, 0x10)
        expectEqual(sramMapper:write(0xFFFD, 3), true,
            "mapper register remains writable while SRAM overlays system RAM")
        expectEqual(sramMapper:getBankRegister(0), 3,
            "mapper register updates alongside SRAM overlay")
        expectEqual(sramMapper:read(0xFFFD), 3,
            "mapped SRAM is readable at mapper register address")

        sramMapper:reset()
        expectEqual(sramMapper:read(0x8000), 2,
            "mapper reset restores ROM slot")
        sramMapper:write(0xFFFC, 0x10)
        expectEqual(sramMapper:read(0xC000), 0x7B,
            "mapper reset preserves cartridge SRAM contents")
    end

    -- An 8 KiB cartridge SRAM device repeats to fill a 16 KiB mapper slot.
    do
        local smallSRAMMapper = SegaMapper.new(makeBankTaggedROM(2), {
            cartridgeRAMSize = 0x2000,
            cartridgeRAMFillValue = 0xE7,
        })
        smallSRAMMapper:write(0xFFFC, 0x08)
        expectEqual(smallSRAMMapper:write(0x8000, 0x42), true,
            "write first half of mirrored 8 KiB SRAM")
        expectEqual(smallSRAMMapper:read(0xA000), 0x42,
            "8 KiB SRAM repeats in second half of slot 2")
        smallSRAMMapper:write(0xFFFC, 0x0C)
        expectEqual(smallSRAMMapper:read(0x8000), 0x42,
            "bit 2 has no effect when SRAM is smaller than 16 KiB")
    end

    assert(not pcall(function()
        SegaMapper.new(makeBankTaggedROM(1), { cartridgeRAMSize = 0x1000 })
    end), "unsupported cartridge SRAM capacity must fail")

    expectEqual(mapper:read(0xC000), nil, "mapper does not own system RAM")
    return true
end

return { run = run }
