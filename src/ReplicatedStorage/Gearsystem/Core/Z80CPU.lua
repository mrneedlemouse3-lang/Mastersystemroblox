--[[
    Gearsystem Core - Incremental Z80 instruction executor

    This CPU slice supports the base instruction subset, all CB opcodes,
    selected ED arithmetic/memory/interrupt/block families, and an initial
    DD/FD indexed IX/IY subset. Each step executes one complete instruction
    and returns aggregate T-states; it does not interleave individual M-cycles.

    The Q latch models Zilog NMOS SCF/CCF undocumented X/Y behavior. Not
    implemented here: the remaining DD/FD indexed cases, machine-cycle
    callbacks and memory wait states. All 256 ED secondary opcode values are
    decoded for the NMOS profile, including reserved NOPs.
    Unsupported opcodes fail loudly instead of silently acting as NOP.
]]
local Z80CPU = {}
Z80CPU.__index = Z80CPU

local Z80Registers = require(script.Parent:WaitForChild("Z80Registers"))
local Z80ALU = require(script.Parent:WaitForChild("Z80ALU"))

local FLAG = Z80ALU.Flags
local FLAG_XY = bit32.bor(FLAG.X, FLAG.Y)
local BYTE_REGISTERS = { "B", "C", "D", "E", "H", "L", false, "A" }
local PAIR_REGISTERS = { "BC", "DE", "HL", "SP" }
local STACK_PAIRS = { "BC", "DE", "HL", "AF" }
local CB_ROTATIONS = { "RLC", "RRC", "RL", "RR", "SLA", "SRA", "SLL", "SRL" }
local CONDITION_CODES = {
    function(f) return bit32.band(f, FLAG.Z) == 0 end, -- NZ
    function(f) return bit32.band(f, FLAG.Z) ~= 0 end, -- Z
    function(f) return bit32.band(f, FLAG.C) == 0 end, -- NC
    function(f) return bit32.band(f, FLAG.C) ~= 0 end, -- C
    function(f) return bit32.band(f, FLAG.PV) == 0 end, -- PO
    function(f) return bit32.band(f, FLAG.PV) ~= 0 end, -- PE
    function(f) return bit32.band(f, FLAG.S) == 0 end, -- P
    function(f) return bit32.band(f, FLAG.S) ~= 0 end, -- M
}

local function wrap8(value)
    return value % 0x100
end

local function wrap16(value)
    return value % 0x10000
end

-- Z80 MEMPTR after storing A through an address register: the low byte
-- advances, while the high byte is copied from A rather than carrying.
local function accumulatorStoreMEMPTR(address, accumulator)
    return accumulator * 0x100 + ((address + 1) % 0x100)
end

local function hasFlag(flags, flag)
    return bit32.band(flags, flag) ~= 0
end

local function qDerivedUndocumentedFlags(qValue, previousFlags, accumulator)
    -- Zilog NMOS behavior: X/Y = ((Q XOR F) OR A) & $28.
    local value = bit32.bor(bit32.bxor(qValue, previousFlags), accumulator)
    return bit32.band(value, FLAG_XY)
end

local function setFlag(flags, flag, enabled)
    if enabled then
        return bit32.bor(flags, flag)
    end
    return bit32.band(flags, bit32.bnot(flag))
end

local function unsupported(opcode, address)
    error(string.format(
        "Unsupported Z80 opcode 0x%02X at address 0x%04X",
        opcode,
        address
    ), 2)
end

function Z80CPU.new(bus, initialState, ioBus)
    assert(type(bus) == "table", "Z80 CPU requires a memory bus")
    assert(type(bus.read) == "function", "Bus must implement read(address)")
    assert(type(bus.write) == "function", "Bus must implement write(address, value)")
    if ioBus ~= nil then
        assert(type(ioBus) == "table", "I/O bus must be a table")
        assert(type(ioBus.read) == "function", "I/O bus must implement read(address)")
        assert(type(ioBus.write) == "function", "I/O bus must implement write(address, value)")
    end

    local self = setmetatable({}, Z80CPU)
    self.bus = bus
    self.ioBus = ioBus
    self.registers = Z80Registers.new(initialState)
    self.halted = false
    self.totalTStates = 0
    self.pendingNMI = false
    self.pendingINT = nil
    self.intLineAsserted = false
    self.intLineDataBusByte = 0xFF
    self.eiDelay = 0
    self.q = 0
    self.qForCurrentInstruction = 0
    return self
end

function Z80CPU:reset(initialState)
    self.registers:reset(initialState)
    self.halted = false
    self.totalTStates = 0
    self.pendingNMI = false
    self.pendingINT = nil
    self.intLineAsserted = false
    self.intLineDataBusByte = 0xFF
    self.eiDelay = 0
    self.q = 0
    self.qForCurrentInstruction = 0
end

function Z80CPU:requestNMI()
    self.pendingNMI = true
end

function Z80CPU:requestInterrupt(dataBusByte)
    if dataBusByte == nil then
        dataBusByte = 0xFF -- SMS-compatible IM 0 default: RST $38
    end
    assert(type(dataBusByte) == "number" and dataBusByte % 1 == 0
        and dataBusByte >= 0 and dataBusByte <= 0xFF,
        "Interrupt data bus byte must be an integer from 0 to 255")
    self.pendingINT = dataBusByte
end

function Z80CPU:clearInterruptRequest()
    self.pendingINT = nil
end

function Z80CPU:setInterruptLine(asserted, dataBusByte)
    assert(type(asserted) == "boolean", "INT line state must be a boolean")
    if dataBusByte == nil then
        dataBusByte = 0xFF -- SMS VDP drives RST $38 in IM 0
    end
    assert(type(dataBusByte) == "number" and dataBusByte % 1 == 0
        and dataBusByte >= 0 and dataBusByte <= 0xFF,
        "Interrupt data bus byte must be an integer from 0 to 255")
    self.intLineAsserted = asserted
    self.intLineDataBusByte = dataBusByte
end

function Z80CPU:isINTLineAsserted()
    return self.intLineAsserted
end

function Z80CPU:getRegisters()
    return self.registers
end

function Z80CPU:getTotalTStates()
    return self.totalTStates
end

function Z80CPU:getQ()
    return self.q
end

function Z80CPU:isHalted()
    return self.halted
end

function Z80CPU:_readByteRegister(code)
    local name = BYTE_REGISTERS[code + 1]
    if name == false then
        return self.bus:read(self.registers:get16("HL"))
    end
    return self.registers:get8(name)
end

function Z80CPU:_writeByteRegister(code, value)
    local name = BYTE_REGISTERS[code + 1]
    if name == false then
        self.bus:write(self.registers:get16("HL"), value)
        return
    end
    self.registers:set8(name, value)
end

function Z80CPU:_fetchByte()
    local pc = self.registers:get16("PC")
    local value = self.bus:read(pc)
    self.registers:set16("PC", wrap16(pc + 1))
    return value
