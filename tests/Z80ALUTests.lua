-- Exhaustive arithmetic and boundary tests for the Z80 8-bit ALU.
local ALU = require(game:GetService("ReplicatedStorage")
    :WaitForChild("Gearsystem")
    :WaitForChild("Core")
    :WaitForChild("Z80ALU"))

local F = ALU.Flags

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function resultFlags(result)
    local flags = 0
    if result >= 0x80 then flags = bit32.bor(flags, F.S) end
    if result == 0 then flags = bit32.bor(flags, F.Z) end
    if bit32.band(result, F.Y) ~= 0 then flags = bit32.bor(flags, F.Y) end
    if bit32.band(result, F.X) ~= 0 then flags = bit32.bor(flags, F.X) end
    return flags
end

local function referenceAdd(a, b, carry)
    local raw = a + b + carry
    local result = raw % 0x100
    local flags = resultFlags(result)

    if ((a % 0x10) + (b % 0x10) + carry) >= 0x10 then
        flags = bit32.bor(flags, F.H)
    end
    if raw >= 0x100 then
        flags = bit32.bor(flags, F.C)
    end

    local signedA = a >= 0x80
    local signedB = b >= 0x80
    local signedResult = result >= 0x80
    if signedA == signedB and signedResult ~= signedA then
        flags = bit32.bor(flags, F.PV)
    end

    return result, flags
end

local function referenceSub(a, b, carry)
    local raw = a - b - carry
    local result = raw % 0x100
    local flags = bit32.bor(resultFlags(result), F.N)

    if (a % 0x10) < ((b % 0x10) + carry) then
        flags = bit32.bor(flags, F.H)
    end
    if raw < 0 then
        flags = bit32.bor(flags, F.C)
    end

    local signedA = a >= 0x80
    local signedB = b >= 0x80
    local signedResult = result >= 0x80
    if signedA ~= signedB and signedResult ~= signedA then
        flags = bit32.bor(flags, F.PV)
    end

    return result, flags
end

local function evenParity(value)
    local ones = 0
    for bit = 0, 7 do
        if bit32.band(value, bit32.lshift(1, bit)) ~= 0 then
            ones = ones + 1
        end
    end
    return (ones % 2) == 0
end

