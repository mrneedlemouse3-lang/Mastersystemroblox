--[[
    Gearsystem Core - Sega Master System VDP access/state core

    This module models the VDP's CPU-visible state and port protocol:
    16 KiB VRAM, 32-byte CRAM, registers 0-10, the two-byte control latch,
    VRAM read-ahead, command modes and status/interrupt flags.

    Mode 4 background/sprite rendering and an aggregate NTSC/PAL scanline
    clock are provided. VINT/HINT use rounded T-state offsets; HCounter phase
    and TH latch are modeled against this aggregate clock. Exact TH write
    phase, wait states and M-cycle interrupt acceptance remain pending.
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

local VIDEO_REGIONS = {
    ntsc = {
        tStatesPerScanline = 228,
        scanlinesPerFrame = 262,
        vCounterWrapLine = 219,
        vCounterWrapValue = 0xD5,
    },
    pal = {
        tStatesPerScanline = 230,
        scanlinesPerFrame = 313,
        vCounterWrapLine = 243,
        vCounterWrapValue = 0xBA,
    },
}

-- Measured SMS event phases converted from the master clock to Z80 T-states.
-- 607/3 ~= 202.3 T-states for VINT and 608/3 ~= 202.7 for HINT.
-- The CPU core still executes whole instructions, so these are clocked
-- peripheral events, not yet cycle-accurate interrupt acceptance.
local VINT_TSTATE_OFFSET = 202
local HINT_TSTATE_OFFSET = 203


local function createFilledArray(length, value)
    local result = table.create and table.create(length, value) or {}
    if not table.create then
        for index = 1, length do
            result[index] = value
        end
    end
    return result
end

function VDP.new(options)
    options = options or {}
    assert(type(options) == "table", "VDP options must be a table")
    local hardwareProfile = options.hardwareProfile or "sms2"
    assert(hardwareProfile == "sms1" or hardwareProfile == "sms2",
        "VDP hardwareProfile must be 'sms1' or 'sms2'")
    local region = options.region or "ntsc"
    assert(VIDEO_REGIONS[region] ~= nil, "VDP region must be 'ntsc' or 'pal'")

    local self = setmetatable({}, VDP)
    self.hardwareProfile = hardwareProfile
    self.region = region
    self.timing = VIDEO_REGIONS[region]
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
    self.lineInterruptPending = false
    self.frameVerticalScroll = 0
    self.spriteOverflow = false
    self.spriteOverflowIndex = nil
    self.spriteCollision = false
    self.scanline = 0
    self.tStatesIntoScanline = 0
    self.frameCount = 0
    self.lineCounter = 0
    self.hblankProcessed = false
    self.timingActive = false
    self.hCounterLatchValue = 0
    self.hCounterLatchValid = false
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
    self.lineInterruptPending = false
    self.spriteOverflow = false
    self.spriteOverflowIndex = nil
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
    local frameInterruptEnabled = bit32.band(self.registers[2], 0x20) ~= 0
    local lineInterruptEnabled = bit32.band(self.registers[1], 0x10) ~= 0
    return (self.frameInterruptPending and frameInterruptEnabled)
        or (self.lineInterruptPending and lineInterruptEnabled)
end

function VDP:syncCPUInterrupt(cpu)
    assert(type(cpu) == "table", "VDP requires a CPU instance")
    assert(type(cpu.setInterruptLine) == "function",
        "CPU must implement setInterruptLine(asserted, dataBusByte)")
    cpu:setInterruptLine(self:isInterruptLineAsserted(), 0xFF)
end

function VDP:setSpriteOverflow(spriteIndex)
    self.spriteOverflow = true
    if self.spriteOverflowIndex == nil and spriteIndex ~= nil then
        self.spriteOverflowIndex = assertIntegerInRange(spriteIndex, 0, 63, "Overflow sprite index")
    end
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

    ioBus:mapPort(0x7E, {
        read = function()
            return self:readVCounter()
        end,
    })
    ioBus:mapPort(0x7F, {
        read = function()
            return self:readHCounter()
        end,
    })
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

function VDP:beginFrame()
    -- SMS samples vertical scroll at the start of the active frame.
    self.frameVerticalScroll = self.registers[10]
end

function VDP:getTStatesPerScanline()
    return self.timing.tStatesPerScanline
end

function VDP:getScanlinesPerFrame()
    return self.timing.scanlinesPerFrame
end

function VDP:getScanline()
    return self.scanline
end

function VDP:readVCounter()
    if self.scanline < self.timing.vCounterWrapLine then
        return self.scanline
    end
    return self.timing.vCounterWrapValue + self.scanline - self.timing.vCounterWrapLine
end

-- The SMS H counter presents 171 two-dot counts per 342-dot scanline.
-- Its visible byte runs E9..FF, wraps to 00, then runs through 93.
-- Scale against the configured line length so PAL follows the current
-- region-specific aggregate clock until per-M-cycle timing is implemented.
function VDP:getCurrentHCounter()
    local count = math.floor(
        self.tStatesIntoScanline * 171 / self.timing.tStatesPerScanline
    )
    count = math.min(count, 170)

    if count < 23 then
        return 0xE9 + count
    end
    return count - 23
end

-- Either controller TH pin transition captures the current counter. The
-- Machine clock is still instruction-granular, so capture timing is bounded
-- by the last completed VDP advance rather than the exact OUT M-cycle.
function VDP:latchHCounter()
    self.hCounterLatchValue = self:getCurrentHCounter()
    self.hCounterLatchValid = true
    return self.hCounterLatchValue
end

function VDP:readHCounter()
    -- Reset/unlatched reads return a deterministic zero placeholder. Real
    -- peripheral timing and power-on latch state still need hardware tests.
    return self.hCounterLatchValue
end

function VDP:_processRasterCounter()
    if self.hblankProcessed or self.scanline > SCREEN_HEIGHT then
        return
    end

    if self.lineCounter == 0 then
        -- Underflow on active lines asserts HINT. The first VBlank line is
        -- counted but cannot generate a raster interrupt (R10 $C0-$FF range).
        if self.scanline < SCREEN_HEIGHT then
            self.lineInterruptPending = true
        end
        self.lineCounter = self.registers[11]
    else
        self.lineCounter = self.lineCounter - 1
    end
    self.hblankProcessed = true
end

function VDP:_completeScanline()
    self.scanline = self.scanline + 1
    self.hblankProcessed = false

    if self.scanline > SCREEN_HEIGHT
        and self.scanline < self.timing.scanlinesPerFrame then
        -- R10 is reloaded throughout vertical blanking.
        self.lineCounter = self.registers[11]
    end

    if self.scanline >= self.timing.scanlinesPerFrame then
        self.scanline = 0
        self.frameCount = self.frameCount + 1
        self:beginFrame()
    end
end

-- Advances the VDP clock in Z80 T-states. VINT and HINT are generated at
-- measured positions inside their scanlines (rounded to whole Z80 T-states).
-- If a CPU is supplied, its level-sensitive INT line is synchronized at the
-- end of this budget; interrupt acceptance is still instruction-granular.
function VDP:advanceTStates(tStateCount, cpu)
    assert(type(tStateCount) == "number" and tStateCount % 1 == 0
        and tStateCount >= 0, "VDP T-state advance must be a non-negative integer")

    if tStateCount > 0 and not self.timingActive then
        self.timingActive = true
        self.lineCounter = self.registers[11]
        self:beginFrame()
    end

    local remaining = tStateCount
    local completedLines = 0
    local lineLength = self.timing.tStatesPerScanline
    while remaining > 0 do
        local nextEvent = lineLength
        if self.scanline <= SCREEN_HEIGHT and not self.hblankProcessed then
            nextEvent = math.min(nextEvent, HINT_TSTATE_OFFSET)
        end
        if self.scanline == SCREEN_HEIGHT and not self.frameInterruptPending then
            nextEvent = math.min(nextEvent, VINT_TSTATE_OFFSET)
        end

        local consumed = math.min(remaining, nextEvent - self.tStatesIntoScanline)
        self.tStatesIntoScanline = self.tStatesIntoScanline + consumed
        remaining = remaining - consumed

        if self.scanline == SCREEN_HEIGHT
            and not self.frameInterruptPending
            and self.tStatesIntoScanline >= VINT_TSTATE_OFFSET then
            self.frameInterruptPending = true
        end
        if self.scanline <= SCREEN_HEIGHT
            and not self.hblankProcessed
            and self.tStatesIntoScanline >= HINT_TSTATE_OFFSET then
            self:_processRasterCounter()
        end

        if self.tStatesIntoScanline == lineLength then
            self.tStatesIntoScanline = 0
            self:_completeScanline()
            completedLines = completedLines + 1
        end
    end

    if cpu ~= nil then
        self:syncCPUInterrupt(cpu)
    end

    return completedLines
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
    -- R7 selects the border/backdrop color from the second CRAM bank.
    -- Registers are stored at index (hardware register number + 1), so R7
    -- lives at array index 8; index 7 is R6 (sprite pattern table select).
    return BACKDROP_PALETTE_BASE + bit32.band(self.registers[8], 0x0F)
end

function VDP:_readNameTableEntry(tileX, tileY)
    local base = self:getNameTableBaseAddress()
    local address = base + tileY * NAME_TABLE_ROW_BYTES + tileX * 2
    local low = self.vram[(address % VRAM_SIZE) + 1]
    local high = self.vram[((address + 1) % VRAM_SIZE) + 1]
    return low + high * 0x100
end

-- Renders one 256-pixel background scanline for the standard 192-line Mode 4.
-- Returns palette indices (0-31) and a per-pixel background-priority mask.
-- Color zero remains transparent to sprites even when the tile's priority bit is set.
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
    local verticalScroll = self.frameVerticalScroll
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
    if not self.timingActive then
        self:beginFrame()
    end
    local framePixels = table.create and table.create(SCREEN_HEIGHT) or {}
    local framePriority = table.create and table.create(SCREEN_HEIGHT) or {}

    for scanline = 0, SCREEN_HEIGHT - 1 do
        local pixels, priority = self:renderBackgroundLine(scanline)
        framePixels[scanline + 1] = pixels
        framePriority[scanline + 1] = priority
    end

    return framePixels, framePriority
end

local SPRITE_COUNT = 64
local SPRITE_LIMIT_PER_LINE = 8
local SPRITE_Y_TERMINATOR = 0xD0
local SPRITE_ATTRIBUTE_X_TABLE_OFFSET = 0x80

function VDP:getSpriteAttributeTableBaseAddress()
    return bit32.band(self.registers[6], 0x7E) * 0x80
end

function VDP:_getSpritePatternBaseAddress()
    return bit32.band(self.registers[7], 0x04) ~= 0 and 0x2000 or 0
end

local function spriteTopFromY(rawY)
    local top = rawY + 1
    if top >= 0xF0 then
        top = top - 0x100
    end
    return top
end

local function decodeSpritePatternRow(vram, patternAddress)
    local plane0 = vram[patternAddress + 1]
    local plane1 = vram[patternAddress + 2]
    local plane2 = vram[patternAddress + 3]
    local plane3 = vram[patternAddress + 4]
    local colors = {}

    for x = 0, 7 do
        local bitIndex = 7 - x
        colors[x + 1] = getBit(plane0, bitIndex)
            + getBit(plane1, bitIndex) * 2
            + getBit(plane2, bitIndex) * 4
            + getBit(plane3, bitIndex) * 8
    end

    return colors
end

-- Returns sprite palette indices for one scanline. Index 0 means transparent;
-- opaque sprite colors map to CRAM indices 17-31. Earlier SAT entries have
-- higher drawing priority. The returned metadata describes line evaluation.
function VDP:renderSpriteLine(scanline)
    assertIntegerInRange(scanline, 0, SCREEN_HEIGHT - 1, "Sprite scanline")
    local spritePixels = filledLine(0)
    if not self:isMode4Enabled() then
        return spritePixels, {
            selectedSpriteCount = 0,
            overflow = false,
            overflowIndex = nil,
            collision = false,
        }
    end

    local register0 = self.registers[1]
    local register1 = self.registers[2]
    local spriteHeight = bit32.band(register1, 0x02) ~= 0 and 16 or 8
    local magnificationY = bit32.band(register1, 0x01) ~= 0 and 2 or 1
    local displayedHeight = spriteHeight * magnificationY
    local spriteShift = bit32.band(register0, 0x08) ~= 0 and 8 or 0
    local leftColumnMasked = bit32.band(register0, 0x20) ~= 0
    local displayEnabled = self:isDisplayEnabled()
    local tableBase = self:getSpriteAttributeTableBaseAddress()
    local patternBase = self:_getSpritePatternBaseAddress()

    local selected = {}
    local overflowIndex = nil
    for spriteIndex = 0, SPRITE_COUNT - 1 do
        local rawY = self.vram[(tableBase + spriteIndex) % VRAM_SIZE + 1]
        if rawY == SPRITE_Y_TERMINATOR then
            break
        end

        local top = spriteTopFromY(rawY)
        local spriteLine = scanline - top
        if spriteLine >= 0 and spriteLine < displayedHeight then
            if #selected == SPRITE_LIMIT_PER_LINE then
                overflowIndex = spriteIndex
                self:setSpriteOverflow(spriteIndex)
                break
            end

            local attributeAddress = tableBase + SPRITE_ATTRIBUTE_X_TABLE_OFFSET
                + spriteIndex * 2
            local x = self.vram[(attributeAddress % VRAM_SIZE) + 1] - spriteShift
            local pattern = self.vram[((attributeAddress + 1) % VRAM_SIZE) + 1]
            table.insert(selected, {
                x = x,
                pattern = pattern,
                spriteLine = math.floor(spriteLine / magnificationY),
            })
        end
    end

    -- SMS1 revisions only magnify the horizontal dimension of the first
    -- four sprites in the line buffer; SMS2/GG revisions magnify all eight.
    -- Vertical magnification remains active for all selected sprites.
    if not displayEnabled then
        return spritePixels, {
            selectedSpriteCount = #selected,
            overflow = overflowIndex ~= nil,
            overflowIndex = overflowIndex,
            collision = false,
        }
    end

    local occupied = filledLine(false)
    local collision = false
    -- Draw from the highest index toward zero; earlier SAT entries overwrite
    -- later ones and therefore retain the highest visible sprite priority.
    for selectedIndex = #selected, 1, -1 do
        local sprite = selected[selectedIndex]
        local magnificationX = magnificationY
        if self.hardwareProfile == "sms1" and selectedIndex > 4 then
            magnificationX = 1
        end

        local tileIndex = sprite.pattern
        local lineInSprite = sprite.spriteLine
        if spriteHeight == 16 then
            tileIndex = bit32.band(tileIndex, 0xFE) + math.floor(lineInSprite / 8)
            lineInSprite = lineInSprite % 8
        end

        local patternAddress = patternBase + tileIndex * TILE_BYTES + lineInSprite * 4
        local colors = decodeSpritePatternRow(self.vram, patternAddress)
        for sourceX = 0, 7 do
            local color = colors[sourceX + 1]
            if color ~= 0 then
                local destinationX = sprite.x + sourceX * magnificationX
                for repeatX = 0, magnificationX - 1 do
                    local screenX = destinationX + repeatX
                    if screenX >= 0 and screenX < SCREEN_WIDTH then
                        local index = screenX + 1
                        if occupied[index] then
                            collision = true
                        else
                            occupied[index] = true
                        end

                        -- R0 bit 5 masks the leftmost display column. Sprite
                        -- evaluation/collision still occurs behind the mask.
                        if not (leftColumnMasked and screenX < TILE_SIZE) then
                            spritePixels[index] = 16 + color
                        end
                    end
                end
            end
        end
    end

    if collision then
        self:setSpriteCollision(true)
    end

    return spritePixels, {
        selectedSpriteCount = #selected,
        overflow = overflowIndex ~= nil,
        overflowIndex = overflowIndex,
        collision = collision,
    }
end

-- Renders background and sprites into one Mode 4 palette-index frame.
-- Background-priority pixels cover sprites; transparent sprite pixels reveal
-- the background. Timing/scanline side effects are still driven externally.
function VDP:renderFrame()
    local background, backgroundPriority = self:renderBackgroundFrame()
    local frame = table.create and table.create(SCREEN_HEIGHT) or {}

    for scanline = 0, SCREEN_HEIGHT - 1 do
        local spritePixels = self:renderSpriteLine(scanline)
        local composedLine = table.create and table.create(SCREEN_WIDTH) or {}
        for x = 1, SCREEN_WIDTH do
            local spritePixel = spritePixels[x]
            if spritePixel ~= 0 and not backgroundPriority[scanline + 1][x] then
                composedLine[x] = spritePixel
            else
                composedLine[x] = background[scanline + 1][x]
            end
        end
        frame[scanline + 1] = composedLine
    end

    return frame, backgroundPriority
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
        hardwareProfile = self.hardwareProfile,
        readBuffer = self.readBuffer,
        controlLatchPending = self.controlLatch ~= nil,
        frameInterruptPending = self.frameInterruptPending,
        lineInterruptPending = self.lineInterruptPending,
        interruptLineAsserted = self:isInterruptLineAsserted(),
        region = self.region,
        scanline = self.scanline,
        vCounter = self:readVCounter(),
        hCounter = self:getCurrentHCounter(),
        hCounterLatched = self.hCounterLatchValue,
        hCounterLatchValid = self.hCounterLatchValid,
        tStatesIntoScanline = self.tStatesIntoScanline,
        tStatesPerScanline = self.timing.tStatesPerScanline,
        vintTStateOffset = VINT_TSTATE_OFFSET,
        hintTStateOffset = HINT_TSTATE_OFFSET,
        hblankProcessed = self.hblankProcessed,
        scanlinesPerFrame = self.timing.scanlinesPerFrame,
        frameCount = self.frameCount,
        lineCounter = self.lineCounter,
        spriteOverflow = self.spriteOverflow,
        spriteOverflowIndex = self.spriteOverflowIndex,
        spriteCollision = self.spriteCollision,
    }
end

return VDP
