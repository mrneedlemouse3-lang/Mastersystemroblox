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

local SCREEN_WIDTH = 256
local SCREEN_HEIGHT = 192
local TILE_SIZE = 8
local TILE_BYTES = 32
local NAME_TABLE_COLUMNS = 32
local NAME_TABLE_ROWS = 28
local NAME_TABLE_ROW_BYTES = NAME_TABLE_COLUMNS * 2
local BACKDROP_PALETTE_BASE = 16

local function filledLine(fillValue)
    local line = table.create and table.create(SCREEN_WIDTH, fillValue) or {}
    if not table.create then
        for x = 1, SCREEN_WIDTH do
            line[x] = fillValue
        end
    end
    return line
end

local function getBit(value, bitIndex)
    return math.floor(value / (2 ^ bitIndex)) % 2
end

function VDP:isMode4Enabled()
    return bit32.band(self.registers[1], 0x04) ~= 0
end

function VDP:isDisplayEnabled()
    return bit32.band(self.registers[2], 0x40) ~= 0
end

function VDP:getNameTableBaseAddress()
    return bit32.band(self.registers[3], 0x0E) * 0x400
end

function VDP:getBackdropPaletteIndex()
    return BACKDROP_PALETTE_BASE + bit32.band(self.registers[8], 0x0F)
end

function VDP:_readNameTableEntry(tileX, tileY)
    local base = self:getNameTableBaseAddress()
    local address = base + tileY * NAME_TABLE_ROW_BYTES + tileX * 2
    local low = self.vram[(address % VRAM_SIZE) + 1]
    local high = self.vram[((address + 1) % VRAM_SIZE) + 1]
    return low + high * 0x100
end

function VDP:_readMode4Pixel(tileIndex, pixelX, pixelY)
    local patternAddress = tileIndex * TILE_BYTES + pixelY * 4
    local bitIndex = 7 - pixelX
    local color = 0

    for plane = 0, 3 do
        local planeByte = self.vram[patternAddress + plane + 1]
        color = color + getBit(planeByte, bitIndex) * (2 ^ plane)
    end

    return color
end

-- Renders one 256-pixel background scanline for the standard 192-line Mode 4.
-- Returns palette indices (0-31) and a per-pixel background-priority mask.
-- Sprite composition is a separate future stage; color zero remains transparent
-- to sprites even when the tile's priority bit is set.
function VDP:renderBackgroundLine(scanline)
    assertIntegerInRange(scanline, 0, SCREEN_HEIGHT - 1, "Mode 4 scanline")
    assert(self:isMode4Enabled(), "Mode 4 rendering requires VDP register 0 bit 2")

    local backdropIndex = self:getBackdropPaletteIndex()
    local pixels = filledLine(backdropIndex)
    local priority = filledLine(false)

    if not self:isDisplayEnabled() then
        return pixels, priority
    end

    local register0 = self.registers[1]
    local horizontalScroll = self.registers[9]
    local verticalScroll = self.registers[10]
    local horizontalScrollLocked = bit32.band(register0, 0x40) ~= 0
        and scanline < 16

    if horizontalScrollLocked then
        horizontalScroll = 0
    end

    local fineScroll = horizontalScroll % TILE_SIZE
    local hideLeftColumn = bit32.band(register0, 0x20) ~= 0
    local verticalScrollLocked = bit32.band(register0, 0x80) ~= 0

    local cachedTileX = -1
    local cachedTileY = -1
    local cachedLocalY = -1
    local cachedColors = {}
    local cachedPriority = {}
    local cachedTileAttributes = 0

    for screenX = 0, SCREEN_WIDTH - 1 do
        if not (hideLeftColumn and screenX < TILE_SIZE)
            and not (fineScroll > 0 and screenX < fineScroll) then
            local sourceX = (screenX - horizontalScroll) % SCREEN_WIDTH
            local sourceY = scanline
            if not (verticalScrollLocked and screenX >= 24 * TILE_SIZE) then
                sourceY = (scanline + verticalScroll) % (NAME_TABLE_ROWS * TILE_SIZE)
            end

            local tileX = math.floor(sourceX / TILE_SIZE)
            local tileY = math.floor(sourceY / TILE_SIZE)
            local localX = sourceX % TILE_SIZE
            local localY = sourceY % TILE_SIZE

            if tileX ~= cachedTileX or tileY ~= cachedTileY then
                cachedTileX = tileX
                cachedTileY = tileY
                cachedTileAttributes = self:_readNameTableEntry(tileX, tileY)
                cachedLocalY = -1
            end

            if localY ~= cachedLocalY then
                local attributes = cachedTileAttributes
                local tileIndex = bit32.band(attributes, 0x01FF)
                local horizontalFlip = bit32.band(attributes, 0x0200) ~= 0
                local verticalFlip = bit32.band(attributes, 0x0400) ~= 0
                local paletteBase = bit32.band(attributes, 0x0800) ~= 0 and 16 or 0
                local tilePriority = bit32.band(attributes, 0x1000) ~= 0
                local patternRow = verticalFlip and (7 - localY) or localY
                local patternAddress = tileIndex * TILE_BYTES + patternRow * 4
                local plane0 = self.vram[patternAddress + 1]
                local plane1 = self.vram[patternAddress + 2]
                local plane2 = self.vram[patternAddress + 3]
                local plane3 = self.vram[patternAddress + 4]

                for pixelX = 0, 7 do
                    local patternX = horizontalFlip and (7 - pixelX) or pixelX
                    local bitIndex = 7 - patternX
                    local color = getBit(plane0, bitIndex)
                        + getBit(plane1, bitIndex) * 2
                        + getBit(plane2, bitIndex) * 4
                        + getBit(plane3, bitIndex) * 8
                    cachedColors[pixelX + 1] = paletteBase + color
                    cachedPriority[pixelX + 1] = tilePriority and color ~= 0
                end
                cachedLocalY = localY
            end

            pixels[screenX + 1] = cachedColors[localX + 1]
            priority[screenX + 1] = cachedPriority[localX + 1]
        end
    end

    return pixels, priority
end

function VDP:renderBackgroundFrame()
    assert(self:isMode4Enabled(), "Mode 4 rendering requires VDP register 0 bit 2")
    local framePixels = table.create and table.create(SCREEN_HEIGHT) or {}
    local framePriority = table.create and table.create(SCREEN_HEIGHT) or {}

    for scanline = 0, SCREEN_HEIGHT - 1 do
        local pixels, priority = self:renderBackgroundLine(scanline)
        framePixels[scanline + 1] = pixels
        framePriority[scanline + 1] = priority
    end

    return framePixels, framePriority
end

-- Returns expanded 8-bit RGB channels for one of the 32 CRAM palette entries.
function VDP:getPaletteRGB(paletteIndex)
    assertIntegerInRange(paletteIndex, 0, CRAM_SIZE - 1, "Palette index")
    local packed = self.cram[paletteIndex + 1]
    local red = bit32.band(packed, 0x03)
    local green = bit32.band(bit32.rshift(packed, 2), 0x03)
    local blue = bit32.band(bit32.rshift(packed, 4), 0x03)
    return red * 85, green * 85, blue * 85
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
