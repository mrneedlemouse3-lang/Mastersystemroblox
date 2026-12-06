--[[
    Gearsystem Core - Z80 8-bit ALU

    Pure helpers for 8-bit arithmetic and logic. The caller owns CPU
    registers and decides whether to write the returned result to A or
    a destination register. Every operation returns result, flags.

    This module deliberately does not implement instruction decoding,
    machine cycles, Q-latch behavior, or 16-bit operations. DAA and the
    four accumulator-only rotate variants are included as pure helpers.
]]
local Z80ALU = {}

local FLAG = {
    C = 0x01,
    N = 0x02,
    PV = 0x04,
    X = 0x08,
    H = 0x10,
    Y = 0x20,
    Z = 0x40,
    S = 0x80,
}

Z80ALU.Flags = FLAG

local XY_MASK = bit32.bor(FLAG.X, FLAG.Y)
local PARITY = {}

for value = 0, 0xFF do
    local remaining = value
    local oneBits = 0

    while remaining > 0 do
        oneBits = oneBits + (remaining % 2)
        remaining = math.floor(remaining / 2)
    end

    PARITY[value + 1] = (oneBits % 2) == 0
end

local function assertByte(value, label)
    assert(
        type(value) == "number"
            and value % 1 == 0
            and value >= 0
            and value <= 0xFF,
        label .. " must be an integer from 0 to 255"
    )
    return value
end

local function assertCarry(carry)
    assert(carry == 0 or carry == 1, "Carry input must be 0 or 1")
    return carry
end

local function flagsFromResult(result)
    local flags = 0

    if result >= 0x80 then
        flags = bit32.bor(flags, FLAG.S)
    end
    if result == 0 then
        flags = bit32.bor(flags, FLAG.Z)
    end
    if bit32.band(result, FLAG.Y) ~= 0 then
        flags = bit32.bor(flags, FLAG.Y)
    end
    if bit32.band(result, FLAG.X) ~= 0 then
        flags = bit32.bor(flags, FLAG.X)
    end

    return flags
end

local function arithmeticFlags(a, b, result, carryIn, isSubtraction)
    local flags = flagsFromResult(result)
    local signA = a >= 0x80
    local signB = b >= 0x80
    local signResult = result >= 0x80

    if isSubtraction then
        if (a % 0x10) < ((b % 0x10) + carryIn) then
            flags = bit32.bor(flags, FLAG.H)
        end
        if a < (b + carryIn) then
            flags = bit32.bor(flags, FLAG.C)
        end
        if signA ~= signB and signResult ~= signA then
            flags = bit32.bor(flags, FLAG.PV)
        end
        flags = bit32.bor(flags, FLAG.N)
    else
        if ((a % 0x10) + (b % 0x10) + carryIn) >= 0x10 then
            flags = bit32.bor(flags, FLAG.H)
        end
        if (a + b + carryIn) > 0xFF then
            flags = bit32.bor(flags, FLAG.C)
        end
        if signA == signB and signResult ~= signA then
            flags = bit32.bor(flags, FLAG.PV)
        end
    end

    return flags
end

local function logicalFlags(result, halfCarry)
    local flags = flagsFromResult(result)

    if PARITY[result + 1] then
        flags = bit32.bor(flags, FLAG.PV)
    end
    if halfCarry then
        flags = bit32.bor(flags, FLAG.H)
    end

    return flags
end

local function preserveCarry(flags, previousFlags)
    if bit32.band(previousFlags, FLAG.C) ~= 0 then
        return bit32.bor(flags, FLAG.C)
    end
    return flags
end

function Z80ALU.add8(a, b, carryIn)
    a = assertByte(a, "A")
    b = assertByte(b, "Operand")
    if carryIn == nil then carryIn = 0 end
    carryIn = assertCarry(carryIn)

    local rawResult = a + b + carryIn
    local result = rawResult % 0x100
    return result, arithmeticFlags(a, b, result, carryIn, false)
end

function Z80ALU.sub8(a, b, carryIn)
    a = assertByte(a, "A")
    b = assertByte(b, "Operand")
    if carryIn == nil then carryIn = 0 end
    carryIn = assertCarry(carryIn)

    local rawResult = a - b - carryIn
    local result = rawResult % 0x100
    return result, arithmeticFlags(a, b, result, carryIn, true)
end

function Z80ALU.compare8(a, b)
    a = assertByte(a, "A")
    b = assertByte(b, "Operand")

    local result, flags = Z80ALU.sub8(a, b, 0)

    -- CP keeps A unchanged; undocumented X/Y flags are sourced from
    -- the compared operand rather than the subtraction result.
    flags = bit32.band(flags, bit32.bnot(XY_MASK))
    flags = bit32.bor(flags, bit32.band(b, XY_MASK))
    return result, flags
