-- Deterministic tests for the Sega Master System VDP CPU-facing state.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Core = ReplicatedStorage:WaitForChild("Gearsystem"):WaitForChild("Core")
local VDP = require(Core:WaitForChild("VDP"))
local IOPortBus = require(Core:WaitForChild("IOPortBus"))
local Z80CPU = require(Core:WaitForChild("Z80CPU"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function makeSystem(program)
    local memory = {}
    for address, value in pairs(program) do
        memory[address] = value
    end

    local memoryBus = {}
    function memoryBus:read(address)
        return memory[address % 0x10000] or 0x00
    end
    function memoryBus:write(address, value)
        memory[address % 0x10000] = value % 0x100
        return true
    end

    local ports = IOPortBus.new()
    local vdp = VDP.new()
    vdp:mapToIOBus(ports)
    local cpu = Z80CPU.new(memoryBus, nil, ports)
    return cpu, vdp, ports
end

local function writeCommand(ports, address, code)
    ports:write(0x00BF, address % 0x100)
    ports:write(0x00BF, math.floor(address / 0x100) + code * 0x40)
end

local function run()
    -- VDP allocates independent VRAM, CRAM and eleven hardware registers.
    do
        local vdp = VDP.new()
        expectEqual(vdp:readVRAM(0), 0, "VRAM reset value")
        expectEqual(vdp:readVRAM(0x3FFF), 0, "VRAM final byte reset")
        expectEqual(vdp:readCRAM(0), 0, "CRAM reset value")
        expectEqual(vdp:getRegister(0), 0, "VDP register reset value")
        expectEqual(vdp:getSnapshot().address, 0, "VDP address reset")
    end

    -- The first control byte immediately updates the low address byte
    -- and leaves the command sequence pending until the second byte.
    do
        local vdp = VDP.new()
        vdp:writeControl(0x56)
        expectEqual(vdp:getSnapshot().address, 0x0056,
            "first control byte updates low address")
        expectEqual(vdp:getSnapshot().controlLatchPending, true,
            "first control byte arms command latch")
    end

    -- Control command selects a 14-bit VRAM write address and writes bytes.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        writeCommand(ports, 0x1234, 1)
        expectEqual(vdp:getSnapshot().address, 0x1234, "VRAM write command address")
        ports:write(0x00BE, 0xA5)
        ports:write(0x00BE, 0x5A)
        expectEqual(vdp:readVRAM(0x1234), 0xA5, "VRAM first write")
        expectEqual(vdp:readVRAM(0x1235), 0x5A, "VRAM sequential write")
        expectEqual(vdp:getSnapshot().address, 0x1236, "VRAM auto increment")
    end

    -- VRAM reads use the hardware read-ahead buffer.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        writeCommand(ports, 0x0230, 1)
        ports:write(0x00BE, 0x11)
        ports:write(0x00BE, 0x22)
        ports:write(0x00BE, 0x33)

        writeCommand(ports, 0x0230, 0)
        expectEqual(ports:read(0x00BE), 0x11, "buffered VRAM read first byte")
        expectEqual(ports:read(0x00BE), 0x22, "buffered VRAM read second byte")
        expectEqual(ports:read(0x00BE), 0x33, "buffered VRAM read third byte")
    end

    -- The VRAM address wraps at 16 KiB.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        writeCommand(ports, 0x3FFF, 1)
        ports:write(0x00BE, 0xC1)
        expectEqual(vdp:getSnapshot().address, 0, "VRAM address wraps after $3FFF")
        ports:write(0x00BE, 0xC2)
        expectEqual(vdp:readVRAM(0), 0xC2, "wrapped VRAM write")
    end

    -- SMS data-port writes work after a VRAM-read command, target the
    -- already-incremented address and load the read-ahead buffer.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        writeCommand(ports, 0x1000, 1)
        ports:write(0x00BE, 0x11)
        ports:write(0x00BE, 0x22)
        writeCommand(ports, 0x1000, 0)
        expectEqual(vdp:getSnapshot().address, 0x1001,
            "read command prefetch increments address")
        ports:write(0x00BE, 0x77)
        expectEqual(vdp:readVRAM(0x1001), 0x77,
            "data write after read command still writes VRAM")
        expectEqual(ports:read(0x00BE), 0x77,
            "SMS data write updates read-ahead buffer")
    end

    -- A register-write command also loads the internal address register;
    -- subsequent data-port writes still target VRAM at that address.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        ports:write(0x00BF, 0xE5)
        ports:write(0x00BF, 0x81) -- R1 = $E5, internal VRAM address = $01E5
        expectEqual(vdp:getRegister(1), 0xE5, "register command data")
        expectEqual(vdp:getSnapshot().address, 0x01E5,
            "register command also updates address")
        ports:write(0x00BE, 0x6A)
        expectEqual(vdp:readVRAM(0x01E5), 0x6A,
            "data write after register command targets VRAM")
    end

    -- CRAM writes are 6-bit values and address only the 32-byte color RAM.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        writeCommand(ports, 0x001F, 3)
        ports:write(0x00BE, 0xFF)
        expectEqual(vdp:readCRAM(0x1F), 0x3F, "CRAM stores six color bits")
        expectEqual(vdp:getSnapshot().address, 0x0020, "CRAM address increments")
        ports:write(0x00BE, 0x82)
        expectEqual(vdp:readCRAM(0), 0x02, "CRAM wraps low five address bits")
    end

    -- Register write command stores the first byte in R0-R10 only.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        ports:write(0x00BF, 0xE5)
        ports:write(0x00BF, 0x80)
        expectEqual(vdp:getRegister(0), 0xE5, "register zero control write")
        ports:write(0x00BF, 0x20)
        ports:write(0x00BF, 0x8A)
        expectEqual(vdp:getRegister(10), 0x20, "register ten control write")
        ports:write(0x00BF, 0x77)
        ports:write(0x00BF, 0x8B)
        expectEqual(vdp:getRegister(10), 0x20, "unimplemented register index ignored")
    end

    -- Status read reports frame/sprite flags, clears them and drops control latch.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        vdp:setFrameInterruptPending(true)
        vdp:setSpriteOverflow()
        vdp:setSpriteCollision(true)

        expectEqual(ports:read(0x00BF), 0xE0, "VDP status flags")
        expectEqual(vdp:isFrameInterruptPending(), false, "status read clears frame pending")
        expectEqual(vdp:readStatus(), 0, "status flags clear after read")
    end

    -- Frame interrupt output requires the register-one enable bit.
    do
        local vdp = VDP.new()
        vdp:setFrameInterruptPending(true)
        expectEqual(vdp:isInterruptLineAsserted(), false, "frame interrupt disabled")
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        ports:write(0x00BF, 0x20)
        ports:write(0x00BF, 0x81)
        expectEqual(vdp:isInterruptLineAsserted(), true, "frame interrupt enabled")
        ports:read(0x00BF)
        expectEqual(vdp:isInterruptLineAsserted(), false, "status read deasserts frame interrupt")
    end

    -- VDP VBlank pending plus R1.IE0 drives the CPU's level-sensitive
    -- INT line; reading status deasserts it before a later interrupt window.
    do
        local memoryBus = {}
        function memoryBus:read(_)
            return 0x00
        end
        function memoryBus:write(_, _)
            return true
        end

        local ports = IOPortBus.new()
        local vdp = VDP.new()
        vdp:mapToIOBus(ports)
        local cpu = Z80CPU.new(memoryBus, {
            IFF1 = true,
            IFF2 = true,
            interruptMode = 0,
        }, ports)

        ports:write(0x00BF, 0x20)
        ports:write(0x00BF, 0x81) -- Enable frame interrupts in R1.
        vdp:setFrameInterruptPending(true)
        vdp:syncCPUInterrupt(cpu)
        expectEqual(cpu:isINTLineAsserted(), true, "VDP asserts Z80 INT line")
        expectEqual(cpu:step(), 13, "VDP INT accepted by Z80")
        expectEqual(cpu:getRegisters():get16("PC"), 0x0038,
            "VDP INT uses SMS RST $38 vector")

        expectEqual(ports:read(0x00BF), 0x80, "status read reports VBlank")
        vdp:syncCPUInterrupt(cpu)
        expectEqual(cpu:isINTLineAsserted(), false, "status read lowers Z80 INT line")
        cpu:getRegisters():set16("PC", 0)
        cpu:getRegisters():setInterruptFlipFlops(true, true)
        expectEqual(cpu:step(), 4, "cleared VDP line does not cause a stale INT")
        expectEqual(cpu:getRegisters():get16("PC"), 1, "CPU resumes normal instruction fetch")
    end

    -- The real Z80 IN/OUT path can write a VDP VRAM byte through $BE/$BF.
    do
        local cpu, vdp = makeSystem({
            [0] = 0x3E, [1] = 0x34, -- LD A,$34
            [2] = 0xD3, [3] = 0xBF, -- OUT ($BF),A - low address
            [4] = 0x3E, [5] = 0x52, -- LD A,$52
            [6] = 0xD3, [7] = 0xBF, -- OUT ($BF),A - VRAM write command
            [8] = 0x3E, [9] = 0xA5, -- LD A,$A5
            [10] = 0xD3, [11] = 0xBE, -- OUT ($BE),A - VRAM data
        })
        for _ = 1, 6 do
            cpu:step()
        end
        expectEqual(vdp:readVRAM(0x1234), 0xA5, "CPU writes VDP VRAM through I/O bus")
    end

    -- Data access and status reads cancel a partially written control command.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        ports:write(0x00BF, 0x34)
        ports:read(0x00BF) -- clears the control latch
        ports:write(0x00BF, 0x12)
        expectEqual(vdp:getSnapshot().controlLatchPending, true,
            "status read resets two-byte control sequence")
        ports:write(0x00BE, 0xA0) -- data access also clears it
        expectEqual(vdp:getSnapshot().controlLatchPending, false,
            "data write cancels incomplete control sequence")
    end

    return true
end

return { run = run }
