-- Deterministic tests for the Z80 register file.
local Z80Registers = require(game:GetService("ReplicatedStorage")
    :WaitForChild("Gearsystem")
    :WaitForChild("Core")
    :WaitForChild("Z80Registers"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function expectError(callback, label)
    local ok = pcall(callback)
    assert(not ok, label .. ": expected an error")
end

local function run()
    local registers = Z80Registers.new()

    -- Default reset profile is deliberately aligned with the Gearsystem
    -- reference emulator; it is not a claim about undefined silicon power-on state.
    expectEqual(registers:get16("AF"), 0x0040, "reset AF")
    expectEqual(registers:get16("SP"), 0xDFF0, "reset SP")
    expectEqual(registers:get16("PC"), 0x0000, "reset PC")
    expectEqual(registers:get16("IX"), 0xFFFF, "reset IX")
    expectEqual(registers:get16("IY"), 0xFFFF, "reset IY")
    expectEqual(registers:get8("I"), 0, "reset I")
    expectEqual(registers:get8("R"), 0, "reset R")

    registers:set16("BC", 0x1234)
    expectEqual(registers:get8("B"), 0x12, "B reads high byte")
    expectEqual(registers:get8("C"), 0x34, "C reads low byte")
    registers:set8("C", 0xA5)
    expectEqual(registers:get16("BC"), 0x12A5, "C write preserves B")
    registers:set8("B", 0x5A)
    expectEqual(registers:get16("BC"), 0x5AA5, "B write preserves C")

    registers:set16("AF", 0x12C3)
    expectEqual(registers:get8("A"), 0x12, "A high byte")
    expectEqual(registers:get8("F"), 0xC3, "F low byte")
    registers:set8("F", 0x5A)
    expectEqual(registers:get16("AF"), 0x125A, "F write preserves A")
    expectEqual(registers:getFlagWriteCount(), 1, "explicit F writes are counted")
    expectEqual(registers:get8("F"), 0x5A, "F read returns value")
    expectEqual(registers:getFlagWriteCount(), 1, "F read does not count as a write")
    registers:set16("AF", 0x3412)
    expectEqual(registers:getFlagWriteCount(), 1,
        "direct AF pair load does not count as an ALU flag write")

    registers:set16("IX", 0x4567)
    registers:set8("IXH", 0x89)
    expectEqual(registers:get16("IX"), 0x8967, "IXH write")
    registers:set8("IXL", 0xAB)
    expectEqual(registers:get16("IX"), 0x89AB, "IXL write")

    registers:set16("IY", 0x1357)
    registers:set8("IYH", 0x24)
    registers:set8("IYL", 0x68)
    expectEqual(registers:get16("IY"), 0x2468, "IY byte access")

    registers:set16("WZ", 0xA1B2)
    expectEqual(registers:get8("WZH"), 0xA1, "WZ high byte")
    expectEqual(registers:get8("WZL"), 0xB2, "WZ low byte")

    registers:set16("AF", 0x1111)
    registers:set16("AF2", 0xAAAA)
    registers:exchangeAF()
    expectEqual(registers:get16("AF"), 0xAAAA, "EX AF swaps primary AF")
    expectEqual(registers:get16("AF2"), 0x1111, "EX AF swaps alternate AF")

    registers:set16("BC", 0x1111)
    registers:set16("DE", 0x2222)
    registers:set16("HL", 0x3333)
    registers:set16("BC2", 0xAAAA)
    registers:set16("DE2", 0xBBBB)
    registers:set16("HL2", 0xCCCC)
    registers:exchangeGeneral()
    expectEqual(registers:get16("BC"), 0xAAAA, "EXX swaps BC")
    expectEqual(registers:get16("DE"), 0xBBBB, "EXX swaps DE")
    expectEqual(registers:get16("HL"), 0xCCCC, "EXX swaps HL")
    expectEqual(registers:get16("BC2"), 0x1111, "EXX swaps alternate BC")

    registers:set8("R", 0xFF)
    expectEqual(registers:incrementRefreshRegister(), 0x80, "R preserves bit 7")
    registers:set8("R", 0x7E)
    expectEqual(registers:incrementRefreshRegister(), 0x7F, "R increments low seven bits")
    expectEqual(registers:incrementRefreshRegister(), 0x00, "R wraps low seven bits")

    registers:setInterruptFlipFlops(true, false)
    local iff1, iff2 = registers:getInterruptFlipFlops()
    expectEqual(iff1, true, "IFF1")
    expectEqual(iff2, false, "IFF2")
    registers:setInterruptMode(2)
    expectEqual(registers:getInterruptMode(), 2, "interrupt mode")

    registers:reset({ PC = 0x0100, IFF1 = true, interruptMode = 1 })
    expectEqual(registers:getFlagWriteCount(), 0, "reset clears F write counter")
    expectEqual(registers:get16("PC"), 0x0100, "custom reset PC")
    expectEqual(registers:get16("SP"), 0xDFF0, "custom reset keeps default SP")
    expectEqual(registers.IFF1, true, "custom reset IFF1")
    expectEqual(registers.IFF2, false, "custom reset IFF2")
    expectEqual(registers:getInterruptMode(), 1, "custom reset IM")

    expectError(function()
        registers:setInterruptMode(3)
    end, "invalid interrupt mode")
    expectError(function()
        registers:set8("A", 0x100)
    end, "out-of-range byte")
    expectError(function()
        registers:set16("PC", -1)
    end, "out-of-range word")

    local snapshot = registers:snapshot()
    snapshot.PC = 0xBEEF
    expectEqual(registers:get16("PC"), 0x0100, "snapshot does not mutate CPU state")
    return true
end

return { run = run }