end

function Z80CPU:_fetchOpcode()
    local opcodeAddress = self.registers:get16("PC")
    local opcode = self:_fetchByte()
    self.registers:incrementRefreshRegister()
    return opcode, opcodeAddress
end

function Z80CPU:_fetchWord()
    local low = self:_fetchByte()
    local high = self:_fetchByte()
    return (high * 0x100) + low
end

function Z80CPU:_readWord(address)
    local low = self.bus:read(address)
    local high = self.bus:read(wrap16(address + 1))
    return (high * 0x100) + low
end

function Z80CPU:_writeWord(address, value)
    self.bus:write(address, value % 0x100)
    self.bus:write(wrap16(address + 1), math.floor(value / 0x100))
end

function Z80CPU:_readIO(address)
    assert(self.ioBus ~= nil, "Z80 I/O instruction requires an I/O port bus")
    return self.ioBus:read(wrap16(address))
end

function Z80CPU:_writeIO(address, value)
    assert(self.ioBus ~= nil, "Z80 I/O instruction requires an I/O port bus")
    return self.ioBus:write(wrap16(address), wrap8(value))
end

local function flagsForInput(value, oldFlags)
    local flags = bit32.band(oldFlags, FLAG.C)
    if value == 0 then
        flags = bit32.bor(flags, FLAG.Z)
    end
    if value >= 0x80 then
        flags = bit32.bor(flags, FLAG.S)
    end
    flags = bit32.bor(flags, bit32.band(value, bit32.bor(FLAG.X, FLAG.Y)))

    local bitCount = 0
    local remaining = value
    while remaining > 0 do
        bitCount = bitCount + (remaining % 2)
        remaining = math.floor(remaining / 2)
    end
    if bitCount % 2 == 0 then
        flags = bit32.bor(flags, FLAG.PV)
    end
    return flags
end

function Z80CPU:_pushWord(value)
    local sp = wrap16(self.registers:get16("SP") - 1)
    self.registers:set16("SP", sp)
    self.bus:write(sp, math.floor(value / 0x100))

    sp = wrap16(sp - 1)
    self.registers:set16("SP", sp)
    self.bus:write(sp, value % 0x100)
end

function Z80CPU:_popWord()
    local sp = self.registers:get16("SP")
    local low = self.bus:read(sp)
    sp = wrap16(sp + 1)
    self.registers:set16("SP", sp)

    local high = self.bus:read(sp)
    sp = wrap16(sp + 1)
    self.registers:set16("SP", sp)

    return (high * 0x100) + low
end

function Z80CPU:_condition(code)
    local flags = self.registers:get8("F")
    return CONDITION_CODES[code + 1](flags)
end

function Z80CPU:_applyALU(group, operand)
    local registers = self.registers
    local accumulator = registers:get8("A")
    local oldFlags = registers:get8("F")
    local result
    local flags

    if group == 0 then
        result, flags = Z80ALU.add8(accumulator, operand, 0)
    elseif group == 1 then
        result, flags = Z80ALU.add8(accumulator, operand, hasFlag(oldFlags, FLAG.C) and 1 or 0)
    elseif group == 2 then
        result, flags = Z80ALU.sub8(accumulator, operand, 0)
    elseif group == 3 then
        result, flags = Z80ALU.sub8(accumulator, operand, hasFlag(oldFlags, FLAG.C) and 1 or 0)
    elseif group == 4 then
        result, flags = Z80ALU.and8(accumulator, operand)
    elseif group == 5 then
        result, flags = Z80ALU.xor8(accumulator, operand)
    elseif group == 6 then
        result, flags = Z80ALU.or8(accumulator, operand)
    else
        result, flags = Z80ALU.compare8(accumulator, operand)
    end

    registers:set8("F", flags)
    if group ~= 7 then
        registers:set8("A", result)
    end
end

function Z80CPU:_addHL(operand, destinationPair)
    local registers = self.registers
    destinationPair = destinationPair or "HL"
    local hl = registers:get16(destinationPair)
    local raw = hl + operand
    local result = wrap16(raw)
    local oldFlags = registers:get8("F")
    local flags = bit32.band(oldFlags, bit32.bor(FLAG.S, FLAG.Z, FLAG.PV))

    if ((hl % 0x1000) + (operand % 0x1000)) >= 0x1000 then
        flags = bit32.bor(flags, FLAG.H)
    end
    if raw > 0xFFFF then
        flags = bit32.bor(flags, FLAG.C)
    end

    local high = math.floor(result / 0x100)
    if hasFlag(high, 0x08) then flags = bit32.bor(flags, FLAG.X) end
    if hasFlag(high, 0x20) then flags = bit32.bor(flags, FLAG.Y) end

    registers:set16(destinationPair, result)
    registers:set8("F", flags)
    registers:set16("WZ", wrap16(hl + 1))
end

function Z80CPU:_relativeJump(displacement)
    if displacement >= 0x80 then
        displacement = displacement - 0x100
    end
    local destination = wrap16(self.registers:get16("PC") + displacement)
    self.registers:set16("PC", destination)
    self.registers:set16("WZ", destination)
end

function Z80CPU:_executeCB()
    local cbOpcode = self:_fetchOpcode()
    local group = math.floor(cbOpcode / 0x40)
    local operation = math.floor(cbOpcode / 8) % 8
    local registerCode = cbOpcode % 8
    local isMemory = registerCode == 6
    local address = isMemory and self.registers:get16("HL") or nil
    local value = self:_readByteRegister(registerCode)
    local registers = self.registers

    if group == 0 then
        local result, flags = Z80ALU.rotateShift(
            value,
            registers:get8("F"),
            CB_ROTATIONS[operation + 1]
        )
        self:_writeByteRegister(registerCode, result)
        registers:set8("F", flags)
        return isMemory and 15 or 8
    elseif group == 1 then
        -- BIT (HL) copies X/Y from MEMPTR bits 11 and 13, not from HL.
        -- Indexed BIT has already loaded MEMPTR with IX/IY plus displacement.
        -- Register BIT instructions source X/Y from the tested register.
        local undocumentedSource = isMemory
            and math.floor(registers:get16("WZ") / 0x100)
            or value
        local _, flags = Z80ALU.testBit(
            value,
            operation,
            registers:get8("F"),
            undocumentedSource
        )
        registers:set8("F", flags)
        return isMemory and 12 or 8
    elseif group == 2 then
        self:_writeByteRegister(registerCode, Z80ALU.resetBit(value, operation))
        return isMemory and 15 or 8
    end

    self:_writeByteRegister(registerCode, Z80ALU.setBit(value, operation))
    return isMemory and 15 or 8
end

