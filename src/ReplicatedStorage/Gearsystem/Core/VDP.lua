--[[
    Gearsystem Core - Sega Master System VDP access/state core

    This module models the VDP's CPU-visible state and port protocol:
    16 KiB VRAM, 32-byte CRAM, registers 0-10, the two-byte control latch,
    VRAM read-ahead, command modes and status/interrupt flags.

    Scanline timing, rendering, sprites and automatic frame interrupt
    generation are deliberately outside this first hardware slice.
]]
local VDP = {}
VDP.__index = VDP

local VRAM_SIZE = 0x4000
local CRAM_SIZE = 0x20
local REGISTER_COUNT = 11
local DATA_PORT = 0xBE
local CONTROL_PORT = 0xBF

local MODE_VRAM_READ = 0
local MODE_VRAM_WRITE = 1
local MODE_REGISTER_WRITE = 2
local MODE_CRAM_WRITE = 3

local function assertIntegerInRange(value, minimum, maximum, label)
    assert(type(value) == "number" and value % 1 == 0
        and value >= minimum and value <= maximum,
        string.format("%s must be an integer from %d to %d", label, minimum, maximum))
    return value
end

local function createFilledArray(length, value)
    local result = table.create and table.create(length, value) or {}
    if not table.create then
        for index = 1, length do
            result[index] = value
        end
    end
    return result
end

function VDP.new()
    local self = setmetatable({}, VDP)
    self:reset()
    return self
end

function VDP:reset()
    self.vram = createFilledArray(VRAM_SIZE, 0)
    self.cram = createFilledArray(CRAM_SIZE, 0)
    self.registers = createFilledArray(REGISTER_COUNT, 0)
    self.address = 0
    self.accessCode = MODE_VRAM_READ
    self.readBuffer = 0
    self.controlLatch = nil
    self.frameInterruptPending = false
    self.spriteOverflow = false
    self.spriteCollision = false
end

function VDP:_incrementAddress()
    self.address = (self.address + 1) % VRAM_SIZE
end

function VDP:_prefetchVRAM()
    self.readBuffer = self.vram[self.address + 1]
    self:_incrementAddress()
end

function VDP:readData()
    local value = self.readBuffer
    self:_prefetchVRAM()
    self.controlLatch = nil
    return value
end

function VDP:writeData(value)
    value = assertIntegerInRange(value, 0, 0xFF, "VDP data")

    if self.accessCode == MODE_CRAM_WRITE then
        self.cram[(self.address % CRAM_SIZE) + 1] = value % 0x40
    else
        -- SMS hardware writes VRAM in read, write and register-command modes.
        -- The read-ahead buffer is updated by writes on the SMS VDP.
        self.vram[self.address + 1] = value
        self.readBuffer = value
    end

    self:_incrementAddress()
    self.controlLatch = nil
end

function VDP:writeControl(value)
    value = assertIntegerInRange(value, 0, 0xFF, "VDP control")

    if self.controlLatch == nil then
        self.controlLatch = value
        -- The first control byte updates the low address byte immediately.
        self.address = math.floor(self.address / 0x100) * 0x100 + value
        return
    end

    local firstByte = self.controlLatch
    self.controlLatch = nil
    local mode = math.floor(value / 0x40) % 4

    self.address = ((value % 0x40) * 0x100 + firstByte) % VRAM_SIZE
    self.accessCode = mode

    if mode == MODE_REGISTER_WRITE then
        local registerIndex = value % 0x10
        if registerIndex < REGISTER_COUNT then
            self.registers[registerIndex + 1] = firstByte
        end
        return
    end

    if mode == MODE_VRAM_READ then
        self:_prefetchVRAM()
    end
end

function VDP:readStatus()
    local status = 0
    if self.frameInterruptPending then
        status = status + 0x80
    end
    if self.spriteOverflow then
        status = status + 0x40
    end
    if self.spriteCollision then
        status = status + 0x20
    end

    self.frameInterruptPending = false
    self.spriteOverflow = false
    self.spriteCollision = false
    self.controlLatch = nil
    return status
end

function VDP:setFrameInterruptPending(pending)
    assert(type(pending) == "boolean", "Frame interrupt state must be boolean")
    self.frameInterruptPending = pending
end

function VDP:isFrameInterruptPending()
    return self.frameInterruptPending
end

function VDP:isInterruptLineAsserted()
    local interruptEnabled = bit32.band(self.registers[2], 0x20) ~= 0
    return self.frameInterruptPending and interruptEnabled
end

function VDP:syncCPUInterrupt(cpu)
    assert(type(cpu) == "table", "VDP requires a CPU instance")
    assert(type(cpu.setInterruptLine) == "function",
        "CPU must implement setInterruptLine(asserted, dataBusByte)")
    cpu:setInterruptLine(self:isInterruptLineAsserted(), 0xFF)
end

function VDP:setSpriteOverflow()
    self.spriteOverflow = true
end

function VDP:setSpriteCollision(collision)
    assert(type(collision) == "boolean", "Sprite collision state must be boolean")
    self.spriteCollision = collision
end

function VDP:getRegister(registerIndex)
    assertIntegerInRange(registerIndex, 0, REGISTER_COUNT - 1, "VDP register")
    return self.registers[registerIndex + 1]
end

function VDP:readVRAM(address)
    assertIntegerInRange(address, 0, VRAM_SIZE - 1, "VRAM address")
    return self.vram[address + 1]
end

function VDP:readCRAM(address)
    assertIntegerInRange(address, 0, CRAM_SIZE - 1, "CRAM address")
    return self.cram[address + 1]
end

function VDP:mapToIOBus(ioBus)
    assert(type(ioBus) == "table", "VDP requires an I/O port bus")
    assert(type(ioBus.mapPort) == "function", "I/O bus must implement mapPort(port, handler)")
    assert(self.ioBus == nil, "VDP is already mapped to an I/O bus")

    ioBus:mapPort(DATA_PORT, {
        read = function()
            return self:readData()
        end,
        write = function(_, _, _, value)
            self:writeData(value)
        end,
    })
    ioBus:mapPort(CONTROL_PORT, {
        read = function()
            return self:readStatus()
        end,
        write = function(_, _, _, value)
            self:writeControl(value)
        end,
    })

    self.ioBus = ioBus
    return true
end

function VDP:getSnapshot()
    return {
        address = self.address,
        accessCode = self.accessCode,
        readBuffer = self.readBuffer,
        controlLatchPending = self.controlLatch ~= nil,
        frameInterruptPending = self.frameInterruptPending,
        interruptLineAsserted = self:isInterruptLineAsserted(),
        spriteOverflow = self.spriteOverflow,
        spriteCollision = self.spriteCollision,
    }
end

return VDP