end

function Z80ALU.and8(a, b)
    a = assertByte(a, "A")
    b = assertByte(b, "Operand")
    local result = bit32.band(a, b)
    return result, logicalFlags(result, true)
end

function Z80ALU.xor8(a, b)
    a = assertByte(a, "A")
    b = assertByte(b, "Operand")
    local result = bit32.bxor(a, b)
    return result, logicalFlags(result, false)
end

function Z80ALU.or8(a, b)
    a = assertByte(a, "A")
    b = assertByte(b, "Operand")
    local result = bit32.bor(a, b)
    return result, logicalFlags(result, false)
end

function Z80ALU.increment8(value, previousFlags)
    value = assertByte(value, "Value")
    if previousFlags == nil then previousFlags = 0 end
    previousFlags = assertByte(previousFlags, "Previous flags")

    local result = (value + 1) % 0x100
    local flags = flagsFromResult(result)

    if (value % 0x10) == 0x0F then
        flags = bit32.bor(flags, FLAG.H)
    end
    if value == 0x7F then
        flags = bit32.bor(flags, FLAG.PV)
    end

    return result, preserveCarry(flags, previousFlags)
end

function Z80ALU.decrement8(value, previousFlags)
    value = assertByte(value, "Value")
    if previousFlags == nil then previousFlags = 0 end
    previousFlags = assertByte(previousFlags, "Previous flags")

    local result = (value - 1) % 0x100
    local flags = bit32.bor(flagsFromResult(result), FLAG.N)

    if (value % 0x10) == 0x00 then
        flags = bit32.bor(flags, FLAG.H)
    end
    if value == 0x80 then
        flags = bit32.bor(flags, FLAG.PV)
    end

    return result, preserveCarry(flags, previousFlags)
end

-- Decimal adjust after packed-BCD addition or subtraction.
-- N is preserved, C follows the documented correction rules, H is
-- recomputed from the before/after bit 4 transition, and P/V is parity.
function Z80ALU.decimalAdjust(value, previousFlags)
    value = assertByte(value, "Accumulator")
    previousFlags = assertByte(previousFlags, "Previous flags")

    local subtract = bit32.band(previousFlags, FLAG.N) ~= 0
    local halfCarry = bit32.band(previousFlags, FLAG.H) ~= 0
    local carry = bit32.band(previousFlags, FLAG.C) ~= 0
    local correction = 0

    if subtract then
        if halfCarry then correction = correction + 0x06 end
        if carry then correction = correction + 0x60 end
    else
        if halfCarry or (value % 0x10) > 0x09 then
            correction = correction + 0x06
        end
        if carry or value > 0x99 then
            correction = correction + 0x60
            carry = true
        end
    end

    local result
    if subtract then
        result = (value - correction) % 0x100
    else
        result = (value + correction) % 0x100
    end

    local flags = flagsFromResult(result)
    if subtract then
        flags = bit32.bor(flags, FLAG.N)
    end
    if bit32.band(value, FLAG.H) ~= bit32.band(result, FLAG.H) then
        flags = bit32.bor(flags, FLAG.H)
    end
    if PARITY[result + 1] then
        flags = bit32.bor(flags, FLAG.PV)
    end
    if carry then
        flags = bit32.bor(flags, FLAG.C)
    end

    return result, flags
end

-- RLCA, RRCA, RLA and RRA share the accumulator's special flag behavior:
-- S/Z/PV are preserved; H/N are cleared; X/Y come from the new A.
function Z80ALU.rotateAccumulator(value, previousFlags, operation)
    value = assertByte(value, "Accumulator")
    previousFlags = assertByte(previousFlags, "Previous flags")
    assert(
        operation == "RLCA" or operation == "RRCA"
            or operation == "RLA" or operation == "RRA",
        "Unknown accumulator rotation: " .. tostring(operation)
    )

    local carryIn = bit32.band(previousFlags, FLAG.C) ~= 0 and 1 or 0
    local carryOut
    local result

    if operation == "RLCA" then
        carryOut = math.floor(value / 0x80)
        result = (value * 2 + carryOut) % 0x100
    elseif operation == "RRCA" then
        carryOut = value % 2
        result = math.floor(value / 2) + (carryOut * 0x80)
    elseif operation == "RLA" then
        carryOut = math.floor(value / 0x80)
        result = (value * 2 + carryIn) % 0x100
    else
        carryOut = value % 2
        result = math.floor(value / 2) + (carryIn * 0x80)
    end

    local flags = bit32.band(previousFlags, bit32.bor(FLAG.S, FLAG.Z, FLAG.PV))
    flags = bit32.bor(flags, bit32.band(result, XY_MASK))
    if carryOut ~= 0 then
        flags = bit32.bor(flags, FLAG.C)
    end

    return result, flags