function Z80CPU:_adcSbcHL(operand, subtract)
    local oldHL = self.registers:get16("HL")
    local carryIn = hasFlag(self.registers:get8("F"), FLAG.C) and 1 or 0
    local raw
    local result
    local flags = 0

    if subtract then
        raw = oldHL - operand - carryIn
        result = wrap16(raw)
        flags = FLAG.N
        if (oldHL % 0x1000) < ((operand % 0x1000) + carryIn) then
            flags = bit32.bor(flags, FLAG.H)
        end
        if oldHL < (operand + carryIn) then
            flags = bit32.bor(flags, FLAG.C)
        end
        local signLeft = oldHL >= 0x8000
        local signRight = operand >= 0x8000
        local signResult = result >= 0x8000
        if signLeft ~= signRight and signResult ~= signLeft then
            flags = bit32.bor(flags, FLAG.PV)
        end
    else
        raw = oldHL + operand + carryIn
        result = wrap16(raw)
        if ((oldHL % 0x1000) + (operand % 0x1000) + carryIn) >= 0x1000 then
            flags = bit32.bor(flags, FLAG.H)
        end
        if raw > 0xFFFF then
            flags = bit32.bor(flags, FLAG.C)
        end
        local signLeft = oldHL >= 0x8000
        local signRight = operand >= 0x8000
        local signResult = result >= 0x8000
        if signLeft == signRight and signResult ~= signLeft then
            flags = bit32.bor(flags, FLAG.PV)
        end
    end

    if result == 0 then
        flags = bit32.bor(flags, FLAG.Z)
    end
    if result >= 0x8000 then
        flags = bit32.bor(flags, FLAG.S)
    end
    local high = math.floor(result / 0x100)
    flags = bit32.bor(flags, bit32.band(high, bit32.bor(FLAG.X, FLAG.Y)))

    self.registers:set16("HL", result)
    self.registers:set8("F", flags)
    self.registers:set16("WZ", wrap16(oldHL + 1))
end

function Z80CPU:_executeEDBlock(extendedOpcode)
    local registers = self.registers
    local operation = extendedOpcode % 8
    local direction = extendedOpcode % 0x10 >= 8 and -1 or 1
    local repeating = extendedOpcode >= 0xB0

    if operation == 0 then -- LDI/LDD/LDIR/LDDR
        local source = registers:get16("HL")
        local destination = registers:get16("DE")
        local value = self.bus:read(source)
        self.bus:write(destination, value)

        source = wrap16(source + direction)
        destination = wrap16(destination + direction)
        local count = wrap16(registers:get16("BC") - 1)
        registers:set16("HL", source)
        registers:set16("DE", destination)
        registers:set16("BC", count)

        local sum = registers:get8("A") + value
        local flags = bit32.band(registers:get8("F"),
            bit32.bor(FLAG.S, FLAG.Z, FLAG.C))
        if count ~= 0 then
            flags = bit32.bor(flags, FLAG.PV)
        end
        if bit32.band(sum, 0x08) ~= 0 then
            flags = bit32.bor(flags, FLAG.X)
        end
        if bit32.band(sum, 0x02) ~= 0 then
            flags = bit32.bor(flags, FLAG.Y)
        end
        registers:set8("F", flags)

        if repeating and count ~= 0 then
            local pc = wrap16(registers:get16("PC") - 2)
            registers:set16("PC", pc)
            -- A repeating LDIR/LDDR iteration exposes the restart address
            -- through MEMPTR. The terminating iteration leaves it unchanged.
            registers:set16("WZ", wrap16(pc + 1))
            return 21
        end
        return 16
    elseif operation == 1 then -- CPI/CPD/CPIR/CPDR
        local address = registers:get16("HL")
        local value = self.bus:read(address)
        local result, arithmeticFlags = Z80ALU.sub8(
            registers:get8("A"), value, 0
        )
        local oldFlags = registers:get8("F")
        local count = wrap16(registers:get16("BC") - 1)
        registers:set16("HL", wrap16(address + direction))
        registers:set16("BC", count)

        local flags = bit32.band(arithmeticFlags,
            bit32.bor(FLAG.S, FLAG.Z, FLAG.H, FLAG.N))
        flags = bit32.bor(flags, bit32.band(oldFlags, FLAG.C))
        if count ~= 0 then
            flags = bit32.bor(flags, FLAG.PV)
        end

        -- The undocumented X/Y flags use A - value - halfBorrow, with
        -- bit 1 of that intermediate mapped to flag Y.
        local adjusted = wrap8(result - (hasFlag(arithmeticFlags, FLAG.H) and 1 or 0))
        if bit32.band(adjusted, 0x08) ~= 0 then
            flags = bit32.bor(flags, FLAG.X)
        end
        if bit32.band(adjusted, 0x02) ~= 0 then
            flags = bit32.bor(flags, FLAG.Y)
        end
        registers:set8("F", flags)
        registers:set16("WZ", wrap16(registers:get16("WZ") + direction))

        if repeating and count ~= 0 and result ~= 0 then
            local pc = wrap16(registers:get16("PC") - 2)
            registers:set16("PC", pc)
            registers:set16("WZ", wrap16(pc + 1))
            return 21
        end
        return 16
    end

    -- Block I/O input and output use different B values on the high port byte:
    -- INI/IND sample with original B; OUTI/OUTD output after decrementing B.
    local oldBC = registers:get16("BC")
    local oldB = math.floor(oldBC / 0x100)
    local portLow = oldBC % 0x100
    local oldHL = registers:get16("HL")
    local newB = wrap8(oldB - 1)
    local value
    local portAddress
    local input = operation == 2

    if input then
        -- The Z80 presents the original BC value on the I/O address bus;
        -- B is decremented only after the byte has been sampled.
        portAddress = oldBC
        value = self:_readIO(portAddress)
        self.bus:write(oldHL, value)
    else
        -- OUTI/OUTD decrement B after reading (HL), then drive the decremented
        -- B on A8-A15 while C remains on A0-A7.
        portAddress = newB * 0x100 + portLow
        value = self.bus:read(oldHL)
        self:_writeIO(portAddress, value)
    end

    local newHL = wrap16(oldHL + direction)
    registers:set16("HL", newHL)
    registers:set8("B", newB)

    local addend
    if input then
        addend = (portLow + direction) % 0x100
    else
        addend = newHL % 0x100
    end
    local sum = value + addend
    local flags = bit32.band(newB, bit32.bor(FLAG.S, FLAG.X, FLAG.Y))
    if newB == 0 then
        flags = bit32.bor(flags, FLAG.Z)
    end
    if value >= 0x80 then
        flags = bit32.bor(flags, FLAG.N)
    end
    if sum > 0xFF then
        flags = bit32.bor(flags, FLAG.H, FLAG.C)
    end

    local parityValue = bit32.bxor(bit32.band(sum, 0x07), newB)
    local bitCount = 0
    for bit = 0, 7 do
        if bit32.band(parityValue, bit32.lshift(1, bit)) ~= 0 then
            bitCount = bitCount + 1
        end
    end
    if bitCount % 2 == 0 then
        flags = bit32.bor(flags, FLAG.PV)
    end
    registers:set8("F", flags)

    local newBC = newB * 0x100 + portLow
    if input then
        -- INI/IND MEMPTR is the original BC +/- 1.
        registers:set16("WZ", wrap16(oldBC + direction))
    else
        -- OUTI/OUTD MEMPTR is the decremented BC +/- 1.
        registers:set16("WZ", wrap16(newBC + direction))
    end

    if repeating and newB ~= 0 then
        local pc = wrap16(registers:get16("PC") - 2)
        registers:set16("PC", pc)
        -- The repeating block-I/O forms retain the per-iteration
        -- INI/IND/OUTI/OUTD MEMPTR rule, not the PC-relative repeat rule.
        return 21
    end
    return 16