local function run()
    -- Check every operand pair with both possible carry inputs.
    for a = 0, 0xFF do
        for b = 0, 0xFF do
            for carry = 0, 1 do
                local actualResult, actualFlags = ALU.add8(a, b, carry)
                local expectedResult, expectedFlags = referenceAdd(a, b, carry)
                expectEqual(actualResult, expectedResult, "ADD result")
                expectEqual(actualFlags, expectedFlags, "ADD flags")

                actualResult, actualFlags = ALU.sub8(a, b, carry)
                expectedResult, expectedFlags = referenceSub(a, b, carry)
                expectEqual(actualResult, expectedResult, "SUB result")
                expectEqual(actualFlags, expectedFlags, "SUB flags")
            end

            local cpResult, cpFlags = ALU.compare8(a, b)
            local subResult, subFlags = referenceSub(a, b, 0)
            local expectedCPFlags = bit32.band(subFlags, bit32.bnot(bit32.bor(F.X, F.Y)))
            expectedCPFlags = bit32.bor(expectedCPFlags, bit32.band(b, bit32.bor(F.X, F.Y)))
            expectEqual(cpResult, subResult, "CP result")
            expectEqual(cpFlags, expectedCPFlags, "CP flags")
        end
    end

    -- INC/DEC cover every byte and both prior carry states.
    for value = 0, 0xFF do
        for carry = 0, 1 do
            local previousFlags = carry == 1 and F.C or 0

            local incResult, incFlags = ALU.increment8(value, previousFlags)
            local expectedInc = (value + 1) % 0x100
            local expectedIncFlags = resultFlags(expectedInc)
            if (value % 0x10) == 0x0F then
                expectedIncFlags = bit32.bor(expectedIncFlags, F.H)
            end
            if value == 0x7F then
                expectedIncFlags = bit32.bor(expectedIncFlags, F.PV)
            end
            if carry == 1 then
                expectedIncFlags = bit32.bor(expectedIncFlags, F.C)
            end
            expectEqual(incResult, expectedInc, "INC result")
            expectEqual(incFlags, expectedIncFlags, "INC flags")

            local decResult, decFlags = ALU.decrement8(value, previousFlags)
            local expectedDec = (value - 1) % 0x100
            local expectedDecFlags = bit32.bor(resultFlags(expectedDec), F.N)
            if (value % 0x10) == 0 then
                expectedDecFlags = bit32.bor(expectedDecFlags, F.H)
            end
            if value == 0x80 then
                expectedDecFlags = bit32.bor(expectedDecFlags, F.PV)
            end
            if carry == 1 then
                expectedDecFlags = bit32.bor(expectedDecFlags, F.C)
            end
            expectEqual(decResult, expectedDec, "DEC result")
            expectEqual(decFlags, expectedDecFlags, "DEC flags")
        end
    end

    -- Check even-parity behavior for all possible byte results.
    for value = 0, 0xFF do
        local xorResult, xorFlags = ALU.xor8(value, 0)
        expectEqual(xorResult, value, "XOR identity")
        expectEqual(
            bit32.band(xorFlags, F.PV) ~= 0,
            evenParity(value),
            "XOR parity"
        )
    end

    local result, flags = ALU.and8(0xF0, 0x0F)
    expectEqual(result, 0x00, "AND result")
    expectEqual(flags, bit32.bor(F.Z, F.H, F.PV), "AND flags")

    result, flags = ALU.or8(0x10, 0x08)
    expectEqual(result, 0x18, "OR result")
    expectEqual(flags, bit32.bor(F.X, F.PV), "OR flags")

    -- DAA is checked exhaustively for every accumulator and N/H/C input
    -- combination, using the documented correction decision independently.
    for value = 0, 0xFF do
        for control = 0, 7 do
            local previousFlags = 0
            if bit32.band(control, 0x01) ~= 0 then previousFlags = bit32.bor(previousFlags, F.N) end
            if bit32.band(control, 0x02) ~= 0 then previousFlags = bit32.bor(previousFlags, F.H) end
            if bit32.band(control, 0x04) ~= 0 then previousFlags = bit32.bor(previousFlags, F.C) end

            local subtract = bit32.band(previousFlags, F.N) ~= 0
            local half = bit32.band(previousFlags, F.H) ~= 0
            local carry = bit32.band(previousFlags, F.C) ~= 0
            local correction = 0
            if subtract then
                if half then correction = correction + 0x06 end
                if carry then correction = correction + 0x60 end
            else
                if half or value % 0x10 > 9 then correction = correction + 0x06 end
                if carry or value > 0x99 then
                    correction = correction + 0x60
                    carry = true
                end
            end

            local expected = subtract
                and ((value - correction) % 0x100)
                or ((value + correction) % 0x100)
            local expectedFlags = resultFlags(expected)
            if subtract then expectedFlags = bit32.bor(expectedFlags, F.N) end
            if bit32.band(value, F.H) ~= bit32.band(expected, F.H) then
                expectedFlags = bit32.bor(expectedFlags, F.H)
            end
            if evenParity(expected) then expectedFlags = bit32.bor(expectedFlags, F.PV) end
            if carry then expectedFlags = bit32.bor(expectedFlags, F.C) end

            local actual, actualFlags = ALU.decimalAdjust(value, previousFlags)
            expectEqual(actual, expected, "DAA result")
            expectEqual(actualFlags, expectedFlags, "DAA flags")
        end
    end

    -- All accumulator rotates are checked for every byte and both carry inputs.
    for value = 0, 0xFF do
        for carry = 0, 1 do
            local previousFlags = bit32.bor(F.S, F.Z, F.PV, F.H, F.N)
            if carry == 1 then previousFlags = bit32.bor(previousFlags, F.C) end
            for _, operation in ipairs({ "RLCA", "RRCA", "RLA", "RRA" }) do
                local carryIn = carry
                local carryOut
                local expected
                if operation == "RLCA" then
                    carryOut = math.floor(value / 0x80)
                    expected = (value * 2 + carryOut) % 0x100
                elseif operation == "RRCA" then
                    carryOut = value % 2
                    expected = math.floor(value / 2) + carryOut * 0x80
                elseif operation == "RLA" then
                    carryOut = math.floor(value / 0x80)
                    expected = (value * 2 + carryIn) % 0x100
                else
                    carryOut = value % 2
                    expected = math.floor(value / 2) + carryIn * 0x80
                end

                local expectedFlags = bit32.bor(
                    bit32.band(previousFlags, bit32.bor(F.S, F.Z, F.PV)),
                    bit32.band(expected, bit32.bor(F.X, F.Y))
                )
                if carryOut ~= 0 then expectedFlags = bit32.bor(expectedFlags, F.C) end

                local actual, actualFlags = ALU.rotateAccumulator(value, previousFlags, operation)
                expectEqual(actual, expected, operation .. " result")
                expectEqual(actualFlags, expectedFlags, operation .. " flags")
            end
        end
    end

    return true
end

return { run = run }