end

-- CB-prefixed rotate and shift operations. Unlike RLCA/RRCA/RLA/RRA,
-- these operations recalculate S/Z/PV from the result and clear H/N.
function Z80ALU.rotateShift(value, previousFlags, operation)
    value = assertByte(value, "Value")
    previousFlags = assertByte(previousFlags, "Previous flags")
    assert(
        operation == "RLC" or operation == "RRC"
            or operation == "RL" or operation == "RR"
            or operation == "SLA" or operation == "SRA"
            or operation == "SLL" or operation == "SRL",
        "Unknown CB rotate/shift operation: " .. tostring(operation)
    )

    local carryIn = bit32.band(previousFlags, FLAG.C) ~= 0 and 1 or 0
    local carryOut
    local result

    if operation == "RLC" then
        carryOut = math.floor(value / 0x80)
        result = (value * 2 + carryOut) % 0x100
    elseif operation == "RRC" then
        carryOut = value % 2
        result = math.floor(value / 2) + carryOut * 0x80
    elseif operation == "RL" then
        carryOut = math.floor(value / 0x80)
        result = (value * 2 + carryIn) % 0x100
    elseif operation == "RR" then
        carryOut = value % 2
        result = math.floor(value / 2) + carryIn * 0x80
    elseif operation == "SLA" then
        carryOut = math.floor(value / 0x80)
        result = (value * 2) % 0x100
    elseif operation == "SRA" then
        carryOut = value % 2
        result = math.floor(value / 2) + (value >= 0x80 and 0x80 or 0)
    elseif operation == "SLL" then
        carryOut = math.floor(value / 0x80)
        result = (value * 2 + 1) % 0x100
    else -- SRL
        carryOut = value % 2
        result = math.floor(value / 2)
    end

    local flags = flagsFromResult(result)
    if PARITY[result + 1] then
        flags = bit32.bor(flags, FLAG.PV)
    end
    if carryOut ~= 0 then
        flags = bit32.bor(flags, FLAG.C)
    end
    return result, flags
end

-- BIT preserves carry, sets H, clears N, and mirrors Z into P/V.
-- undocumentedSource optionally supplies the source for flag bits X/Y;
-- for BIT (HL), the CPU passes the high byte of its internal MEMPTR/WZ latch.
function Z80ALU.testBit(value, bitIndex, previousFlags, undocumentedSource)
    value = assertByte(value, "Value")
    assert(
        type(bitIndex) == "number" and bitIndex % 1 == 0
            and bitIndex >= 0 and bitIndex <= 7,
        "Bit index must be an integer from 0 to 7"
    )
    previousFlags = assertByte(previousFlags, "Previous flags")
    if undocumentedSource == nil then
        undocumentedSource = value
    end
    undocumentedSource = assertByte(undocumentedSource, "Undocumented flag source")

    local flags = bit32.band(previousFlags, FLAG.C)
    flags = bit32.bor(flags, FLAG.H, bit32.band(undocumentedSource, XY_MASK))
    local mask = bit32.lshift(1, bitIndex)
    local isSet = bit32.band(value, mask) ~= 0

    if not isSet then
        flags = bit32.bor(flags, FLAG.Z, FLAG.PV)
    elseif bitIndex == 7 then
        flags = bit32.bor(flags, FLAG.S)
    end

    return isSet, flags
end

function Z80ALU.resetBit(value, bitIndex)
    value = assertByte(value, "Value")
    assert(
        type(bitIndex) == "number" and bitIndex % 1 == 0
            and bitIndex >= 0 and bitIndex <= 7,
        "Bit index must be an integer from 0 to 7"
    )
    return bit32.band(value, bit32.bnot(bit32.lshift(1, bitIndex)))
end

function Z80ALU.setBit(value, bitIndex)
    value = assertByte(value, "Value")
    assert(
        type(bitIndex) == "number" and bitIndex % 1 == 0
            and bitIndex >= 0 and bitIndex <= 7,
        "Bit index must be an integer from 0 to 7"
    )
    return bit32.bor(value, bit32.lshift(1, bitIndex))
end

return Z80ALU