end

function Z80CPU:_executeED(prefixAddress)
    local extendedOpcode = self:_fetchOpcode()
    local registers = self.registers

    -- Sixteen-bit arithmetic: SBC HL,rr and ADC HL,rr.
    if extendedOpcode >= 0x42 and extendedOpcode <= 0x7A
        and (extendedOpcode % 0x10 == 0x02
            or extendedOpcode % 0x10 == 0x0A) then
        local pairIndex = math.floor(extendedOpcode / 0x10) - 4
        local subtract = extendedOpcode % 0x10 == 0x02
        self:_adcSbcHL(registers:get16(PAIR_REGISTERS[pairIndex + 1]), subtract)
        return 15
    end

    -- LD (nn),rr and LD rr,(nn), with little-endian memory ordering.
    if extendedOpcode >= 0x43 and extendedOpcode <= 0x7B
        and (extendedOpcode % 0x10 == 0x03
            or extendedOpcode % 0x10 == 0x0B) then
        local pairIndex = math.floor(extendedOpcode / 0x10) - 4
        local pairName = PAIR_REGISTERS[pairIndex + 1]
        local address = self:_fetchWord()
        if extendedOpcode % 0x10 == 0x03 then
            self:_writeWord(address, registers:get16(pairName))
        else
            registers:set16(pairName, self:_readWord(address))
        end
        registers:set16("WZ", wrap16(address + 1))
        return 20
    end

    -- NEG and its documented opcode aliases.
    if extendedOpcode >= 0x44 and extendedOpcode <= 0x7C
        and extendedOpcode % 8 == 4 then
        local result, flags = Z80ALU.sub8(0, registers:get8("A"), 0)
        registers:set8("A", result)
        registers:set8("F", flags)
        return 8
    end

    -- RETN aliases and RETI. Both restore IFF1 from IFF2; daisy-chain
    -- notification is not modeled because no interrupt daisy chain exists.
    if extendedOpcode >= 0x45 and extendedOpcode <= 0x7D
        and extendedOpcode % 8 == 5 then
        local destination = self:_popWord()
        registers:set16("PC", destination)
        registers:set16("WZ", destination)
        registers:setInterruptFlipFlops(registers.IFF2, registers.IFF2)
        return 14
    end

    -- Transfer accumulator to/from the interrupt and refresh registers.
    if extendedOpcode == 0x47 then
        registers:set8("I", registers:get8("A"))
        return 9
    elseif extendedOpcode == 0x4F then
        registers:set8("R", registers:get8("A"))
        return 9
    elseif extendedOpcode == 0x57 or extendedOpcode == 0x5F then
        local value = extendedOpcode == 0x57
            and registers:get8("I") or registers:get8("R")
        registers:set8("A", value)
        local flags = bit32.band(value,
            bit32.bor(FLAG.S, FLAG.X, FLAG.Y))
        if value == 0 then
            flags = bit32.bor(flags, FLAG.Z)
        end
        if registers.IFF2 then
            flags = bit32.bor(flags, FLAG.PV)
        end
        if hasFlag(registers:get8("F"), FLAG.C) then
            flags = bit32.bor(flags, FLAG.C)
        end
        registers:set8("F", flags)
        return 9
    end

    -- RRD/RLD exchange decimal nibbles between A and (HL).
    if extendedOpcode == 0x67 or extendedOpcode == 0x6F then
        local address = registers:get16("HL")
        local accumulator = registers:get8("A")
        local memoryValue = self.bus:read(address)
        local newAccumulator
        local newMemory
        if extendedOpcode == 0x67 then -- RRD
            newAccumulator = bit32.bor(
                bit32.band(accumulator, 0xF0),
                bit32.band(memoryValue, 0x0F)
            )
            newMemory = bit32.bor(
                bit32.lshift(bit32.band(accumulator, 0x0F), 4),
                bit32.rshift(memoryValue, 4)
            )
        else -- RLD
            newAccumulator = bit32.bor(
                bit32.band(accumulator, 0xF0),
                bit32.rshift(memoryValue, 4)
            )
            newMemory = bit32.bor(
                bit32.lshift(bit32.band(memoryValue, 0x0F), 4),
                bit32.band(accumulator, 0x0F)
            )
        end
        self.bus:write(address, newMemory)
        registers:set8("A", newAccumulator)
        local flags = bit32.band(newAccumulator,
            bit32.bor(FLAG.S, FLAG.X, FLAG.Y))
        if newAccumulator == 0 then
            flags = bit32.bor(flags, FLAG.Z)
        end
        if hasFlag(registers:get8("F"), FLAG.C) then
            flags = bit32.bor(flags, FLAG.C)
        end
        -- P/V is even parity of A for these decimal rotate operations.
        local bitCount = 0
        for bit = 0, 7 do
            if bit32.band(newAccumulator, bit32.lshift(1, bit)) ~= 0 then
                bitCount = bitCount + 1
            end
        end
        if bitCount % 2 == 0 then
            flags = bit32.bor(flags, FLAG.PV)
        end
        registers:set8("F", flags)
        registers:set16("WZ", wrap16(address + 1))
        return 18
    end

    -- Block transfer, compare and block I/O families (A0-A3, A8-AB,
    -- B0-B3, B8-BB). Repeat forms rewind PC by two bytes per iteration.
    if extendedOpcode >= 0xA0 and extendedOpcode <= 0xBB
        and extendedOpcode % 8 <= 3 then
        return self:_executeEDBlock(extendedOpcode)
    end

    -- These two unused ED encodings are documented NOP aliases.
    if extendedOpcode == 0x77 or extendedOpcode == 0x7F then
        return 8
    end

    -- IN r,(C), including the undocumented IN (C) flag-only form.
    if extendedOpcode >= 0x40 and extendedOpcode <= 0x78
        and extendedOpcode % 8 == 0 then
        local registerCode = math.floor((extendedOpcode - 0x40) / 8)
        local portAddress = registers:get16("BC")
        local value = self:_readIO(portAddress)
        if registerCode ~= 6 then
            registers:set8(BYTE_REGISTERS[registerCode + 1], value)
        end
        registers:set8("F", flagsForInput(value, registers:get8("F")))
        registers:set16("WZ", wrap16(portAddress + 1))
        return 12
    end

    -- OUT (C),r; the r=6 encoding is OUT (C),0 on the NMOS Z80.
    if extendedOpcode >= 0x41 and extendedOpcode <= 0x79
        and extendedOpcode % 8 == 1 then
        local registerCode = math.floor((extendedOpcode - 0x41) / 8)
        local value = registerCode == 6 and 0
            or registers:get8(BYTE_REGISTERS[registerCode + 1])
        local portAddress = registers:get16("BC")
        self:_writeIO(portAddress, value)
        registers:set16("WZ", wrap16(portAddress + 1))
        return 12
    end

    -- IM 0/1/2, including common undocumented aliases for IM 0.
    if extendedOpcode == 0x46 or extendedOpcode == 0x4E
        or extendedOpcode == 0x66 or extendedOpcode == 0x6E then
        registers:setInterruptMode(0)
        return 8
    elseif extendedOpcode == 0x56 or extendedOpcode == 0x76 then
        registers:setInterruptMode(1)
        return 8
    elseif extendedOpcode == 0x5E or extendedOpcode == 0x7E then
        registers:setInterruptMode(2)
        return 8
    end

    -- All other ED encodings are undocumented two-byte NOPs on the NMOS
    -- Z80, including the unused block-opcode slots. The documented/duplicate
    -- ED instructions above are decoded before reaching this fallback.
    return 8
