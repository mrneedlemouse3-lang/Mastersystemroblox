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

    expectEqual(mapper:read(0xC000), nil, "mapper does not own system RAM")
    return true
end

return { run = run }
