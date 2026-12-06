-- Deterministic instruction, register, memory and timing tests for Z80CPU.
local Core = game:GetService("ReplicatedStorage")
    :WaitForChild("Gearsystem")
    :WaitForChild("Core")
local Z80CPU = require(Core:WaitForChild("Z80CPU"))
local Z80ALU = require(Core:WaitForChild("Z80ALU"))
local IOPortBus = require(Core:WaitForChild("IOPortBus"))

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

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function createMachine(program, initialState, ioBus)
    -- Sparse memory keeps each test fixture small; unwritten bytes read as 0.
    local memory = {}
    for address, value in pairs(program) do
        memory[address % 0x10000] = value
    end

    local bus = {}

    function bus:read(address)
        return memory[address % 0x10000] or 0x00
    end

    function bus:write(address, value)
        memory[address % 0x10000] = value % 0x100
        return true
    end

    return Z80CPU.new(bus, initialState, ioBus), memory
end

local function run()
    -- LD rr,nn and NOP.
    do
        local cpu = createMachine({
            [0] = 0x01, [1] = 0x34, [2] = 0x12, -- LD BC,$1234
            [3] = 0x11, [4] = 0x78, [5] = 0x56, -- LD DE,$5678
            [6] = 0x00, -- NOP
        })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 10, "LD BC,nn T-states")
        expectEqual(registers:get16("BC"), 0x1234, "LD BC,nn result")
        expectEqual(registers:get16("PC"), 3, "LD BC,nn PC")

        expectEqual(cpu:step(), 10, "LD DE,nn T-states")
        expectEqual(registers:get16("DE"), 0x5678, "LD DE,nn result")
        expectEqual(cpu:step(), 4, "NOP T-states")
        expectEqual(registers:get16("PC"), 7, "NOP PC")
        expectEqual(registers:get8("R"), 3, "R increments on opcode fetch")
        expectEqual(cpu:getTotalTStates(), 24, "total instruction T-states")
    end

    -- Immediate and register ALU operations.
    do
        local cpu = createMachine({
            [0] = 0x3E, [1] = 0x7F, -- LD A,$7F
            [2] = 0xC6, [3] = 0x01, -- ADD A,$01
            [4] = 0x06, [5] = 0x01, -- LD B,$01
            [6] = 0x88, -- ADC A,B
        })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 7, "LD A,n T-states")
        expectEqual(cpu:step(), 7, "ADD A,n T-states")
        expectEqual(registers:get8("A"), 0x80, "ADD A,n result")
        expectEqual(registers:get8("F"), 0x94, "ADD A,n sign/overflow/half-carry flags")

        expectEqual(cpu:step(), 7, "LD B,n T-states")
        expectEqual(cpu:step(), 4, "ADC A,B T-states")
        expectEqual(registers:get8("A"), 0x81, "ADC A,B result")
        expectEqual(registers:get8("F"), FLAG.S, "ADC A,B flags")
    end

    -- CP leaves A unchanged and copies undocumented X/Y flags from operand.
    do
        local cpu = createMachine({
            [0] = 0xFE, [1] = 0x28, -- CP $28
        }, { AF = 0x5000 })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 7, "CP n T-states")
        expectEqual(registers:get8("A"), 0x50, "CP preserves A")
        expectEqual(registers:get8("F"), 0x3A, "CP flags")
    end

    -- INC B preserves carry and computes overflow at $7F -> $80.
    do
        local cpu = createMachine({ [0] = 0x04 }, { BC = 0x7F00, AF = 0x0001 })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 4, "INC B T-states")
        expectEqual(registers:get8("B"), 0x80, "INC B result")
        expectEqual(registers:get8("F"), 0x95, "INC B flags and preserved carry")
    end

    -- LD (HL),n and LD A,(HL) / LD (HL),A.
    do
        local cpu, memory = createMachine({
            [0] = 0x21, [1] = 0x00, [2] = 0xC0, -- LD HL,$C000
            [3] = 0x36, [4] = 0x5A, -- LD (HL),$5A
            [5] = 0x7E, -- LD A,(HL)
            [6] = 0x77, -- LD (HL),A
        })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 10, "LD HL,nn T-states")
        expectEqual(cpu:step(), 10, "LD (HL),n T-states")
        expectEqual(memory[0xC000], 0x5A, "LD (HL),n memory write")
        expectEqual(cpu:step(), 7, "LD A,(HL) T-states")
        expectEqual(registers:get8("A"), 0x5A, "LD A,(HL) result")
        expectEqual(cpu:step(), 7, "LD (HL),A T-states")
        expectEqual(memory[0xC000], 0x5A, "LD (HL),A memory write")
    end

    -- CALL / RET use little-endian stack layout and restore SP.
    do
        local cpu, memory = createMachine({
            [0] = 0xCD, [1] = 0x08, [2] = 0x00, -- CALL $0008
            [3] = 0x3E, [4] = 0x11, -- LD A,$11
            [5] = 0x76, -- HALT
            [8] = 0x3E, [9] = 0x42, -- LD A,$42
            [10] = 0xC9, -- RET
        })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 17, "CALL T-states")
        expectEqual(registers:get16("PC"), 8, "CALL target")
        expectEqual(registers:get16("SP"), 0xDFEE, "CALL stack pointer")
        expectEqual(memory[0xDFEE], 3, "CALL pushes return low byte")
        expectEqual(memory[0xDFEF], 0, "CALL pushes return high byte")

        expectEqual(cpu:step(), 7, "subroutine LD A,n T-states")
        expectEqual(registers:get8("A"), 0x42, "subroutine accumulator")
        expectEqual(cpu:step(), 10, "RET T-states")
        expectEqual(registers:get16("PC"), 3, "RET restores PC")
        expectEqual(registers:get16("SP"), 0xDFF0, "RET restores SP")

        expectEqual(cpu:step(), 7, "caller LD A,n T-states")
        expectEqual(registers:get8("A"), 0x11, "caller resumes")
        expectEqual(cpu:step(), 4, "HALT T-states")
        expectEqual(cpu:isHalted(), true, "HALT state")
        expectEqual(registers:get16("PC"), 6, "HALT advances PC once")

        expectEqual(cpu:step(), 4, "HALT refresh cycle")
        expectEqual(registers:get16("PC"), 6, "HALT cycle does not advance PC")
    end

    -- Conditional JR takes 12 T-states and skips bytes when NZ is true.
    do
        local cpu = createMachine({
            [0] = 0x20, [1] = 0x02, -- JR NZ,+2
            [2] = 0x3E, [3] = 0x11,
            [4] = 0x3E, [5] = 0x22,
        }, { AF = 0x0000 })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 12, "JR NZ taken T-states")
        expectEqual(registers:get16("PC"), 4, "JR NZ target")
        expectEqual(cpu:step(), 7, "LD A,n after taken JR")
        expectEqual(registers:get8("A"), 0x22, "taken JR skips first load")

        local notTaken = createMachine({
            [0] = 0x20, [1] = 0x02, -- JR NZ,+2
            [2] = 0x3E, [3] = 0x11,
        }, { AF = 0x0040 })
        expectEqual(notTaken:step(), 7, "JR NZ not taken T-states")
        expectEqual(notTaken:getRegisters():get16("PC"), 2, "JR NZ not taken PC")
    end

    -- ADD HL,BC preserves S/Z/PV, updates H/C, and clears N.
    do
        local initialFlags = FLAG.S + FLAG.Z + FLAG.PV + FLAG.N
        local cpu = createMachine({ [0] = 0x09 }, {
            HL = 0x0FFF,
            BC = 0x0001,
            AF = initialFlags,
        })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 11, "ADD HL,BC T-states")
        expectEqual(registers:get16("HL"), 0x1000, "ADD HL,BC result")
        expectEqual(registers:get8("F"), FLAG.S + FLAG.Z + FLAG.PV + FLAG.H,
            "ADD HL,BC flags")
    end


    -- EX (SP),HL swaps low/high bytes through the stack without changing
    -- SP or condition flags, and exposes the loaded pair through WZ/MEMPTR.
    do
        local cpu, memory = createMachine({
            [0] = 0xE3, -- EX (SP),HL
            [0xD000] = 0x11,
            [0xD001] = 0x22,
        }, { HL = 0x7012, SP = 0xD000, AF = 0x55C5 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 19, "EX (SP),HL T-states")
        expectEqual(registers:get16("HL"), 0x2211, "EX (SP),HL loads stack word into HL")
        expectEqual(memory[0xD000], 0x12, "EX (SP),HL writes low HL byte")
        expectEqual(memory[0xD001], 0x70, "EX (SP),HL writes high HL byte")
        expectEqual(registers:get16("SP"), 0xD000, "EX (SP),HL preserves SP")
        expectEqual(registers:get8("F"), 0xC5, "EX (SP),HL preserves flags")
        expectEqual(registers:get16("WZ"), 0x2211, "EX (SP),HL MEMPTR")
        expectEqual(registers:get16("PC"), 1, "EX (SP),HL advances PC")
    end

    -- PUSH/POP store low then high on the ascending stack addresses.
    do
        local cpu, memory = createMachine({
            [0] = 0xC5, -- PUSH BC
            [1] = 0xC1, -- POP BC
        }, { BC = 0x1234 })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 11, "PUSH BC T-states")
        expectEqual(registers:get16("SP"), 0xDFEE, "PUSH BC SP")
        expectEqual(memory[0xDFEE], 0x34, "PUSH BC low byte")
        expectEqual(memory[0xDFEF], 0x12, "PUSH BC high byte")

        registers:set16("BC", 0x0000)
        expectEqual(cpu:step(), 10, "POP BC T-states")
        expectEqual(registers:get16("BC"), 0x1234, "POP BC value")
        expectEqual(registers:get16("SP"), 0xDFF0, "POP BC restores SP")
    end

    -- RST $38 pushes the byte after the opcode and jumps to the vector.
    do
        local cpu, memory = createMachine({ [0] = 0xFF })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 11, "RST $38 T-states")
        expectEqual(registers:get16("PC"), 0x0038, "RST vector")
        expectEqual(registers:get16("SP"), 0xDFEE, "RST stack pointer")
        expectEqual(memory[0xDFEE], 1, "RST pushes return address")
        expectEqual(memory[0xDFEF], 0, "RST pushes high return byte")
    end

    -- PC wraps at 16 bits when an immediate operand crosses $FFFF.
    do
        local cpu, memory = createMachine({
            [0xFFFF] = 0x3E, -- LD A,n with opcode at $FFFF
            [0x0000] = 0x66, -- operand wraps to $0000
        }, { PC = 0xFFFF })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 7, "wrapped immediate load T-states")
        expectEqual(registers:get8("A"), 0x66, "wrapped immediate operand")
        expectEqual(registers:get16("PC"), 1, "PC wraps after operand fetch")
    end


    -- DAA corrects a packed-BCD result after 0x15 + 0x27 = 0x3C.
    do
        local cpu = createMachine({ [0] = 0x27 }, { AF = 0x3C00 + FLAG.H })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 4, "DAA T-states")
        expectEqual(registers:get8("A"), 0x42, "DAA packed-BCD result")
        expectEqual(bit32.band(registers:get8("F"), FLAG.H), FLAG.H,
            "DAA half-carry transition")
        expectEqual(bit32.band(registers:get8("F"), FLAG.N), 0,
            "DAA clears N after addition")
    end

    -- DAA in subtraction mode applies the correction without clearing N.
    do
        local cpu = createMachine({ [0] = 0x27 }, { AF = 0x0B00 + FLAG.N + FLAG.H })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 4, "DAA subtraction T-states")
        expectEqual(registers:get8("A"), 0x05, "DAA subtraction result")
        expectEqual(bit32.band(registers:get8("F"), FLAG.N), FLAG.N,
            "DAA preserves N in subtraction mode")
    end

    -- Zilog NMOS Q latch: a flag-writing instruction stores its output F
    -- in Q; non-flag-writing instructions clear Q. SCF/CCF obtain X/Y from
    -- ((Q XOR F) OR A), not simply from A.
    do
        -- POP AF loads F without an ALU flag write, so Q becomes zero. SCF
        -- must OR the old X/Y bits in F with A.
        local popAF = createMachine({
            [0] = 0xF1, -- POP AF
            [1] = 0x37, -- SCF
            [0xD000] = 0x28, -- F
            [0xD001] = 0x00, -- A
        }, { SP = 0xD000 })
        local popRegisters = popAF:getRegisters()
        expectEqual(popAF:step(), 10, "POP AF before Q test")
        expectEqual(popAF:getQ(), 0, "POP AF does not write Q")
        expectEqual(popAF:step(), 4, "SCF after POP AF")
        expectEqual(popRegisters:get8("F"), 0x29,
            "SCF after POP AF uses old F X/Y when Q is zero")
        expectEqual(popAF:getQ(), 0x29, "SCF writes its resulting flags to Q")

        -- CP writes flags. Its output is stored in Q even if F happens to
        -- equal the previous byte, so the next SCF takes X/Y only from A.
        local cpScf = createMachine({
            [0] = 0xFE, [1] = 0x28, -- CP $28
            [2] = 0x37, -- SCF
        }, { AF = 0x00BB })
        local cpRegisters = cpScf:getRegisters()
        expectEqual(cpScf:step(), 7, "CP before SCF Q test")
        expectEqual(cpRegisters:get8("F"), 0xBB,
            "CP fixture leaves F numerically unchanged")
        expectEqual(cpScf:getQ(), 0xBB,
            "CP writes Q even when F retains the same value")
        expectEqual(cpScf:step(), 4, "SCF after flag-writing CP")
        expectEqual(bit32.band(cpRegisters:get8("F"), FLAG.X + FLAG.Y), 0,
            "SCF after CP sources X/Y from A when Q equals F")

        -- CCF after a flag-writing instruction also derives X/Y from A
        -- alone; its carry/half-carry behavior remains independent of Q.
        local cpCcf = createMachine({
            [0] = 0xFE, [1] = 0x28, -- CP $28
            [2] = 0x3F, -- CCF
        }, { AF = 0x00BB })
        local ccfRegisters = cpCcf:getRegisters()
        expectEqual(cpCcf:step(), 7, "CP before CCF Q test")
        expectEqual(cpCcf:getQ(), 0xBB, "CP sets Q before CCF")
        expectEqual(cpCcf:step(), 4, "CCF after flag-writing CP")
        expectEqual(bit32.band(ccfRegisters:get8("F"), FLAG.X + FLAG.Y), 0,
            "CCF after CP sources X/Y from A when Q equals F")
        expectEqual(bit32.band(ccfRegisters:get8("F"), FLAG.H + FLAG.C),
            FLAG.H, "CCF complements carry and copies old carry into H")

        -- A non-flag-writing NOP clears Q. The old F bits then contribute
        -- to X/Y through the OR term in the documented NMOS formula.
        local cpNopScf = createMachine({
            [0] = 0xFE, [1] = 0x28, -- CP $28
            [2] = 0x00, -- NOP
            [3] = 0x37, -- SCF
        }, { AF = 0x00BB })
        local nopRegisters = cpNopScf:getRegisters()
        expectEqual(cpNopScf:step(), 7, "CP before NOP/SCF")
        expectEqual(cpNopScf:getQ(), 0xBB, "CP sets Q")
        expectEqual(cpNopScf:step(), 4, "NOP clears Q")
        expectEqual(cpNopScf:getQ(), 0, "NOP clears Q latch")
        expectEqual(cpNopScf:step(), 4, "SCF after NOP")
        expectEqual(bit32.band(nopRegisters:get8("F"), FLAG.X + FLAG.Y), 0x28,
            "SCF after NOP ORs old F X/Y with A")

        -- EX AF,AF' also clears Q rather than treating the swapped F byte as
        -- an ALU flag write.
        local exchange = createMachine({
            [0] = 0xFE, [1] = 0x28, -- CP $28
            [2] = 0x08, -- EX AF,AF'
            [3] = 0x37, -- SCF
        }, { AF = 0x00BB, AF2 = 0x0028 })
        local exchangeRegisters = exchange:getRegisters()
        expectEqual(exchange:step(), 7, "CP before EX AF")
        expectEqual(exchange:getQ(), 0xBB, "CP sets Q before EX AF")
        expectEqual(exchange:step(), 4, "EX AF,AF' Q behavior")
        expectEqual(exchange:getQ(), 0, "EX AF,AF' clears Q")
        expectEqual(exchange:step(), 4, "SCF after EX AF")
        expectEqual(bit32.band(exchangeRegisters:get8("F"), FLAG.X + FLAG.Y), 0x28,
            "SCF after EX AF uses swapped F when Q is zero")

        -- A DD/FD prefix clears Q before the following SCF/CCF even when the
        -- immediately preceding actual instruction wrote flags.
        local prefixed = createMachine({
            [0] = 0xFE, [1] = 0x28, -- CP $28, Q = F
            [2] = 0xDD, [3] = 0x37, -- DD SCF
            [4] = 0xFD, [5] = 0x3F, -- FD CCF
        }, { AF = 0x00BB })
        local prefixedRegisters = prefixed:getRegisters()
        expectEqual(prefixed:step(), 7, "CP before DD SCF")
        expectEqual(prefixed:getQ(), 0xBB, "CP sets Q before DD")
        expectEqual(prefixed:step(), 8, "DD-prefixed SCF T-states")
        expectEqual(bit32.band(prefixedRegisters:get8("F"), FLAG.X + FLAG.Y), 0x28,
            "DD prefix clears prior Q before SCF")
        expectEqual(prefixed:step(), 8, "FD-prefixed CCF T-states")
        expectEqual(bit32.band(prefixedRegisters:get8("F"), FLAG.X + FLAG.Y), 0x28,
            "FD prefix clears prior Q before CCF")
    end

    -- CPU reset must clear Q even after the previous instruction wrote F.
    do
        local cpu = createMachine({
            [0] = 0xFE, [1] = 0x28, -- CP $28
        }, { AF = 0x00BB })
        expectEqual(cpu:step(), 7, "CP before CPU reset Q test")
        expectEqual(cpu:getQ(), 0xBB, "CP establishes nonzero Q")
        cpu:reset()
        expectEqual(cpu:getQ(), 0, "CPU reset clears Q latch")
        expectEqual(cpu:getRegisters():getFlagWriteCount(), 0,
            "CPU reset also resets the explicit F-write counter")
    end

    -- CCF applies the same Q-derived undocumented X/Y flag rule as SCF.
    do
        local cpu = createMachine({
            [0] = 0x3F, -- CCF
        }, { AF = 0x0028 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:getQ(), 0, "reset clears Q before CCF")
        expectEqual(cpu:step(), 4, "CCF with Q zero")
        expectEqual(bit32.band(registers:get8("F"), FLAG.X + FLAG.Y), 0x28,
            "CCF with Q zero ORs previous F X/Y with A")
    end

    -- RLCA/RRCA/RLA/RRA rotate A and preserve S/Z/PV while clearing H/N.
    do
        local cases = {
            { opcode = 0x07, expectedA = 0x03, expectedCarry = FLAG.C, name = "RLCA" },
            { opcode = 0x0F, expectedA = 0xC0, expectedCarry = FLAG.C, name = "RRCA" },
            { opcode = 0x17, expectedA = 0x03, expectedCarry = FLAG.C, name = "RLA" },
            { opcode = 0x1F, expectedA = 0xC0, expectedCarry = FLAG.C, name = "RRA" },
        }
        for _, case in ipairs(cases) do
            local initialFlags = FLAG.S + FLAG.Z + FLAG.PV + FLAG.H + FLAG.N + FLAG.C
            local cpu = createMachine({ [0] = case.opcode }, { AF = 0x81 * 0x100 + initialFlags })
            local registers = cpu:getRegisters()
            expectEqual(cpu:step(), 4, case.name .. " T-states")
            expectEqual(registers:get8("A"), case.expectedA, case.name .. " result")
            local expectedFlags = FLAG.S + FLAG.Z + FLAG.PV + case.expectedCarry
            expectedFlags = bit32.bor(expectedFlags, bit32.band(case.expectedA, FLAG.X + FLAG.Y))
            expectEqual(registers:get8("F"), expectedFlags, case.name .. " flags")
        end
    end

    -- DI/EI update both interrupt flip-flops; interrupt servicing is separate.
    do
        local cpu = createMachine({ [0] = 0xFB, [1] = 0xF3 })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 4, "EI T-states")
        expectEqual(registers.IFF1, true, "EI sets IFF1")
        expectEqual(registers.IFF2, true, "EI sets IFF2")
        expectEqual(cpu:step(), 4, "DI T-states")
        expectEqual(registers.IFF1, false, "DI clears IFF1")
        expectEqual(registers.IFF2, false, "DI clears IFF2")
    end

    -- NMI exits HALT, preserves the prior IFF1 in IFF2 and vectors to $0066.
    do
        local cpu, memory = createMachine({ [0] = 0x76 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 4, "HALT before NMI")
        cpu:requestNMI()
        expectEqual(cpu:step(), 11, "NMI acknowledge T-states")
        expectEqual(cpu:isHalted(), false, "NMI releases HALT")
        expectEqual(registers:get16("PC"), 0x0066, "NMI vector")
        expectEqual(registers:get16("SP"), 0xDFEE, "NMI stack pointer")
        expectEqual(memory[0xDFEE], 1, "NMI pushes return low byte")
        expectEqual(memory[0xDFEF], 0, "NMI pushes return high byte")
        expectEqual(registers.IFF1, false, "NMI clears IFF1")
        expectEqual(registers.IFF2, false, "NMI copies old IFF1 to IFF2")
    end

    -- NMI copies the pre-acknowledge IFF1 value into IFF2.
    do
        local cpu = createMachine({ [0] = 0x00 }, { IFF1 = true, IFF2 = true })
        cpu:requestNMI()
        expectEqual(cpu:step(), 11, "NMI with enabled IFF T-states")
        expectEqual(cpu:getRegisters().IFF1, false, "NMI clears enabled IFF1")
        expectEqual(cpu:getRegisters().IFF2, true, "NMI preserves old IFF1 in IFF2")
    end

    -- Invalid IM 0 bus data is rejected without partially changing CPU state.
    do
        local cpu = createMachine({ [0] = 0x00 }, {
            SP = 0xDFF0, IFF1 = true, IFF2 = true, interruptMode = 0,
        })
        cpu:requestInterrupt(0x00)
        local ok = pcall(function() cpu:step() end)
        expectEqual(ok, false, "invalid IM 0 opcode rejected")
        expectEqual(cpu:getRegisters():get16("PC"), 0, "invalid IM 0 preserves PC")
        expectEqual(cpu:getRegisters():get16("SP"), 0xDFF0, "invalid IM 0 preserves SP")
        expectEqual(cpu:getRegisters().IFF1, true, "invalid IM 0 preserves IFF1")
    end

    -- EI inhibits a queued INT until one full following instruction completes.
    do
        local cpu = createMachine({
            [0] = 0xFB, -- EI
            [1] = 0x00, -- NOP
            [2] = 0x76, -- HALT (must not execute before accepted INT)
        })
        local registers = cpu:getRegisters()
        cpu:requestInterrupt()
        expectEqual(cpu:step(), 4, "EI delayed enable")
        expectEqual(registers:get16("PC"), 1, "EI advances PC")
        expectEqual(cpu:step(), 4, "instruction after EI executes")
        expectEqual(registers:get16("PC"), 2, "post-EI instruction completes")
        expectEqual(cpu:step(), 13, "IM 0 RST $38 acknowledge")
        expectEqual(registers:get16("PC"), 0x0038, "IM 0 default vector")
        expectEqual(registers.IFF1, false, "INT clears IFF1")
        expectEqual(registers.IFF2, false, "INT clears IFF2")
    end

    -- IM 1 vectors to $0038 and IM 2 reads the little-endian vector table.
    do
        local im1 = createMachine({ [0] = 0x00 }, { IFF1 = true, IFF2 = true, interruptMode = 1 })
        im1:requestInterrupt()
        expectEqual(im1:step(), 13, "IM 1 acknowledge T-states")
        expectEqual(im1:getRegisters():get16("PC"), 0x0038, "IM 1 vector")

        local im2 = createMachine({
            [0x12FF] = 0x34, [0x1300] = 0x12,
        }, { I = 0x12, IFF1 = true, IFF2 = true, interruptMode = 2 })
        im2:requestInterrupt(0xFF)
        expectEqual(im2:step(), 19, "IM 2 acknowledge T-states")
        expectEqual(im2:getRegisters():get16("PC"), 0x1234, "IM 2 vector table target")
    end

    -- A maskable interrupt wakes HALT only when IFF1 is set.
    do
        local cpu = createMachine({ [0] = 0x76 }, { IFF1 = false, IFF2 = false })
        expectEqual(cpu:step(), 4, "enter HALT with interrupts disabled")
        cpu:requestInterrupt()
        expectEqual(cpu:step(), 4, "masked INT does not wake HALT")
        expectEqual(cpu:isHalted(), true, "masked INT keeps HALT active")
        cpu:requestNMI()
        expectEqual(cpu:step(), 11, "NMI wakes masked HALT")
        expectEqual(cpu:isHalted(), false, "NMI exits masked HALT")
    end

    -- Immediate IN/OUT preserve Z80's full I/O address formed with A.
    do
        local ioBus = { readAddress = nil, writeAddress = nil, writeValue = nil }
        function ioBus:read(address)
            self.readAddress = address
            return 0x66
        end
        function ioBus:write(address, value)
            self.writeAddress = address
            self.writeValue = value
            return true
        end

        local input = createMachine({ [0] = 0xDB, [1] = 0xBE },
            { AF = 0x34A5 }, ioBus)
        local inputRegisters = input:getRegisters()
        expectEqual(input:step(), 11, "IN A,(n) T-states")
        expectEqual(inputRegisters:get8("A"), 0x66, "IN A,(n) result")
        expectEqual(inputRegisters:get8("F"), 0xA5, "IN A,(n) preserves flags")
        expectEqual(ioBus.readAddress, 0x34BE, "IN A,(n) full port address")
        expectEqual(inputRegisters:get16("WZ"), 0x34BF, "IN A,(n) WZ")

        local output = createMachine({ [0] = 0xD3, [1] = 0x7F },
            { AF = 0x127F }, ioBus)
        local outputRegisters = output:getRegisters()
        expectEqual(output:step(), 11, "OUT (n),A T-states")
        expectEqual(ioBus.writeAddress, 0x127F, "OUT (n),A full port address")
        expectEqual(ioBus.writeValue, 0x12, "OUT (n),A value")
        expectEqual(outputRegisters:get8("F"), 0x7F, "OUT (n),A preserves flags")
    end

    -- ED IN/OUT (C) instructions use BC and implement input flags.
    do
        local ioBus = { readAddress = nil, writeAddress = nil, writeValue = nil }
        function ioBus:read(address)
            self.readAddress = address
            return 0xA5
        end
        function ioBus:write(address, value)
            self.writeAddress = address
            self.writeValue = value
        end

        local input = createMachine({ [0] = 0xED, [1] = 0x40 },
            { BC = 0xDC5A, AF = FLAG.C }, ioBus)
        local inputRegisters = input:getRegisters()
        expectEqual(input:step(), 12, "IN B,(C) T-states")
        expectEqual(inputRegisters:get8("B"), 0xA5, "IN B,(C) result")
        -- $A5 has bit 5 set but bit 3 clear; X/Y are copied from input.
        expectEqual(inputRegisters:get8("F"), 0xA5, "IN B,(C) flags preserve carry")
        expectEqual(ioBus.readAddress, 0xDC5A, "IN B,(C) port address")
        expectEqual(inputRegisters:get16("WZ"), 0xDC5B, "IN B,(C) WZ")
        expectEqual(inputRegisters:get8("R"), 2, "ED prefix increments refresh twice")

        local output = createMachine({ [0] = 0xED, [1] = 0x49 },
            { BC = 0xDC7F }, ioBus)
        expectEqual(output:step(), 12, "OUT (C),C T-states")
        expectEqual(ioBus.writeAddress, 0xDC7F, "OUT (C),C port address")
        expectEqual(ioBus.writeValue, 0x7F, "OUT (C),C value")

        local zeroOutput = createMachine({ [0] = 0xED, [1] = 0x71 },
            { BC = 0x00BE }, ioBus)
        expectEqual(zeroOutput:step(), 12, "OUT (C),0 T-states")
        expectEqual(ioBus.writeValue, 0, "OUT (C),0 writes zero")

        local flagOnlyInput = createMachine({ [0] = 0xED, [1] = 0x70 },
            { BC = 0xDC00, AF = 0x1101 }, ioBus)
        expectEqual(flagOnlyInput:step(), 12, "IN (C) T-states")
        expectEqual(flagOnlyInput:getRegisters():get8("A"), 0x11,
            "IN (C) does not modify A")
        expectEqual(flagOnlyInput:getRegisters():get8("F"), 0xA5,
            "IN (C) copies undocumented X/Y flags from input")

        local parityBus = { readValue = 0 }
        function parityBus:read(_)
            return self.readValue
        end
        function parityBus:write(_, _)
            return true
        end
        local parityInput = createMachine({
            [0] = 0xED, [1] = 0x70,
            [2] = 0xED, [3] = 0x70,
        }, { BC = 0x0000, AF = 0xFFFF }, parityBus)
        expectEqual(parityInput:step(), 12, "IN (C) zero input")
        expectEqual(parityInput:getRegisters():get8("F"), 0x45,
            "IN (C) zero sets Z/parity, preserves carry and clears H/N")
        parityBus.readValue = 0x01
        expectEqual(parityInput:step(), 12, "IN (C) odd parity input")
        expectEqual(parityInput:getRegisters():get8("F"), FLAG.C,
            "IN (C) odd parity clears P/V and preserves carry")
    end

    -- CPU and the concrete I/O port bus work together without a mock bus.
    do
        local ioBus = IOPortBus.new()
        local device = { inputValue = 0x6C, lastWrite = nil }
        function device:read(_, _)
            return self.inputValue
        end
        function device:write(_, _, value)
            self.lastWrite = value
        end
        ioBus:mapPort(0xBE, device)

        local cpu = createMachine({
            [0] = 0xD3, [1] = 0xBE, -- OUT ($12BE),A
            [2] = 0xDB, [3] = 0xBE, -- IN A,($12BE)
        }, { AF = 0x12D5 }, ioBus)
        expectEqual(cpu:step(), 11, "integrated OUT timing")
        expectEqual(device.lastWrite, 0x12, "integrated OUT reaches mapped device")
        expectEqual(cpu:step(), 11, "integrated IN timing")
        expectEqual(cpu:getRegisters():get8("A"), 0x6C,
            "integrated IN reads mapped device")
        expectEqual(cpu:getRegisters():get8("F"), 0xD5,
            "integrated immediate IN preserves flags")
    end

    -- ED interrupt-mode instructions set the mode consumed by INT acknowledge.
    do
        local cpu = createMachine({
            [0] = 0xED, [1] = 0x46, -- IM 0
            [2] = 0xED, [3] = 0x4E, -- IM 0 alias
            [4] = 0xED, [5] = 0x66, -- IM 0 alias
            [6] = 0xED, [7] = 0x6E, -- IM 0 alias
            [8] = 0xED, [9] = 0x56, -- IM 1
            [10] = 0xED, [11] = 0x76, -- IM 1 alias
            [12] = 0xED, [13] = 0x5E, -- IM 2
            [14] = 0xED, [15] = 0x7E, -- IM 2 alias
        })
        local registers = cpu:getRegisters()
        for _, mode in ipairs({
            0, 0, 0, 0, 1, 1, 2, 2,
        }) do
            expectEqual(cpu:step(), 8, "IM instruction T-states")
            expectEqual(registers:getInterruptMode(), mode,
                "IM documented/alias opcode mode")
        end
    end

    -- runFor consumes whole instructions and can exceed the requested budget.
    do
        local cpu = createMachine({ [0] = 0x00, [1] = 0x00, [2] = 0x00 })
        expectEqual(cpu:runFor(9), 12, "runFor rounds up to whole instructions")
        expectEqual(cpu:getTotalTStates(), 12, "runFor total cycles")
        expectEqual(cpu:getRegisters():get16("PC"), 3, "runFor PC")
    end

    -- Smoke-sweep every primary opcode byte with valid memory/I/O buses.
    -- Prefix bytes receive a harmless secondary opcode and are covered more
    -- deeply by the CB/ED/DD/FD-specific suites below.
    do
        local ioBus = {}
        function ioBus:read(_)
            return 0x5A
        end
        function ioBus:write(_, _)
            return true
        end

        for opcode = 0, 0xFF do
            local cpu = createMachine({
                [0] = opcode,
                [1] = 0x00,
                [2] = 0x80,
                [0x8000] = 0x34,
                [0x8001] = 0x12,
                [0xD000] = 0x78,
                [0xD001] = 0x56,
            }, {
                AF = 0x55AA,
                BC = 0x0210,
                DE = 0xC200,
                HL = 0xC100,
                IX = 0x8000,
                IY = 0x8000,
                SP = 0xD000,
            }, ioBus)
            local ok, cycles = pcall(function()
                return cpu:step()
            end)
            expectEqual(ok, true,
                string.format("primary opcode %02X must decode", opcode))
            assert(type(cycles) == "number" and cycles > 0,
                string.format("primary opcode %02X must return positive T-states", opcode))
        end
    end

    -- Smoke-sweep the complete ED secondary-opcode byte. Documented
    -- instructions, duplicate aliases, block operations and reserved NOP
    -- encodings must all decode without falling into an unsupported path.
    do
        local ioBus = {}
        function ioBus:read(_)
            return 0x5A
        end
        function ioBus:write(_, _)
            return true
        end

        for extendedOpcode = 0, 0xFF do
            local cpu = createMachine({
                [0] = 0xED,
                [1] = extendedOpcode,
                [2] = 0x00,
                [3] = 0x80,
                [0xC100] = 0x56,
                [0xD000] = 0x34,
                [0xD001] = 0x12,
            }, {
                AF = 0x55AA,
                BC = 0x0210,
                DE = 0xC200,
                HL = 0xC100,
                SP = 0xD000,
                WZ = 0x4567,
                IFF2 = true,
            }, ioBus)
            local ok, cycles = pcall(function()
                return cpu:step()
            end)
            expectEqual(ok, true,
                string.format("ED %02X must decode", extendedOpcode))
            assert(type(cycles) == "number" and cycles > 0,
                string.format("ED %02X must return positive T-states", extendedOpcode))
        end
    end

    -- Every CB encoding is decoded: all rotate/shift operations, BIT, RES
    -- and SET across B,C,D,E,H,L,(HL),A. This checks opcode-field wiring,
    -- register/memory destination, aggregate timing, PC and refresh behavior.
    do
        local function evenParity(value)
            local ones = 0
            for bit = 0, 7 do
                if bit32.band(value, bit32.lshift(1, bit)) ~= 0 then
                    ones = ones + 1
                end
            end
            return ones % 2 == 0
        end

        local function resultFlags(value, carry)
            local flags = bit32.band(value, bit32.bor(FLAG.S, FLAG.X, FLAG.Y))
            if value == 0 then flags = bit32.bor(flags, FLAG.Z) end
            if evenParity(value) then flags = bit32.bor(flags, FLAG.PV) end
            if carry ~= 0 then flags = bit32.bor(flags, FLAG.C) end
            return flags
        end

        local function rotateReference(value, carryIn, operation)
            local carryOut
            local result
            if operation == 0 then
                carryOut = math.floor(value / 0x80)
                result = (value * 2 + carryOut) % 0x100
            elseif operation == 1 then
                carryOut = value % 2
                result = math.floor(value / 2) + carryOut * 0x80
            elseif operation == 2 then
                carryOut = math.floor(value / 0x80)
                result = (value * 2 + carryIn) % 0x100
            elseif operation == 3 then
                carryOut = value % 2
                result = math.floor(value / 2) + carryIn * 0x80
            elseif operation == 4 then
                carryOut = math.floor(value / 0x80)
                result = (value * 2) % 0x100
            elseif operation == 5 then
                carryOut = value % 2
                result = math.floor(value / 2) + (value >= 0x80 and 0x80 or 0)
            elseif operation == 6 then
                carryOut = math.floor(value / 0x80)
                result = (value * 2 + 1) % 0x100
            else
                carryOut = value % 2
                result = math.floor(value / 2)
            end
            return result, resultFlags(result, carryOut)
        end

        local initialValues = { 0x81, 0x23, 0x44, 0x55, 0x20, 0x00, 0x96, 0x69 }
        for cbOpcode = 0, 0xFF do
            local group = math.floor(cbOpcode / 0x40)
            local operation = math.floor(cbOpcode / 8) % 8
            local registerCode = cbOpcode % 8
            local originalValue = initialValues[registerCode + 1]
            local program = {
                [0] = 0xCB,
                [1] = cbOpcode,
                [0x2000] = 0x96,
            }
            local cpu, memory = createMachine(program, {
                AF = 0x69C5,
                BC = 0x8123,
                DE = 0x4455,
                HL = 0x2000,
                WZ = 0x2800,
            })
            local registers = cpu:getRegisters()
            local carryIn = 1

            local cycles
            if registerCode == 6 then
                cycles = group == 1 and 12 or 15
            else
                cycles = 8
            end
            expectEqual(cpu:step(), cycles,
                string.format("CB %02X timing", cbOpcode))
            expectEqual(registers:get16("PC"), 2,
                string.format("CB %02X PC", cbOpcode))
            expectEqual(registers:get8("R"), 2,
                string.format("CB %02X refresh increment", cbOpcode))

            if group == 0 then
                local result, flags = rotateReference(originalValue, carryIn, operation)
                local actual
                if registerCode == 6 then
                    actual = memory[0x2000]
                else
                    actual = registers:get8(({ "B", "C", "D", "E", "H", "L", false, "A" })[registerCode + 1])
                end
                expectEqual(actual, result,
                    string.format("CB %02X rotate/shift result", cbOpcode))
                expectEqual(registers:get8("F"), flags,
                    string.format("CB %02X rotate/shift flags", cbOpcode))
            elseif group == 1 then
                local isSet = bit32.band(originalValue, bit32.lshift(1, operation)) ~= 0
                local expectedFlags = bit32.bor(FLAG.C, FLAG.H)
                local flagSource = registerCode == 6 and 0x28 or originalValue
                expectedFlags = bit32.bor(expectedFlags,
                    bit32.band(flagSource, bit32.bor(FLAG.X, FLAG.Y)))
                if not isSet then
                    expectedFlags = bit32.bor(expectedFlags, FLAG.Z, FLAG.PV)
                elseif operation == 7 then
                    expectedFlags = bit32.bor(expectedFlags, FLAG.S)
                end
                expectEqual(registers:get8("F"), expectedFlags,
                    string.format("CB %02X BIT flags", cbOpcode))
                local actual = registerCode == 6 and memory[0x2000]
                    or registers:get8(({ "B", "C", "D", "E", "H", "L", false, "A" })[registerCode + 1])
                expectEqual(actual, originalValue,
                    string.format("CB %02X BIT does not modify operand", cbOpcode))
            else
                local expected = group == 2
                    and bit32.band(originalValue, bit32.bnot(bit32.lshift(1, operation)))
                    or bit32.bor(originalValue, bit32.lshift(1, operation))
                local actual
                if registerCode == 6 then
                    actual = memory[0x2000]
                else
                    actual = registers:get8(({ "B", "C", "D", "E", "H", "L", false, "A" })[registerCode + 1])
                end
                expectEqual(actual, expected,
                    string.format("CB %02X RES/SET result", cbOpcode))
                expectEqual(registers:get8("F"), 0xC5,
                    string.format("CB %02X RES/SET preserves flags", cbOpcode))
            end
        end
    end

    -- BIT (HL) takes undocumented X/Y from the pre-existing MEMPTR latch,
    -- while BIT (IX+d) takes them from the newly calculated indexed address.
    do
        local cpu = createMachine({
            [0] = 0xCB, [1] = 0x46, -- BIT 0,(HL)
            [0x2000] = 0x01,
        }, { HL = 0x2000, AF = 0x0001, WZ = 0x2800 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 12, "BIT 0,(HL) T-states")
        expectEqual(registers:get8("F"), 0x39,
            "BIT (HL) sources X/Y from old MEMPTR, preserving carry")
        expectEqual(registers:get16("WZ"), 0x2800,
            "BIT (HL) does not replace MEMPTR with HL")

        local indexed = createMachine({
            [0] = 0xDD, [1] = 0xCB, [2] = 0x01, [3] = 0x46,
            [0x2001] = 0x01,
        }, { IX = 0x2000, AF = 0x0001, WZ = 0x0000 })
        local indexedRegisters = indexed:getRegisters()
        expectEqual(indexed:step(), 20, "BIT 0,(IX+d) T-states")
        expectEqual(indexedRegisters:get8("F"), 0x31,
            "BIT (IX+d) sources Y from effective address high byte")
        expectEqual(indexedRegisters:get16("WZ"), 0x2001,
            "BIT (IX+d) first loads effective address into MEMPTR")
    end

    -- ED 16-bit arithmetic covers carry-in, half-carry, overflow, sign,
    -- zero, undocumented X/Y and the aggregate instruction timing.
    do
        local adc = createMachine({
            [0] = 0xED, [1] = 0x4A, -- ADC HL,BC
        }, { HL = 0x7FFF, BC = 0x0001, AF = 0x0000 })
        local adcRegisters = adc:getRegisters()
        expectEqual(adc:step(), 15, "ADC HL,BC T-states")
        expectEqual(adcRegisters:get16("HL"), 0x8000, "ADC HL,BC result")
        expectEqual(adcRegisters:get8("F"), 0x94,
            "ADC HL,BC sign/overflow/half-carry flags")
        expectEqual(adcRegisters:get16("WZ"), 0x8000,
            "ADC HL,BC MEMPTR")

        local sbc = createMachine({
            [0] = 0xED, [1] = 0x52, -- SBC HL,DE
        }, { HL = 0x8000, DE = 0x0001, AF = FLAG.C })
        local sbcRegisters = sbc:getRegisters()
        expectEqual(sbc:step(), 15, "SBC HL,DE T-states")
        expectEqual(sbcRegisters:get16("HL"), 0x7FFE, "SBC HL,DE result")
        expectEqual(sbcRegisters:get8("F"), 0x3E,
            "SBC HL,DE borrow/overflow/half-carry/X/Y flags")
    end

    -- All four 16-bit register-pair selectors are decoded for both ADC and SBC.
    do
        local cases = {
            { 0x4A, 0x0100, "ADC HL,BC" },
            { 0x5A, 0x0200, "ADC HL,DE" },
            { 0x6A, 0x4000, "ADC HL,HL" },
            { 0x7A, 0x0300, "ADC HL,SP" },
            { 0x42, 0x0100, "SBC HL,BC" },
            { 0x52, 0x0200, "SBC HL,DE" },
            { 0x62, 0x4000, "SBC HL,HL" },
            { 0x72, 0x0300, "SBC HL,SP" },
        }
        for _, item in ipairs(cases) do
            local opcode = item[1]
            local subtract = opcode % 0x10 == 0x02
            local initialHL = 0x4000
            local carry = 1
            local expected = subtract
                and (initialHL - item[2] - carry) % 0x10000
                or (initialHL + item[2] + carry) % 0x10000
            local cpu = createMachine({
                [0] = 0xED, [1] = opcode,
            }, {
                HL = initialHL,
                BC = 0x0100,
                DE = 0x0200,
                SP = 0x0300,
                AF = 0x0001,
            })
            local registers = cpu:getRegisters()
            expectEqual(cpu:step(), 15, item[3] .. " T-states")
            expectEqual(registers:get16("HL"), expected, item[3] .. " pair decode/result")
            expectEqual(registers:get16("WZ"), 0x4001, item[3] .. " WZ")
        end
    end

    -- ED pair loads/stores use the normal little-endian memory bus and update WZ.
    do
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0x43, [2] = 0x00, [3] = 0x30, -- LD ($3000),BC
            [4] = 0xED, [5] = 0x4B, [6] = 0x00, [7] = 0x30, -- LD BC,($3000)
        }, { BC = 0x1234 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 20, "LD (nn),BC T-states")
        expectEqual(memory[0x3000], 0x34, "LD (nn),BC low byte")
        expectEqual(memory[0x3001], 0x12, "LD (nn),BC high byte")
        expectEqual(registers:get16("WZ"), 0x3001, "LD (nn),BC WZ")
        registers:set16("BC", 0)
        expectEqual(cpu:step(), 20, "LD BC,(nn) T-states")
        expectEqual(registers:get16("BC"), 0x1234, "LD BC,(nn) result")
        expectEqual(registers:get16("WZ"), 0x3001, "LD BC,(nn) WZ")
    end

    -- The ED absolute pair transfer family also includes SP.
    do
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0x73, [2] = 0x00, [3] = 0x31, -- LD ($3100),SP
            [4] = 0xED, [5] = 0x7B, [6] = 0x00, [7] = 0x31, -- LD SP,($3100)
        }, { SP = 0xD123 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 20, "LD (nn),SP T-states")
        expectEqual(memory[0x3100], 0x23, "LD (nn),SP low byte")
        expectEqual(memory[0x3101], 0xD1, "LD (nn),SP high byte")
        expectEqual(registers:get16("WZ"), 0x3101, "LD (nn),SP WZ")
        registers:set16("SP", 0)
        expectEqual(cpu:step(), 20, "LD SP,(nn) T-states")
        expectEqual(registers:get16("SP"), 0xD123, "LD SP,(nn) result")
        expectEqual(registers:get16("WZ"), 0x3101, "LD SP,(nn) WZ")
    end

    -- NEG computes 0-A, including the signed $80 edge case and all flags.
    do
        local cpu = createMachine({ [0] = 0xED, [1] = 0x44 }, { AF = 0x0180 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 8, "NEG T-states")
        expectEqual(registers:get8("A"), 0xFF, "NEG result")
        expectEqual(registers:get8("F"), 0xBB, "NEG flags")
    end

    -- RETI shares the same CPU return/flip-flop restore path; a daisy-chain
    -- peripheral notification is not yet modeled by this core.
    do
        local cpu = createMachine({
            [0] = 0xED, [1] = 0x4D,
            [0xD100] = 0x78, [0xD101] = 0x56,
        }, { SP = 0xD100, IFF1 = false, IFF2 = true })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 14, "RETI T-states")
        expectEqual(registers:get16("PC"), 0x5678, "RETI return address")
        expectEqual(registers:get16("WZ"), 0x5678, "RETI WZ")
        expectEqual(registers.IFF1, true, "RETI restores IFF1")
        expectEqual(registers.IFF2, true, "RETI preserves IFF2")
    end

    -- RETN restores IFF1 from IFF2 and returns through the normal stack.
    do
        local cpu = createMachine({
            [0] = 0xED, [1] = 0x45,
            [0xD000] = 0x34, [0xD001] = 0x12,
        }, { SP = 0xD000, IFF1 = false, IFF2 = true })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 14, "RETN T-states")
        expectEqual(registers:get16("PC"), 0x1234, "RETN return address")
        expectEqual(registers:get16("WZ"), 0x1234, "RETN WZ")
        expectEqual(registers:get16("SP"), 0xD002, "RETN stack pointer")
        expectEqual(registers.IFF1, true, "RETN restores IFF1")
        expectEqual(registers.IFF2, true, "RETN preserves IFF2")
    end

    -- LD I/R,A and LD A,I/R preserve carry; A,I/R set P/V from IFF2.
    do
        local cpu = createMachine({
            [0] = 0xED, [1] = 0x47, -- LD I,A
            [2] = 0xED, [3] = 0x57, -- LD A,I
            [4] = 0xED, [5] = 0x4F, -- LD R,A
            [6] = 0xED, [7] = 0x5F, -- LD A,R
        }, { AF = 0xAB01, IFF2 = true })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 9, "LD I,A T-states")
        expectEqual(registers:get8("I"), 0xAB, "LD I,A result")
        expectEqual(cpu:step(), 9, "LD A,I T-states")
        expectEqual(registers:get8("A"), 0xAB, "LD A,I result")
        expectEqual(registers:get8("F"), 0xAD,
            "LD A,I flags preserve carry and set P/V from IFF2")
        expectEqual(cpu:step(), 9, "LD R,A T-states")
        expectEqual(registers:get8("R"), 0xAB, "LD R,A result")
        expectEqual(cpu:step(), 9, "LD A,R T-states")
        expectEqual(registers:get8("A"), 0xAD,
            "LD A,R sees refresh increments from its ED/opcode fetch")
        expectEqual(registers:get8("F"), 0xAD,
            "LD A,R flags follow IFF2 and preserve carry")
    end

    -- RRD/RLD rotate decimal nibbles between A and (HL), updating flags.
    do
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0x67, -- RRD
            [2] = 0xED, [3] = 0x6F, -- RLD
            [0xC100] = 0x34,
        }, { AF = 0x12C1, HL = 0xC100 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 18, "RRD T-states")
        expectEqual(registers:get8("A"), 0x14, "RRD accumulator result")
        expectEqual(memory[0xC100], 0x23, "RRD memory result")
        expectEqual(registers:get8("F"), 0x05, "RRD flags")
        expectEqual(registers:get16("WZ"), 0xC101, "RRD WZ")

        expectEqual(cpu:step(), 18, "RLD T-states")
        expectEqual(registers:get8("A"), 0x12, "RLD accumulator result")
        expectEqual(memory[0xC100], 0x34, "RLD memory result")
        expectEqual(registers:get8("F"), 0x05, "RLD flags")
    end

    -- ED 77 and ED 7F are documented two-byte NOP aliases.
    do
        local cpu = createMachine({
            [0] = 0xED, [1] = 0x77,
            [2] = 0xED, [3] = 0x7F,
        })
        expectEqual(cpu:step(), 8, "ED 77 NOP alias")
        expectEqual(cpu:step(), 8, "ED 7F NOP alias")
    end

    -- LDIR repeats by rewinding PC until BC reaches zero, then uses 16 T-states.
    do
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xB0,
            [0x2000] = 0x22, [0x2001] = 0x33,
        }, { HL = 0x2000, DE = 0x3000, BC = 0x0002,
            AF = 0x10C1, WZ = 0x4567 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 21, "LDIR repeat T-states")
        expectEqual(memory[0x3000], 0x22, "LDIR first byte")
        expectEqual(registers:get16("PC"), 0, "LDIR rewinds PC")
        expectEqual(registers:get16("BC"), 1, "LDIR decrements byte count")
        expectEqual(registers:get16("HL"), 0x2001, "LDIR increments source")
        expectEqual(registers:get16("DE"), 0x3001, "LDIR increments destination")
        expectEqual(registers:get8("F"), 0xE5, "LDIR intermediate flags")
        expectEqual(registers:get16("WZ"), 0x0001, "LDIR repeat MEMPTR is PC plus one")

        expectEqual(cpu:step(), 16, "LDIR final iteration T-states")
        expectEqual(memory[0x3001], 0x33, "LDIR second byte")
        expectEqual(registers:get16("PC"), 2, "LDIR exits after BC reaches zero")
        expectEqual(registers:get16("BC"), 0, "LDIR completes count")
        expectEqual(registers:get8("F"), 0xE1, "LDIR final flags clear P/V")
        expectEqual(registers:get16("WZ"), 0x0001, "LDIR final iteration preserves repeat MEMPTR")
    end

    -- A terminating LDIR whose first byte completes BC=0 must leave WZ intact.
    do
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xB0,
            [0x2000] = 0xA5,
        }, { HL = 0x2000, DE = 0x3000, BC = 1, WZ = 0x5678 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 16, "LDIR one-byte completion T-states")
        expectEqual(memory[0x3000], 0xA5, "LDIR one-byte copy")
        expectEqual(registers:get16("BC"), 0, "LDIR one-byte count reaches zero")
        expectEqual(registers:get16("PC"), 2, "LDIR one-byte does not repeat")
        expectEqual(registers:get16("WZ"), 0x5678,
            "LDIR without a repeat leaves MEMPTR unchanged")
    end

    -- LDD runs the same transfer in the reverse direction without repeating.
    do
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xA8,
            [0x2001] = 0x40,
        }, { HL = 0x2001, DE = 0x3001, BC = 1, AF = 0x0001, WZ = 0x3456 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 16, "LDD T-states")
        expectEqual(memory[0x3001], 0x40, "LDD copied byte")
        expectEqual(registers:get16("HL"), 0x2000, "LDD decrements source")
        expectEqual(registers:get16("DE"), 0x3000, "LDD decrements destination")
        expectEqual(registers:get16("BC"), 0, "LDD decrements counter")
        expectEqual(registers:get8("F"), 0x01, "LDD preserves carry")
        expectEqual(registers:get16("WZ"), 0x3456, "LDD leaves MEMPTR unchanged")
    end

    -- CPIR searches until a byte matches or BC becomes zero.
    do
        local cpu = createMachine({
            [0] = 0xED, [1] = 0xB1,
            [0x2100] = 0x11, [0x2101] = 0x44,
        }, { HL = 0x2100, BC = 2, AF = 0x44C1 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 21, "CPIR non-match repeat T-states")
        expectEqual(registers:get16("PC"), 0, "CPIR rewinds on non-match")
        expectEqual(registers:get16("HL"), 0x2101, "CPIR advances search pointer")
        expectEqual(registers:get16("BC"), 1, "CPIR decrements count")
        expectEqual(registers:get8("F") ~= 0, true, "CPIR updates compare flags")

        expectEqual(cpu:step(), 16, "CPIR match completion T-states")
        expectEqual(registers:get16("PC"), 2, "CPIR exits on match")
        expectEqual(registers:get16("BC"), 0, "CPIR reaches zero count")
        expectEqual(bit32.band(registers:get8("F"), FLAG.Z), FLAG.Z,
            "CPIR sets Z on matching byte")
        expectEqual(bit32.band(registers:get8("F"), FLAG.PV), 0,
            "CPIR clears P/V when count reaches zero")
        expectEqual(bit32.band(registers:get8("F"), FLAG.C), FLAG.C,
            "CPIR preserves carry")
        expectEqual(registers:get16("WZ"), 0x0002,
            "CPIR final compare increments the previous repeat MEMPTR")
    end

    -- INI uses the original BC value on the I/O address lines and decrements
    -- B only after the byte has been sampled.
    do
        local ioBus = { readAddress = nil, value = 0x80 }
        function ioBus:read(address)
            self.readAddress = address
            return self.value
        end
        function ioBus:write(_, _)
            return true
        end

        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xA2,
        }, { BC = 0x0210, HL = 0xC100 }, ioBus)
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 16, "INI T-states")
        expectEqual(ioBus.readAddress, 0x0210, "INI uses original BC on I/O address bus")
        expectEqual(memory[0xC100], 0x80, "INI stores input byte")
        expectEqual(registers:get16("BC"), 0x0110, "INI decrements B")
        expectEqual(registers:get16("HL"), 0xC101, "INI increments HL")
        expectEqual(registers:get16("WZ"), 0x0211, "INI MEMPTR is original BC plus one")
        expectEqual(registers:get8("F"), 0x06, "INI flags")
    end

    -- INIR repeats while B remains nonzero. Each pass addresses the port with
    -- that iteration's original BC, then decrements B.
    do
        local ioBus = { readAddresses = {}, value = 0x80 }
        function ioBus:read(address)
            table.insert(self.readAddresses, address)
            return self.value
        end
        function ioBus:write(_, _)
            return true
        end

        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xB2,
        }, { BC = 0x0210, HL = 0xC100 }, ioBus)
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 21, "INIR repeated iteration T-states")
        expectEqual(ioBus.readAddresses[1], 0x0210, "INIR first port address uses original BC")
        expectEqual(registers:get16("PC"), 0, "INIR rewinds PC")
        expectEqual(registers:get8("B"), 1, "INIR decrements B")

        expectEqual(cpu:step(), 16, "INIR final iteration T-states")
        expectEqual(ioBus.readAddresses[2], 0x0110, "INIR final port address uses current BC")
        expectEqual(registers:get16("PC"), 2, "INIR exits when B reaches zero")
        expectEqual(registers:get16("HL"), 0xC102, "INIR advances HL twice")
        expectEqual(registers:get16("WZ"), 0x0111, "INIR keeps per-iteration INI MEMPTR rule")
        expectEqual(memory[0xC100], 0x80, "INIR first input byte")
        expectEqual(memory[0xC101], 0x80, "INIR second input byte")
        expectEqual(bit32.band(registers:get8("F"), FLAG.Z), FLAG.Z,
            "INIR sets Z when B becomes zero")
    end

    -- OUTI decrements B after reading (HL), then uses the new B in the port address.
    do
        local ioBus = { writeAddress = nil, writeValue = nil }
        function ioBus:read(_)
            return 0xFF
        end
        function ioBus:write(address, value)
            self.writeAddress = address
            self.writeValue = value
        end

        local cpu = createMachine({
            [0] = 0xED, [1] = 0xA3,
            [0xC100] = 0x7F,
        }, { BC = 0x0210, HL = 0xC100 }, ioBus)
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 16, "OUTI T-states")
        expectEqual(ioBus.writeAddress, 0x0110, "OUTI port address uses decremented B")
        expectEqual(ioBus.writeValue, 0x7F, "OUTI outputs memory byte")
        expectEqual(registers:get16("BC"), 0x0110, "OUTI decrements B")
        expectEqual(registers:get16("HL"), 0xC101, "OUTI increments HL")
        expectEqual(registers:get16("WZ"), 0x0111, "OUTI MEMPTR is decremented BC plus one")
        expectEqual(registers:get8("F"), 0, "OUTI flags")
    end

    -- IND addresses the I/O port with original BC and computes MEMPTR
    -- from original BC minus one; HL and B are then decremented.
    do
        local ioBus = { readAddress = nil, value = 0x01 }
        function ioBus:read(address)
            self.readAddress = address
            return self.value
        end
        function ioBus:write(_, _)
            return true
        end
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xAA,
        }, { BC = 0x0310, HL = 0xC100 }, ioBus)
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 16, "IND T-states")
        expectEqual(ioBus.readAddress, 0x0310, "IND original BC port address")
        expectEqual(memory[0xC100], 0x01, "IND stores sampled byte")
        expectEqual(registers:get16("BC"), 0x0210, "IND decrements B")
        expectEqual(registers:get16("HL"), 0xC0FF, "IND decrements HL")
        expectEqual(registers:get16("WZ"), 0x030F, "IND MEMPTR is original BC minus one")
    end

    -- OUTD uses decremented B on the port address and decremented BC - 1 for MEMPTR.
    do
        local ioBus = { writeAddress = nil, writeValue = nil }
        function ioBus:read(_)
            return 0xFF
        end
        function ioBus:write(address, value)
            self.writeAddress = address
            self.writeValue = value
        end
        local cpu = createMachine({
            [0] = 0xED, [1] = 0xAB,
            [0xC100] = 0x80,
        }, { BC = 0x0310, HL = 0xC100 }, ioBus)
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 16, "OUTD T-states")
        expectEqual(ioBus.writeAddress, 0x0210, "OUTD port address uses decremented B")
        expectEqual(ioBus.writeValue, 0x80, "OUTD outputs sampled memory byte")
        expectEqual(registers:get16("BC"), 0x0210, "OUTD decrements B")
        expectEqual(registers:get16("HL"), 0xC0FF, "OUTD decrements HL")
        expectEqual(registers:get16("WZ"), 0x020F, "OUTD MEMPTR is decremented BC minus one")
    end

    -- OTIR decrements B before each output; each output uses the current
    -- decremented B in the high port-address byte.
    do
        local ioBus = { addresses = {}, values = {} }
        function ioBus:read(_)
            return 0xFF
        end
        function ioBus:write(address, value)
            table.insert(self.addresses, address)
            table.insert(self.values, value)
        end
        local cpu = createMachine({
            [0] = 0xED, [1] = 0xB3,
            [0xC100] = 0x10, [0xC101] = 0x20,
        }, { BC = 0x0210, HL = 0xC100 })
        local registers = cpu:getRegisters()
        cpu.ioBus = ioBus
        expectEqual(cpu:step(), 21, "OTIR repeated iteration T-states")
        expectEqual(ioBus.addresses[1], 0x0110, "OTIR first port address uses decremented B")
        expectEqual(ioBus.values[1], 0x10, "OTIR first output byte")
        expectEqual(registers:get16("BC"), 0x0110, "OTIR decrements B")
        expectEqual(registers:get16("WZ"), 0x0111, "OTIR first-iteration MEMPTR")
        expectEqual(cpu:step(), 16, "OTIR final iteration T-states")
        expectEqual(ioBus.addresses[2], 0x0010, "OTIR second port address uses decremented B")
        expectEqual(ioBus.values[2], 0x20, "OTIR second output byte")
        expectEqual(registers:get16("BC"), 0x0010, "OTIR finishes after B reaches zero")
        expectEqual(registers:get16("WZ"), 0x0011, "OTIR final MEMPTR")
    end

    -- LDDR copies backwards and repeats until BC reaches zero.
    do
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xB8,
            [0x2001] = 0x20, [0x2000] = 0x30,
        }, { HL = 0x2001, DE = 0x3001, BC = 2, AF = 0x0001, WZ = 0x4567 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 21, "LDDR repeated iteration T-states")
        expectEqual(memory[0x3001], 0x20, "LDDR first byte")
        expectEqual(registers:get16("HL"), 0x2000, "LDDR decrements HL")
        expectEqual(registers:get16("DE"), 0x3000, "LDDR decrements DE")
        expectEqual(registers:get16("PC"), 0, "LDDR repeats")
        expectEqual(registers:get16("WZ"), 0x0001, "LDDR repeat MEMPTR is PC plus one")
        expectEqual(cpu:step(), 16, "LDDR final iteration T-states")
        expectEqual(memory[0x3000], 0x30, "LDDR second byte")
        expectEqual(registers:get16("BC"), 0, "LDDR finishes transfer")
        expectEqual(registers:get16("PC"), 2, "LDDR exits repeat")
        expectEqual(registers:get16("WZ"), 0x0001, "LDDR final iteration preserves repeat MEMPTR")
    end

    -- CPDR scans backwards, repeats on mismatch, and stops on a match.
    do
        local cpu = createMachine({
            [0] = 0xED, [1] = 0xB9,
            [0x2101] = 0x11, [0x2100] = 0x44,
        }, { HL = 0x2101, BC = 2, AF = 0x44C1, WZ = 0x5000 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 21, "CPDR mismatch repeat T-states")
        expectEqual(registers:get16("HL"), 0x2100, "CPDR decrements HL")
        expectEqual(registers:get16("BC"), 1, "CPDR decrements BC")
        expectEqual(registers:get16("PC"), 0, "CPDR rewinds PC")
        expectEqual(registers:get16("WZ"), 1, "CPDR repeat MEMPTR")
        expectEqual(cpu:step(), 16, "CPDR match final T-states")
        expectEqual(registers:get16("PC"), 2, "CPDR exits on match")
        expectEqual(registers:get16("BC"), 0, "CPDR finishes count")
        expectEqual(registers:get16("HL"), 0x20FF, "CPDR final pointer")
        expectEqual(bit32.band(registers:get8("F"), FLAG.Z), FLAG.Z,
            "CPDR sets zero on match")
        expectEqual(registers:get16("WZ"), 0, "CPDR final compare MEMPTR")
    end

    -- INDR repeats with the original BC address on each input, decrementing
    -- both B and HL after the sampled byte.
    do
        local ioBus = { readAddresses = {}, value = 0x01 }
        function ioBus:read(address)
            table.insert(self.readAddresses, address)
            return self.value
        end
        function ioBus:write(_, _)
            return true
        end
        local cpu, memory = createMachine({
            [0] = 0xED, [1] = 0xBA,
        }, { BC = 0x0210, HL = 0xC100 }, ioBus)
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 21, "INDR repeat T-states")
        expectEqual(ioBus.readAddresses[1], 0x0210, "INDR first I/O address")
        expectEqual(registers:get16("HL"), 0xC0FF, "INDR decrements HL")
        expectEqual(registers:get16("BC"), 0x0110, "INDR decrements B")
        expectEqual(registers:get16("WZ"), 0x020F, "INDR first MEMPTR")
        expectEqual(cpu:step(), 16, "INDR final T-states")
        expectEqual(ioBus.readAddresses[2], 0x0110, "INDR next I/O address")
        expectEqual(registers:get16("HL"), 0xC0FE, "INDR final HL")
        expectEqual(registers:get16("BC"), 0x0010, "INDR terminates at B zero")
        expectEqual(registers:get16("WZ"), 0x010F, "INDR final MEMPTR")
        expectEqual(memory[0xC100], 0x01, "INDR first stored byte")
        expectEqual(memory[0xC0FF], 0x01, "INDR second stored byte")
    end

    -- OTDR repeats in reverse, using the decremented B for the I/O address
    -- and decremented BC - 1 for MEMPTR.
    do
        local ioBus = { addresses = {}, values = {} }
        function ioBus:read(_)
            return 0xFF
        end
        function ioBus:write(address, value)
            table.insert(self.addresses, address)
            table.insert(self.values, value)
        end
        local cpu = createMachine({
            [0] = 0xED, [1] = 0xBB,
            [0xC100] = 0x10, [0xC0FF] = 0x20,
        }, { BC = 0x0210, HL = 0xC100 })
        local registers = cpu:getRegisters()
        cpu.ioBus = ioBus
        expectEqual(cpu:step(), 21, "OTDR repeat T-states")
        expectEqual(ioBus.addresses[1], 0x0110, "OTDR first port address uses decremented B")
        expectEqual(ioBus.values[1], 0x10, "OTDR first byte")
        expectEqual(registers:get16("HL"), 0xC0FF, "OTDR decrements HL")
        expectEqual(registers:get16("WZ"), 0x010F, "OTDR first MEMPTR")
        expectEqual(cpu:step(), 16, "OTDR final T-states")
        expectEqual(ioBus.addresses[2], 0x0010, "OTDR next port address uses decremented B")
        expectEqual(ioBus.values[2], 0x20, "OTDR second byte")
        expectEqual(registers:get16("BC"), 0x0010, "OTDR finishes when B reaches zero")
        expectEqual(registers:get16("WZ"), 0x000F, "OTDR final MEMPTR")
    end

    -- DD/FD implement the first indexed-register families: pair loads,
    -- arithmetic, high/low byte registers, stack, indirect jump and prefix
    -- substitution rules.
    do
        local cpu = createMachine({
            [0] = 0xDD, [1] = 0x21, [2] = 0x00, [3] = 0x20, -- LD IX,$2000
            [4] = 0xFD, [5] = 0x21, [6] = 0x00, [7] = 0x30, -- LD IY,$3000
            [8] = 0xDD, [9] = 0x23, -- INC IX
            [10] = 0xFD, [11] = 0x2B, -- DEC IY
            [12] = 0xDD, [13] = 0x09, -- ADD IX,BC
            [14] = 0xFD, [15] = 0x19, -- ADD IY,DE
            [16] = 0xDD, [17] = 0x26, [18] = 0x12, -- LD IXH,$12
            [19] = 0xDD, [20] = 0x2E, [21] = 0x34, -- LD IXL,$34
            [22] = 0xFD, [23] = 0x24, -- INC IYH
            [24] = 0xFD, [25] = 0x2D, -- DEC IYL
            [26] = 0xDD, [27] = 0xEB, -- prefix ignored: EX DE,HL
        }, {
            BC = 0x0001,
            DE = 0x0002,
            HL = 0x4567,
            AF = 0x0000,
        })
        local registers = cpu:getRegisters()

        expectEqual(cpu:step(), 14, "LD IX,nn T-states")
        expectEqual(registers:get16("IX"), 0x2000, "LD IX,nn result")
        expectEqual(cpu:step(), 14, "LD IY,nn T-states")
        expectEqual(registers:get16("IY"), 0x3000, "LD IY,nn result")
        expectEqual(cpu:step(), 10, "INC IX T-states")
        expectEqual(registers:get16("IX"), 0x2001, "INC IX result")
        expectEqual(cpu:step(), 10, "DEC IY T-states")
        expectEqual(registers:get16("IY"), 0x2FFF, "DEC IY result")
        expectEqual(cpu:step(), 15, "ADD IX,BC T-states")
        expectEqual(registers:get16("IX"), 0x2002, "ADD IX,BC result")
        expectEqual(registers:get16("WZ"), 0x2002, "ADD IX,BC WZ")
        expectEqual(cpu:step(), 15, "ADD IY,DE T-states")
        expectEqual(registers:get16("IY"), 0x3001, "ADD IY,DE result")
        expectEqual(cpu:step(), 11, "LD IXH,n T-states")
        expectEqual(cpu:step(), 11, "LD IXL,n T-states")
        expectEqual(registers:get16("IX"), 0x1234, "IXH/IXL byte writes")
        expectEqual(cpu:step(), 8, "INC IYH T-states")
        expectEqual(cpu:step(), 8, "DEC IYL T-states")
        expectEqual(registers:get16("IY"), 0x3100, "IYH/IYL byte operations")
        expectEqual(cpu:step(), 8, "DD-prefixed EX DE,HL ignores prefix")
        expectEqual(registers:get16("DE"), 0x4567, "DD EB exchanges DE and HL")
        expectEqual(registers:get16("HL"), 0x0002, "DD EB leaves IX unaffected")
        expectEqual(registers:get16("IX"), 0x1234, "DD EB does not exchange IX")
    end

    -- Indexed memory addressing uses a signed displacement. Immediate stores
    -- consume displacement before data; INC/DEC indexed memory return flags.
    do
        local cpu, memory = createMachine({
            [0] = 0xDD, [1] = 0x21, [2] = 0x00, [3] = 0x20, -- LD IX,$2000
            [4] = 0xDD, [5] = 0x36, [6] = 0xFE, [7] = 0x5A, -- LD (IX-2),$5A
            [8] = 0xFD, [9] = 0x21, [10] = 0x00, [11] = 0x30, -- LD IY,$3000
            [12] = 0xFD, [13] = 0x7E, [14] = 0x02, -- LD A,(IY+2)
            [15] = 0xDD, [16] = 0x34, [17] = 0xFE, -- INC (IX-2)
            [18] = 0xFD, [19] = 0x35, [20] = 0xFF, -- DEC (IY-1)
            [21] = 0xDD, [22] = 0x70, [23] = 0xFD, -- LD (IX-3),B
            [24] = 0xFD, [25] = 0x66, [26] = 0xFF, -- LD H,(IY-1)
            [27] = 0xDD, [28] = 0x74, [29] = 0xFE, -- LD (IX-2),H
        }, {
            BC = 0x7B00,
            AF = 0x0000,
            HL = 0x6600,
        })
        local registers = cpu:getRegisters()
        memory[0x3002] = 0xA5
        memory[0x2FFF] = 0x10

        expectEqual(cpu:step(), 14, "indexed LD IX,nn")
        expectEqual(cpu:step(), 19, "LD (IX+d),n T-states")
        expectEqual(memory[0x1FFE], 0x5A, "LD (IX-2),n result")
        expectEqual(registers:get16("WZ"), 0x1FFE, "LD (IX-2),n WZ")
        expectEqual(cpu:step(), 14, "indexed LD IY,nn")
        expectEqual(cpu:step(), 19, "LD A,(IY+d) T-states")
        expectEqual(registers:get8("A"), 0xA5, "LD A,(IY+2) result")
        expectEqual(cpu:step(), 23, "INC (IX+d) T-states")
        expectEqual(memory[0x1FFE], 0x5B, "INC (IX-2) memory result")
        -- $5B has bit 3 set and bit 5 clear; INC copies X/Y from result.
        expectEqual(registers:get8("F"), 0x08, "INC (IX-2) flags")
        expectEqual(cpu:step(), 23, "DEC (IY+d) T-states")
        expectEqual(memory[0x2FFF], 0x0F, "DEC (IY-1) memory result")
        expectEqual(registers:get8("F"), 0x1A, "DEC (IY-1) flags")
        expectEqual(cpu:step(), 19, "LD (IX+d),B T-states")
        expectEqual(memory[0x1FFD], 0x7B, "LD (IX-3),B result")
        expectEqual(cpu:step(), 19, "LD H,(IY+d) T-states")
        expectEqual(registers:get8("H"), 0x0F,
            "LD H,(IY-1) writes ordinary H, not IYH")
        expectEqual(cpu:step(), 19, "LD (IX+d),H T-states")
        expectEqual(memory[0x1FFE], 0x0F,
            "LD (IX-2),H reads ordinary H when indexed memory participates")
    end

    -- Indexed displacements wrap through the 16-bit address space and
    -- feed normal ALU operations, including the expected Z80 flags.
    do
        local cpu, memory = createMachine({
            [0] = 0xDD, [1] = 0x86, [2] = 0xFE, -- ADD A,(IX-2)
        }, { IX = 0x0001, AF = 0x7F00 })
        local registers = cpu:getRegisters()
        memory[0xFFFF] = 0x01
        expectEqual(cpu:step(), 19, "indexed ALU signed-displacement T-states")
        expectEqual(registers:get8("A"), 0x80,
            "indexed ALU reads after 16-bit address wrap")
        expectEqual(registers:get8("F"), 0x94,
            "indexed ALU flags match ordinary ADD")
        expectEqual(registers:get16("WZ"), 0xFFFF,
            "indexed address calculation wraps and updates WZ")
    end

    do
        local cpu, memory = createMachine({
            [0] = 0xFD, [1] = 0x7E, [2] = 0xFF, -- LD A,(IY-1)
        }, { IY = 0x0000, AF = 0x0000 })
        local registers = cpu:getRegisters()
        memory[0xFFFF] = 0xA5
        expectEqual(cpu:step(), 19, "indexed wraparound load T-states")
        expectEqual(registers:get8("A"), 0xA5,
            "IY-1 reads from FFFF")
        expectEqual(registers:get16("WZ"), 0xFFFF,
            "IY-1 stores wrapped effective address in WZ")
    end

    -- Indexed stack/control instructions and prefix chaining.
    do
        local cpu, memory = createMachine({
            [0] = 0xDD, [1] = 0xE5, -- PUSH IX
            [2] = 0xFD, [3] = 0xE1, -- POP IY
            [4] = 0xDD, [5] = 0xE3, -- EX (SP),IX
            [6] = 0xFD, [7] = 0xF9, -- LD SP,IY
        }, {
            IX = 0x1234,
            IY = 0x0000,
            SP = 0xD000,
        })
        local registers = cpu:getRegisters()
        -- PUSH IX / POP IY are net-neutral for SP; EX (SP),IX then swaps
        -- against this independent word already present at the restored SP.
        memory[0xD000] = 0x78
        memory[0xD001] = 0x56

        expectEqual(cpu:step(), 15, "PUSH IX T-states")
        expectEqual(registers:get16("SP"), 0xCFFE, "PUSH IX SP")
        expectEqual(memory[0xCFFE], 0x34, "PUSH IX low byte")
        expectEqual(memory[0xCFFF], 0x12, "PUSH IX high byte")
        expectEqual(cpu:step(), 14, "POP IY T-states")
        expectEqual(registers:get16("IY"), 0x1234, "POP IY result")
        expectEqual(cpu:step(), 23, "EX (SP),IX T-states")
        expectEqual(registers:get16("IX"), 0x5678, "EX (SP),IX reads stack data")
        expectEqual(memory[0xD000], 0x34, "EX (SP),IX writes low IX byte")
        expectEqual(memory[0xD001], 0x12, "EX (SP),IX writes high IX byte")
        expectEqual(cpu:step(), 10, "LD SP,IY T-states")
        expectEqual(registers:get16("SP"), 0x1234, "LD SP,IY result")
    end

    -- Absolute IX/IY pair loads/stores, ADD IX/IY,rr, and indirect jumps.
    do
        local cpu, memory = createMachine({
            [0] = 0xDD, [1] = 0x21, [2] = 0x00, [3] = 0x10, -- LD IX,$1000
            [4] = 0xDD, [5] = 0x22, [6] = 0x00, [7] = 0x40, -- LD ($4000),IX
            [8] = 0xFD, [9] = 0x2A, [10] = 0x00, [11] = 0x40, -- LD IY,($4000)
            [12] = 0xDD, [13] = 0x39, -- ADD IX,SP
            [14] = 0xFD, [15] = 0x29, -- ADD IY,IY
            [16] = 0xDD, [17] = 0xE9, -- JP (IX)
        }, { SP = 0x0100 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 14, "LD IX,nn before absolute store")
        expectEqual(cpu:step(), 20, "LD (nn),IX T-states")
        expectEqual(memory[0x4000], 0x00, "LD (nn),IX low byte")
        expectEqual(memory[0x4001], 0x10, "LD (nn),IX high byte")
        expectEqual(registers:get16("WZ"), 0x4001, "LD (nn),IX WZ")
        expectEqual(cpu:step(), 20, "LD IY,(nn) T-states")
        expectEqual(registers:get16("IY"), 0x1000, "LD IY,(nn) result")
        expectEqual(registers:get16("WZ"), 0x4001, "LD IY,(nn) WZ")
        expectEqual(cpu:step(), 15, "ADD IX,SP T-states")
        expectEqual(registers:get16("IX"), 0x1100, "ADD IX,SP result")
        expectEqual(cpu:step(), 15, "ADD IY,IY T-states")
        expectEqual(registers:get16("IY"), 0x2000, "ADD IY,IY result")
        expectEqual(cpu:step(), 8, "JP (IX) T-states")
        expectEqual(registers:get16("PC"), 0x1100, "JP (IX) target")
        expectEqual(registers:get16("WZ"), 0x1001,
            "JP (IX) leaves MEMPTR unchanged")
    end

    -- DDCB/FDCB use a signed displacement before the final opcode byte.
    -- The final opcode is not an M1 fetch, so R increments twice, not three.
    do
        local cpu, memory = createMachine({
            [0] = 0xDD, [1] = 0x21, [2] = 0x00, [3] = 0x20, -- LD IX,$2000
            [4] = 0xDD, [5] = 0xCB, [6] = 0x01, [7] = 0x00, -- RLC (IX+1),B
            [8] = 0xFD, [9] = 0x21, [10] = 0x00, [11] = 0x30, -- LD IY,$3000
            [12] = 0xFD, [13] = 0xCB, [14] = 0xFF, [15] = 0x46, -- BIT 0,(IY-1)
            [16] = 0xFD, [17] = 0xCB, [18] = 0xFF, [19] = 0xC0, -- SET 0,(IY-1),B
        }, { BC = 0x1200 })
        local registers = cpu:getRegisters()
        memory[0x2001] = 0x81
        memory[0x2FFF] = 0x00

        expectEqual(cpu:step(), 14, "DDCB fixture LD IX,nn")
        expectEqual(cpu:step(), 23, "DDCB RLC (IX+d),B T-states")
        expectEqual(memory[0x2001], 0x03, "DDCB RLC memory result")
        expectEqual(registers:get8("B"), 0x03, "DDCB RLC register copy")
        expectEqual(registers:get8("F"), 0x05, "DDCB RLC flags")
        expectEqual(registers:get8("R"), 4, "DDCB final opcode is not an M1 fetch")
        expectEqual(registers:get16("WZ"), 0x2001, "DDCB effective address in WZ")

        expectEqual(cpu:step(), 14, "FDCB fixture LD IY,nn")
        expectEqual(cpu:step(), 20, "FDCB BIT (IY+d) T-states")
        expectEqual(memory[0x2FFF], 0x00, "FDCB BIT does not modify memory")
        expectEqual(registers:get8("F"), 0x7D,
            "FDCB BIT flags include H, Z, P/V, X/Y and preserved carry")
        expectEqual(registers:get16("WZ"), 0x2FFF, "FDCB BIT effective address in WZ")

        expectEqual(cpu:step(), 23, "FDCB SET (IY+d),B T-states")
        expectEqual(memory[0x2FFF], 0x01, "FDCB SET memory result")
        expectEqual(registers:get8("B"), 0x01, "FDCB SET register copy")
    end

    -- Walk all 256 DDCB and all 256 FDCB final opcodes. The ALU helpers
    -- provide the result oracle; this integration sweep verifies indexed
    -- opcode fields, memory access, optional register copy, flags and cycles.
    do
        local rotationNames = {
            "RLC", "RRC", "RL", "RR", "SLA", "SRA", "SLL", "SRL",
        }
        local registerNames = { "B", "C", "D", "E", "H", "L", false, "A" }

        for _, prefix in ipairs({ 0xDD, 0xFD }) do
            local indexName = prefix == 0xDD and "IX" or "IY"
            local indexedAddress = prefix == 0xDD and 0x2000 or 0x3000
            local highAddress = math.floor(indexedAddress / 0x100)

            for cbOpcode = 0, 0xFF do
                local group = math.floor(cbOpcode / 0x40)
                local operation = math.floor(cbOpcode / 8) % 8
                local registerCode = cbOpcode % 8
                local initialValue = 0x96
                local initialFlags = 0xC5
                local cpu, memory = createMachine({
                    [0] = prefix, [1] = 0xCB, [2] = 0, [3] = cbOpcode,
                }, {
                    AF = 0x69C5,
                    BC = 0x8123,
                    DE = 0x4455,
                    HL = 0x2000,
                    IX = 0x2000,
                    IY = 0x3000,
                })
                local registers = cpu:getRegisters()
                memory[indexedAddress] = initialValue

                local expectedValue = initialValue
                local expectedFlags = initialFlags
                if group == 0 then
                    expectedValue, expectedFlags = Z80ALU.rotateShift(
                        initialValue, initialFlags, rotationNames[operation + 1]
                    )
                elseif group == 1 then
                    local _, flags = Z80ALU.testBit(
                        initialValue, operation, initialFlags, highAddress
                    )
                    expectedFlags = flags
                elseif group == 2 then
                    expectedValue = Z80ALU.resetBit(initialValue, operation)
                else
                    expectedValue = Z80ALU.setBit(initialValue, operation)
                end

                local cycles = group == 1 and 20 or 23
                expectEqual(cpu:step(), cycles,
                    string.format("%02X CB %02X T-states", prefix, cbOpcode))
                expectEqual(registers:get16("PC"), 4,
                    string.format("%02X CB %02X PC", prefix, cbOpcode))
                expectEqual(registers:get8("R"), 2,
                    string.format("%02X CB %02X refresh count", prefix, cbOpcode))
                expectEqual(registers:get16("WZ"), indexedAddress,
                    string.format("%02X CB %02X WZ", prefix, cbOpcode))
                expectEqual(registers:get8("F"), expectedFlags,
                    string.format("%02X CB %02X flags", prefix, cbOpcode))

                if group == 1 then
                    expectEqual(memory[indexedAddress], initialValue,
                        string.format("%02X CB %02X BIT preserves memory", prefix, cbOpcode))
                else
                    expectEqual(memory[indexedAddress], expectedValue,
                        string.format("%02X CB %02X memory result", prefix, cbOpcode))
                    if registerCode ~= 6 then
                        expectEqual(registers:get8(registerNames[registerCode + 1]),
                            expectedValue,
                            string.format("%02X CB %02X register copy", prefix, cbOpcode))
                    end
                end
            end
        end
    end

    -- A repeated DD/FD sequence uses the last index prefix. An ignored DD
    -- before ED contributes four T-states while preserving ED decoding.
    do
        local cpu = createMachine({
            [0] = 0xDD, [1] = 0xFD, [2] = 0x21,
            [3] = 0x34, [4] = 0x12, -- LD IY,$1234
            [5] = 0xDD, [6] = 0xED, [7] = 0x4A, -- DD ignored; ADC HL,BC
            [8] = 0xDD, [9] = 0x00, -- DD ignored NOP
        }, { BC = 1, HL = 0x0100, AF = 0x0001 })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 18, "repeated DD/FD prefix T-states")
        expectEqual(registers:get16("IY"), 0x1234, "last DD/FD prefix selects IY")
        expectEqual(registers:get16("IX"), 0xFFFF, "earlier DD prefix does not load IX")
        expectEqual(registers:get8("R"), 3, "both prefixes and opcode increment R")
        expectEqual(cpu:step(), 19, "ignored DD before ED T-states")
        expectEqual(registers:get16("HL"), 0x0102, "ignored DD ED executes ADC HL,BC")
        expectEqual(cpu:step(), 8, "ignored DD before NOP T-states")
    end

    -- NMOS Z80 MEMPTR rules distinguish reads from stores through A:
    -- reads increment the full address; stores copy A into the high byte and
    -- increment only the low byte. Pair transfers use full nn+1.
    do
        local cpu, memory = createMachine({
            [0] = 0x02, -- LD (BC),A
            [1] = 0x1A, -- LD A,(DE)
            [2] = 0x32, [3] = 0xFF, [4] = 0x34, -- LD ($34FF),A
            [5] = 0x3A, [6] = 0xFF, [7] = 0x34, -- LD A,($34FF)
            [8] = 0x22, [9] = 0xFF, [10] = 0x34, -- LD ($34FF),HL
            [11] = 0x2A, [12] = 0xFF, [13] = 0x34, -- LD HL,($34FF)
        }, {
            AF = 0x5A00,
            BC = 0x12FF,
            DE = 0x34FF,
            HL = 0xBEEF,
        })
        local registers = cpu:getRegisters()
        memory[0x34FF] = 0xA5
        memory[0x3500] = 0x5C

        expectEqual(cpu:step(), 7, "LD (BC),A MEMPTR T-states")
        expectEqual(memory[0x12FF], 0x5A, "LD (BC),A store")
        expectEqual(registers:get16("WZ"), 0x5A00,
            "LD (BC),A copies A high and increments low address byte")

        expectEqual(cpu:step(), 7, "LD A,(DE) MEMPTR T-states")
        expectEqual(registers:get8("A"), 0xA5, "LD A,(DE) value")
        expectEqual(registers:get16("WZ"), 0x3500,
            "LD A,(DE) increments the full address")

        registers:set8("A", 0x6C)
        expectEqual(cpu:step(), 13, "LD (nn),A MEMPTR T-states")
        expectEqual(memory[0x34FF], 0x6C, "LD (nn),A store")
        expectEqual(registers:get16("WZ"), 0x6C00,
            "LD (nn),A copies A high and increments low address byte")

        expectEqual(cpu:step(), 13, "LD A,(nn) MEMPTR T-states")
        expectEqual(registers:get8("A"), 0x6C, "LD A,(nn) value")
        expectEqual(registers:get16("WZ"), 0x3500,
            "LD A,(nn) increments the full address")

        registers:set16("HL", 0xBEEF)
        expectEqual(cpu:step(), 16, "LD (nn),HL MEMPTR T-states")
        expectEqual(registers:get16("WZ"), 0x3500,
            "LD (nn),HL MEMPTR is nn plus one")
        expectEqual(cpu:step(), 16, "LD HL,(nn) MEMPTR T-states")
        expectEqual(registers:get16("HL"), 0xBEEF,
            "LD HL,(nn) reads the little-endian word")
        expectEqual(registers:get16("WZ"), 0x3500,
            "LD HL,(nn) MEMPTR is nn plus one")
    end

    -- Conditional JP/CALL load MEMPTR with nn even when the condition fails.
    do
        local cpu = createMachine({
            [0] = 0xC2, [1] = 0x34, [2] = 0x12, -- JP NZ,$1234
            [3] = 0xC4, [4] = 0x78, [5] = 0x56, -- CALL NZ,$5678
        }, { AF = 0x0040, SP = 0xD000, WZ = 0xAAAA })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 10, "JP NZ,nn not-taken T-states")
        expectEqual(registers:get16("PC"), 3, "JP NZ,nn not taken")
        expectEqual(registers:get16("WZ"), 0x1234,
            "JP cc,nn updates MEMPTR when not taken")

        expectEqual(cpu:step(), 10, "CALL NZ,nn not-taken T-states")
        expectEqual(registers:get16("PC"), 6, "CALL NZ,nn not taken")
        expectEqual(registers:get16("SP"), 0xD000, "CALL NZ,nn does not push")
        expectEqual(registers:get16("WZ"), 0x5678,
            "CALL cc,nn updates MEMPTR when not taken")
    end

    -- JP (HL) does not alter MEMPTR on NMOS Z80; a BIT (HL) immediately
    -- afterward can therefore still observe the preceding latch value.
    do
        local cpu = createMachine({
            [0] = 0xE9, -- JP (HL)
        }, { HL = 0x1234, WZ = 0xABCD })
        local registers = cpu:getRegisters()
        expectEqual(cpu:step(), 4, "JP (HL) T-states")
        expectEqual(registers:get16("PC"), 0x1234, "JP (HL) target")
        expectEqual(registers:get16("WZ"), 0xABCD,
            "JP (HL) leaves MEMPTR unchanged")
    end

    -- Reserved ED encodings execute as two-byte, 8-T-state NOPs on the
    -- NMOS Z80. Include the unused slots between block-instruction families.
    do
        local reservedRanges = {
            { 0x00, 0x3F },
            { 0x80, 0x9F },
            { 0xA4, 0xA7 },
            { 0xAC, 0xAF },
            { 0xB4, 0xB7 },
            { 0xBC, 0xBF },
            { 0xC0, 0xFF },
        }
        for _, range in ipairs(reservedRanges) do
            for opcode = range[1], range[2] do
                local cpu = createMachine({
                    [0] = 0xED, [1] = opcode,
                }, { AF = 0x55AA, BC = 0x1234, DE = 0x5678,
                    HL = 0x9ABC, SP = 0xD000 })
                local registers = cpu:getRegisters()
                expectEqual(cpu:step(), 8,
                    string.format("ED %02X reserved NOP T-states", opcode))
                expectEqual(registers:get16("PC"), 2,
                    string.format("ED %02X reserved NOP length", opcode))
                expectEqual(registers:get8("R"), 2,
                    string.format("ED %02X reserved NOP refresh count", opcode))
                expectEqual(registers:get16("BC"), 0x1234,
                    string.format("ED %02X reserved NOP preserves BC", opcode))
                expectEqual(registers:get16("HL"), 0x9ABC,
                    string.format("ED %02X reserved NOP preserves HL", opcode))
            end
        end
    end

    return true
end

return { run = run }