end

function Z80CPU:_executeIndexCB(indexName)
    local registers = self.registers
    local displacement = self:_fetchByte()
    if displacement >= 0x80 then
        displacement = displacement - 0x100
    end
    local address = wrap16(registers:get16(indexName) + displacement)
    local cbOpcode = self:_fetchByte() -- final DDCB/FDCB opcode is not an M1 fetch
    local group = math.floor(cbOpcode / 0x40)
    local operation = math.floor(cbOpcode / 8) % 8
    local registerCode = cbOpcode % 8
    local value = self.bus:read(address)
    registers:set16("WZ", address)

    if group == 0 then
        local result, flags = Z80ALU.rotateShift(
            value, registers:get8("F"), CB_ROTATIONS[operation + 1]
        )
        self.bus:write(address, result)
        if registerCode ~= 6 then
            registers:set8(BYTE_REGISTERS[registerCode + 1], result)
        end
        registers:set8("F", flags)
    elseif group == 1 then
        local _, flags = Z80ALU.testBit(
            value,
            operation,
            registers:get8("F"),
            math.floor(address / 0x100)
        )
        registers:set8("F", flags)
    elseif group == 2 then
        local result = Z80ALU.resetBit(value, operation)
        self.bus:write(address, result)
        if registerCode ~= 6 then
            registers:set8(BYTE_REGISTERS[registerCode + 1], result)
        end
    else
        local result = Z80ALU.setBit(value, operation)
        self.bus:write(address, result)
        if registerCode ~= 6 then
            registers:set8(BYTE_REGISTERS[registerCode + 1], result)
        end
    end

    return group == 1 and 20 or 23
end

function Z80CPU:_executeIndex(indexName, prefixAddress)
    local opcode, opcodeAddress = self:_fetchOpcode()
    local registers = self.registers

    -- The most recent DD/FD prefix selects IX/IY when prefixes are repeated.
    if opcode == 0xDD then
        return self:_executeIndex("IX", prefixAddress) + 4
    elseif opcode == 0xFD then
        return self:_executeIndex("IY", prefixAddress) + 4
    elseif opcode == 0xED then
        -- DD/FD is ignored before ED, but its M1 cycle still costs four T.
        return self:_executeED(opcodeAddress) + 4
    elseif opcode == 0xCB then
        return self:_executeIndexCB(indexName)
    end

    local highName = indexName .. "H"
    local lowName = indexName .. "L"

    local function registerName(code, memoryTransfer)
        if code == 6 then
            return false
        elseif code == 4 then
            return memoryTransfer and "H" or highName
        elseif code == 5 then
            return memoryTransfer and "L" or lowName
        end
        return BYTE_REGISTERS[code + 1]
    end

    local function readRegister(code, memoryAddress, memoryTransfer)
        if code == 6 then
            return self.bus:read(memoryAddress)
        end
        return registers:get8(registerName(code, memoryTransfer))
    end

    local function writeRegister(code, value, memoryAddress, memoryTransfer)
        if code == 6 then
            self.bus:write(memoryAddress, value)
        else
            registers:set8(registerName(code, memoryTransfer), value)
        end
    end

    local function indexedAddress()
        local displacement = self:_fetchByte()
        if displacement >= 0x80 then
            displacement = displacement - 0x100
        end
        local address = wrap16(registers:get16(indexName) + displacement)
        registers:set16("WZ", address)
        return address
    end

    local function indexPairName(pairIndex)
        return pairIndex == 2 and indexName or PAIR_REGISTERS[pairIndex + 1]
    end

    -- LD IX/IY,nn; INC/DEC IX/IY; ADD IX/IY,rr.
    if opcode == 0x21 then
        registers:set16(indexName, self:_fetchWord())
        return 14
    elseif opcode == 0x23 or opcode == 0x2B then
        local delta = opcode == 0x23 and 1 or -1
        registers:set16(indexName, wrap16(registers:get16(indexName) + delta))
        return 10
    elseif opcode <= 0x39 and opcode % 0x10 == 0x09 then
        local pairIndex = math.floor(opcode / 0x10)
        self:_addHL(registers:get16(indexPairName(pairIndex)), indexName)
        return 15
    end

    -- LD (nn),IX/IY and LD IX/IY,(nn).
    if opcode == 0x22 then
        local address = self:_fetchWord()
        self:_writeWord(address, registers:get16(indexName))
        registers:set16("WZ", wrap16(address + 1))
        return 20
    elseif opcode == 0x2A then
        local address = self:_fetchWord()
        registers:set16(indexName, self:_readWord(address))
        registers:set16("WZ", wrap16(address + 1))
        return 20
    end

    -- Indexed stack and control-flow forms.
    if opcode == 0xE1 then
        registers:set16(indexName, self:_popWord())
        return 14
    elseif opcode == 0xE5 then
        self:_pushWord(registers:get16(indexName))
        return 15
    elseif opcode == 0xE3 then
        local stackAddress = registers:get16("SP")
        local oldIndex = registers:get16(indexName)
        local replacement = self:_readWord(stackAddress)
        self:_writeWord(stackAddress, oldIndex)
        registers:set16(indexName, replacement)
        registers:set16("WZ", replacement)
        return 23
    elseif opcode == 0xE9 then
        local address = registers:get16(indexName)
        registers:set16("PC", address)
        -- JP (IX/IY) does not modify NMOS Z80 MEMPTR.
        return 8
    elseif opcode == 0xF9 then
        registers:set16("SP", registers:get16(indexName))
        return 10
    end

    -- LD r,r' / HALT with index high/low substitution. When (IX+d) or
    -- (IY+d) participates, H and L in the other operand remain ordinary H/L.
    if opcode >= 0x40 and opcode <= 0x7F then
        if opcode == 0x76 then
            self.halted = true
            return 8
        end
        local destination = math.floor(opcode / 8) % 8
        local source = opcode % 8
        local memoryTransfer = destination == 6 or source == 6
        local address = memoryTransfer and indexedAddress() or nil
        local value = readRegister(source, address, memoryTransfer)
        writeRegister(destination, value, address, memoryTransfer)
        return memoryTransfer and 19 or 8
    end

    -- ALU A,r, including (IX+d)/(IY+d).
    if opcode >= 0x80 and opcode <= 0xBF then
        local source = opcode % 8
        if source == 6 then
            local address = indexedAddress()
            self:_applyALU(math.floor((opcode - 0x80) / 8), self.bus:read(address))
            return 19
        end
        self:_applyALU(
            math.floor((opcode - 0x80) / 8),
            readRegister(source, nil, false)
        )
        return 8
    end

    -- LD r,n and LD (IX+d),n. The displacement byte precedes the immediate.
    if opcode >= 0x06 and opcode <= 0x3E and opcode % 8 == 6 then
        local destination = math.floor(opcode / 8) % 8
        if destination == 6 then
            local address = indexedAddress()
            local value = self:_fetchByte()
            self.bus:write(address, value)
            return 19
        end
        local value = self:_fetchByte()
        registers:set8(registerName(destination, false), value)
        return 11
    end

    -- INC/DEC byte registers and (IX+d)/(IY+d).
    if opcode >= 0x04 and opcode <= 0x3D
        and (opcode % 8 == 4 or opcode % 8 == 5) then
        local destination = math.floor(opcode / 8) % 8
        local increment = opcode % 8 == 4
        if destination == 6 then
            local address = indexedAddress()
            local oldValue = self.bus:read(address)
            local result, flags
            if increment then
                result, flags = Z80ALU.increment8(oldValue, registers:get8("F"))
            else
                result, flags = Z80ALU.decrement8(oldValue, registers:get8("F"))
            end
            self.bus:write(address, result)
            registers:set8("F", flags)
            return 23
        end
        local name = registerName(destination, false)
        local oldValue = registers:get8(name)
        local result, flags
        if increment then
            result, flags = Z80ALU.increment8(oldValue, registers:get8("F"))
        else
            result, flags = Z80ALU.decrement8(oldValue, registers:get8("F"))
        end
        registers:set8(name, result)
        registers:set8("F", flags)
        return 8
    end

    -- All other base instructions ignore DD/FD but still consume its M1 cycle.
    -- Any HL-sensitive base forms are handled above to avoid silently operating
    -- on HL where IX/IY should be selected.
    return self:_execute(opcode, opcodeAddress) + 4
end

function Z80CPU:_execute(opcode, opcodeAddress)
    local registers = self.registers

    -- Z80 extended instruction groups.
    if opcode == 0xCB then
        return self:_executeCB()
    elseif opcode == 0xED then
        return self:_executeED(opcodeAddress)
    elseif opcode == 0xDD then
        return self:_executeIndex("IX", opcodeAddress)
    elseif opcode == 0xFD then
        return self:_executeIndex("IY", opcodeAddress)
    end

    -- NOP
    if opcode == 0x00 then
        return 4
    end

    -- HALT (subsequent step() calls model repeated 4-T-state refresh cycles).
    if opcode == 0x76 then
        self.halted = true
        return 4
    end

    -- LD r,r' (including (HL)), excluding the HALT encoding above.
    if opcode >= 0x40 and opcode <= 0x7F then
        local destination = math.floor(opcode / 8) % 8
        local source = opcode % 8
        self:_writeByteRegister(destination, self:_readByteRegister(source))
        return (destination == 6 or source == 6) and 7 or 4
    end

    -- ALU A,r (ADD, ADC, SUB, SBC, AND, XOR, OR, CP).
    if opcode >= 0x80 and opcode <= 0xBF then
        local group = math.floor((opcode - 0x80) / 8)
        local source = opcode % 8
        self:_applyALU(group, self:_readByteRegister(source))
        return source == 6 and 7 or 4
    end

    -- LD r,n.
    if opcode >= 0x06 and opcode <= 0x3E and opcode % 8 == 6 then
        local destination = math.floor(opcode / 8) % 8
        local value = self:_fetchByte()
        self:_writeByteRegister(destination, value)
        return destination == 6 and 10 or 7
    end

    -- INC r.
    if opcode >= 0x04 and opcode <= 0x3C and opcode % 8 == 4 then
        local destination = math.floor(opcode / 8) % 8
        local oldValue = self:_readByteRegister(destination)
        local result, flags = Z80ALU.increment8(oldValue, registers:get8("F"))
        self:_writeByteRegister(destination, result)
        registers:set8("F", flags)
        return destination == 6 and 11 or 4
    end

    -- DEC r.
    if opcode >= 0x05 and opcode <= 0x3D and opcode % 8 == 5 then
        local destination = math.floor(opcode / 8) % 8
        local oldValue = self:_readByteRegister(destination)
        local result, flags = Z80ALU.decrement8(oldValue, registers:get8("F"))
        self:_writeByteRegister(destination, result)
        registers:set8("F", flags)
        return destination == 6 and 11 or 4
    end

    -- LD rr,nn.
    if opcode <= 0x31 and opcode % 0x10 == 0x01 then
        local pairIndex = math.floor(opcode / 0x10)
        registers:set16(PAIR_REGISTERS[pairIndex + 1], self:_fetchWord())
        return 10
    end

    -- INC rr / DEC rr.
    if opcode <= 0x3B and (opcode % 0x10 == 0x03 or opcode % 0x10 == 0x0B) then
        local pairIndex = math.floor(opcode / 0x10)
        local pairName = PAIR_REGISTERS[pairIndex + 1]
        local delta = opcode % 0x10 == 0x03 and 1 or -1
        registers:set16(pairName, wrap16(registers:get16(pairName) + delta))
        return 6
    end

    -- ADD HL,rr.
    if opcode <= 0x39 and opcode % 0x10 == 0x09 then
        local pairIndex = math.floor(opcode / 0x10)
        self:_addHL(registers:get16(PAIR_REGISTERS[pairIndex + 1]))
        return 11
    end

    -- LD (BC/DE),A and LD A,(BC/DE).
    if opcode == 0x02 or opcode == 0x12 then
        local address = registers:get16(opcode == 0x02 and "BC" or "DE")
        local accumulator = registers:get8("A")
        self.bus:write(address, accumulator)
        registers:set16("WZ", accumulatorStoreMEMPTR(address, accumulator))
        return 7
    elseif opcode == 0x0A or opcode == 0x1A then
        local address = registers:get16(opcode == 0x0A and "BC" or "DE")
        registers:set8("A", self.bus:read(address))
        registers:set16("WZ", wrap16(address + 1))
        return 7
    end

    -- LD (nn),HL / LD HL,(nn).
    if opcode == 0x22 then
        local address = self:_fetchWord()
        self:_writeWord(address, registers:get16("HL"))
        registers:set16("WZ", wrap16(address + 1))
        return 16
    elseif opcode == 0x2A then
        local address = self:_fetchWord()
        registers:set16("HL", self:_readWord(address))
        registers:set16("WZ", wrap16(address + 1))
        return 16
    end

    -- LD (nn),A / LD A,(nn).
    if opcode == 0x32 then
        local address = self:_fetchWord()
        local accumulator = registers:get8("A")
        self.bus:write(address, accumulator)
        registers:set16("WZ", accumulatorStoreMEMPTR(address, accumulator))
        return 13
    elseif opcode == 0x3A then
        local address = self:_fetchWord()
        registers:set8("A", self.bus:read(address))
        registers:set16("WZ", wrap16(address + 1))
        return 13
    end

    -- Register exchange and indirect jump operations.
    if opcode == 0x08 then
        registers:exchangeAF()
        return 4
    elseif opcode == 0xD9 then
        registers:exchangeGeneral()
        return 4
    elseif opcode == 0xEB then
        local de = registers:get16("DE")
        registers:set16("DE", registers:get16("HL"))
        registers:set16("HL", de)
        return 4
    elseif opcode == 0xE3 then
        local stackPointer = registers:get16("SP")
        local oldHL = registers:get16("HL")
        local newHL = self:_readWord(stackPointer)
        self:_writeWord(stackPointer, oldHL)
        registers:set16("HL", newHL)
        registers:set16("WZ", newHL)
        return 19
    elseif opcode == 0xF9 then
        registers:set16("SP", registers:get16("HL"))
        return 6
    elseif opcode == 0xE9 then
        local address = registers:get16("HL")
        registers:set16("PC", address)
        -- JP (HL) does not modify the NMOS Z80 MEMPTR register.
        return 4
    end

    -- IN A,(n) and OUT (n),A use A as the upper byte of the I/O address.
    if opcode == 0xDB then
        local highByte = registers:get8("A")
        local lowPort = self:_fetchByte()
        local portAddress = highByte * 0x100 + lowPort
        registers:set8("A", self:_readIO(portAddress))
        registers:set16("WZ", wrap16(portAddress + 1))
        return 11
    elseif opcode == 0xD3 then
        local accumulator = registers:get8("A")
        local lowPort = self:_fetchByte()
        local portAddress = accumulator * 0x100 + lowPort
        self:_writeIO(portAddress, accumulator)
        registers:set16("WZ", accumulatorStoreMEMPTR(lowPort, accumulator))
        return 11
    end

    -- Immediate ALU operations.
    if opcode >= 0xC6 and opcode <= 0xFE and opcode % 8 == 6 then
        local group = math.floor((opcode - 0xC6) / 8)
        self:_applyALU(group, self:_fetchByte())
        return 7
    end

    -- JP nn and JP cc,nn.
    if opcode == 0xC3 then
        local address = self:_fetchWord()
        registers:set16("PC", address)
        registers:set16("WZ", address)
        return 10
    elseif opcode >= 0xC2 and opcode <= 0xFA and opcode % 8 == 2 then
        local condition = math.floor((opcode - 0xC2) / 8)
        local address = self:_fetchWord()
        -- Conditional JP loads the internal address latch whether or not
        -- the condition is satisfied; only PC depends on the condition.
        registers:set16("WZ", address)
        if self:_condition(condition) then
            registers:set16("PC", address)
        end
        return 10
    end

    -- JR e and JR cc,e.
    if opcode == 0x18 then
        self:_relativeJump(self:_fetchByte())
        return 12
    elseif opcode == 0x20 or opcode == 0x28 or opcode == 0x30 or opcode == 0x38 then
        local condition = math.floor((opcode - 0x20) / 8)
        local displacement = self:_fetchByte()
        if self:_condition(condition) then
            self:_relativeJump(displacement)
            return 12
        end
        return 7
    end

    -- DJNZ e.
    if opcode == 0x10 then
        local displacement = self:_fetchByte()
        local b = wrap8(registers:get8("B") - 1)
        registers:set8("B", b)
        if b ~= 0 then
            self:_relativeJump(displacement)
            return 13
        end
        return 8
    end

    -- CALL nn / CALL cc,nn.
    if opcode == 0xCD then
        local address = self:_fetchWord()
        self:_pushWord(registers:get16("PC"))
        registers:set16("PC", address)
        registers:set16("WZ", address)
        return 17
    elseif opcode >= 0xC4 and opcode <= 0xFC and opcode % 8 == 4 then
        local condition = math.floor((opcode - 0xC4) / 8)
        local address = self:_fetchWord()
        -- Conditional CALL also loads MEMPTR when it is not taken.
        registers:set16("WZ", address)
        if self:_condition(condition) then
            self:_pushWord(registers:get16("PC"))
            registers:set16("PC", address)
            return 17
        end
        return 10
    end

    -- RET / RET cc.
    if opcode == 0xC9 then
        local address = self:_popWord()
        registers:set16("PC", address)
        registers:set16("WZ", address)
        return 10
    elseif opcode >= 0xC0 and opcode <= 0xF8 and opcode % 8 == 0 then
        local condition = math.floor((opcode - 0xC0) / 8)
        if self:_condition(condition) then
            local address = self:_popWord()
            registers:set16("PC", address)
            registers:set16("WZ", address)
            return 11
        end
        return 5
    end

    -- PUSH qq / POP qq.
    if opcode >= 0xC1 and opcode <= 0xF5 and opcode % 0x10 == 0x05 then
        local pairIndex = math.floor((opcode - 0xC5) / 0x10)
        self:_pushWord(registers:get16(STACK_PAIRS[pairIndex + 1]))
        return 11
    elseif opcode >= 0xC1 and opcode <= 0xF1 and opcode % 0x10 == 0x01 then
        local pairIndex = math.floor((opcode - 0xC1) / 0x10)
        registers:set16(STACK_PAIRS[pairIndex + 1], self:_popWord())
        return 10
    end

    -- RST p.
    if opcode >= 0xC7 and opcode <= 0xFF and opcode % 8 == 7 then
        local vector = opcode - 0xC7
        self:_pushWord(registers:get16("PC"))
        registers:set16("PC", vector)
        registers:set16("WZ", vector)
        return 11
    end

    -- CPL, SCF, CCF.
    if opcode == 0x2F then
        local value = bit32.bxor(registers:get8("A"), 0xFF)
        registers:set8("A", value)
        local flags = registers:get8("F")
        flags = bit32.bor(bit32.band(flags, bit32.bor(FLAG.S, FLAG.Z, FLAG.PV, FLAG.C)), FLAG.H, FLAG.N)
        flags = setFlag(flags, FLAG.X, hasFlag(value, FLAG.X))
        flags = setFlag(flags, FLAG.Y, hasFlag(value, FLAG.Y))
        registers:set8("F", flags)
        return 4
    elseif opcode == 0x37 then
        local value = registers:get8("A")
        local oldFlags = registers:get8("F")
        local flags = bit32.band(oldFlags, bit32.bor(FLAG.S, FLAG.Z, FLAG.PV))
        flags = bit32.bor(flags, FLAG.C)
        flags = bit32.bor(flags,
            qDerivedUndocumentedFlags(self.qForCurrentInstruction, oldFlags, value))
        registers:set8("F", flags)
        return 4
    elseif opcode == 0x3F then
        local value = registers:get8("A")
        local oldFlags = registers:get8("F")
        local oldCarry = hasFlag(oldFlags, FLAG.C)
        local flags = bit32.band(oldFlags, bit32.bor(FLAG.S, FLAG.Z, FLAG.PV))
        if oldCarry then
            flags = bit32.bor(flags, FLAG.H)
        else
            flags = bit32.bor(flags, FLAG.C)
        end
        flags = bit32.bor(flags,
            qDerivedUndocumentedFlags(self.qForCurrentInstruction, oldFlags, value))
        registers:set8("F", flags)
        return 4
    end


    -- DAA uses the current A and N/H/C flags, then replaces A and F.
    if opcode == 0x27 then
        local result, flags = Z80ALU.decimalAdjust(
            registers:get8("A"),
            registers:get8("F")
        )
        registers:set8("A", result)
        registers:set8("F", flags)
        return 4
    end

    -- Accumulator-only rotates (their S/Z/PV behavior differs from CB rotates).
    if opcode == 0x07 or opcode == 0x0F
        or opcode == 0x17 or opcode == 0x1F then
        local operation
        if opcode == 0x07 then
            operation = "RLCA"
        elseif opcode == 0x0F then
            operation = "RRCA"
        elseif opcode == 0x17 then
            operation = "RLA"
        else
            operation = "RRA"
        end

        local result, flags = Z80ALU.rotateAccumulator(
            registers:get8("A"),
            registers:get8("F"),
            operation
        )
        registers:set8("A", result)
        registers:set8("F", flags)
        return 4
    end

    -- DI disables maskable interrupts immediately; EI enables them after
    -- one subsequent instruction has completed.
    if opcode == 0xF3 then
        registers:setInterruptFlipFlops(false, false)
        self.eiDelay = 0
        return 4
    elseif opcode == 0xFB then
        registers:setInterruptFlipFlops(true, true)
        self.eiDelay = 2
        return 4
    end

    unsupported(opcode, opcodeAddress)
end

function Z80CPU:_servicePendingInterrupt()
    local registers = self.registers

    if self.pendingNMI then
        self.pendingNMI = false
        self.halted = false
        registers:setInterruptFlipFlops(false, registers.IFF1)
        registers:incrementRefreshRegister()
        self:_pushWord(registers:get16("PC"))
        registers:set16("PC", 0x0066)
        registers:set16("WZ", 0x0066)
        return 11
    end

    if (self.pendingINT ~= nil or self.intLineAsserted)
        and registers.IFF1 and self.eiDelay == 0 then
        local dataBusByte = self.pendingINT
        if dataBusByte == nil then
            dataBusByte = self.intLineDataBusByte
        end
        local mode = registers:getInterruptMode()
        if mode == 0 then
            assert(dataBusByte >= 0xC7 and dataBusByte <= 0xFF
                and dataBusByte % 8 == 7,
                string.format("Unsupported IM 0 interrupt opcode 0x%02X", dataBusByte))
        end

        self.pendingINT = nil
        self.halted = false
        registers:setInterruptFlipFlops(false, false)
        registers:incrementRefreshRegister()
        self:_pushWord(registers:get16("PC"))

        local destination
        local cycles
        if mode == 2 then
            local vectorAddress = registers:get8("I") * 0x100 + dataBusByte
            destination = self:_readWord(vectorAddress)
            cycles = 19
        elseif mode == 1 then
            destination = 0x0038
            cycles = 13
        else
            -- IM 0 executes the RST instruction supplied by the device.
            -- The SMS VDP convention is RST $38 (data bus = $FF).
            destination = dataBusByte - 0xC7
            cycles = 13
        end

        registers:set16("PC", destination)
        registers:set16("WZ", destination)
        return cycles
    end

    return nil
end

function Z80CPU:step()
    local interruptCycles = self:_servicePendingInterrupt()
    if interruptCycles ~= nil then
        self.q = 0
        self.qForCurrentInstruction = 0
        self.totalTStates = self.totalTStates + interruptCycles
        return interruptCycles
    end

    if self.halted then
        -- The HALT M1 cycle repeatedly reads the HALT opcode address.
        local haltAddress = wrap16(self.registers:get16("PC") - 1)
        self.bus:read(haltAddress)
        self.registers:incrementRefreshRegister()
        self.q = 0
        self.qForCurrentInstruction = 0
        self.totalTStates = self.totalTStates + 4
        return 4
    end

    local opcode, opcodeAddress = self:_fetchOpcode()
    local previousQ = self.q
    -- Prefix M1 cycles clear the pending Q state before the final operation.
    -- This matters for DD/FD SCF/CCF aliases, where the prefix is the previous
    -- non-flag-writing operation from the decoder's point of view.
    if opcode == 0xCB or opcode == 0xED
        or opcode == 0xDD or opcode == 0xFD then
        previousQ = 0
    end

    self.qForCurrentInstruction = previousQ
    local flagWriteCount = self.registers:getFlagWriteCount()
    local cycles = self:_execute(opcode, opcodeAddress)
    if self.registers:getFlagWriteCount() ~= flagWriteCount then
        self.q = self.registers:get8("F")
    else
        self.q = 0
    end
    self.qForCurrentInstruction = 0

    if self.eiDelay > 0 then
        self.eiDelay = self.eiDelay - 1
    end
    self.totalTStates = self.totalTStates + cycles
    return cycles
end

function Z80CPU:runFor(tStateBudget)
    assert(
        type(tStateBudget) == "number"
            and tStateBudget >= 0
            and tStateBudget % 1 == 0,
        "T-state budget must be a non-negative integer"
    )

    local consumed = 0
    while consumed < tStateBudget do
        consumed = consumed + self:step()
    end
    return consumed
end

return Z80CPU
