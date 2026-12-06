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

local function writeRegister(ports, registerIndex, value)
    ports:write(0x00BF, value)
    ports:write(0x00BF, 0x80 + registerIndex)
end

local function writeVRAM(ports, address, bytes)
    writeCommand(ports, address, 1)
    for _, value in ipairs(bytes) do
        ports:write(0x00BE, value)
    end
end

local function setupMode4()
    local vdp = VDP.new()
    local ports = IOPortBus.new()
    vdp:mapToIOBus(ports)
    writeRegister(ports, 0, 0x04) -- Mode 4
    writeRegister(ports, 1, 0x40) -- Display enabled
    writeRegister(ports, 2, 0x0E) -- Name table at $3800
    writeRegister(ports, 7, 0x03) -- Backdrop = sprite palette color 3
    return vdp, ports
end

local function setSpriteTable(ports, yPositions, xAndPatterns)
    writeRegister(ports, 5, 0x7E) -- SAT at $3F00
    writeVRAM(ports, 0x3F00, yPositions)
    writeVRAM(ports, 0x3F80, xAndPatterns)
end

local function run()
    -- The SMS H counter exposes the E9..FF, 00..93 sequence at port $7F.
    -- A TH pin transition captures the current byte until the next edge.
    do
        local hCounter = VDP.new()
        expectEqual(hCounter:getCurrentHCounter(), 0xE9,
            "H counter begins at the horizontal-sync range")
        expectEqual(hCounter:readHCounter(), 0x00,
            "unlatched H counter returns its deterministic reset value")
        expectEqual(hCounter:getSnapshot().hCounterLatchValid, false,
            "reset H counter has no captured TH edge")

        hCounter:advanceTStates(30)
        expectEqual(hCounter:getCurrentHCounter(), 0xFF,
            "H counter reaches FF before the first wrap")
        hCounter:advanceTStates(1)
        expectEqual(hCounter:getCurrentHCounter(), 0x00,
            "H counter wraps FF to 00")
        hCounter:advanceTStates(196)
        expectEqual(hCounter:getCurrentHCounter(), 0x93,
            "H counter reaches 93 at the end of the line")
        hCounter:advanceTStates(1)
        expectEqual(hCounter:getCurrentHCounter(), 0xE9,
            "H counter reloads E9 at the next scanline")

        local ioBus = IOPortBus.new()
        hCounter:mapToIOBus(ioBus)
        local captured = hCounter:latchHCounter()
        expectEqual(captured, 0xE9, "TH edge captures current H counter")
        hCounter:advanceTStates(64)
        expectEqual(hCounter:readHCounter(), captured,
            "H counter remains frozen after latch")
        expectEqual(ioBus:read(0x007F), captured,
            "CPU reads the captured H counter at $7F")
        hCounter:latchHCounter()
        expectEqual(hCounter:readHCounter(), hCounter:getCurrentHCounter(),
            "a later TH edge replaces the old H counter latch")

        local palCounter = VDP.new({ region = "pal" })
        palCounter:advanceTStates(31)
        expectEqual(palCounter:getCurrentHCounter(), 0x00,
            "PAL phase scales across the configured 230-T-state line")
    end

    -- Verify every one of the 171 horizontal counter positions, not only
    -- the visible wrap points. Each two-dot count lasts at least one CPU
    -- T-state; integer T-state sampling exposes the modeled count sequence.
    do
        local sweep = VDP.new()
        local previousTState = 0
        for count = 0, 170 do
            local targetTState = math.ceil(count * 228 / 171)
            sweep:advanceTStates(targetTState - previousTState)
            local expected = count < 23 and (0xE9 + count) or (count - 23)
            expectEqual(sweep:getCurrentHCounter(), expected,
                string.format("complete H-counter sequence position %d", count))
            previousTState = targetTState
        end
    end

    -- R7 selects the backdrop from CRAM bank two; R8 remains horizontal
    -- scroll and must not alter the selected border/backdrop color.
    do
        local vdp, ports = setupMode4()
        expectEqual(vdp:getBackdropPaletteIndex(), 19,
            "R7 selects backdrop color in second palette")
        writeRegister(ports, 8, 0x0F)
        expectEqual(vdp:getBackdropPaletteIndex(), 19,
            "R8 horizontal scroll does not change backdrop")
        writeRegister(ports, 6, 0x04) -- Select sprite patterns from VRAM bank 1.
        expectEqual(vdp:getBackdropPaletteIndex(), 19,
            "R6 sprite pattern base does not change backdrop")
        writeRegister(ports, 7, 0x05)
        expectEqual(vdp:getBackdropPaletteIndex(), 21,
            "changing R7 changes backdrop palette index")
    end

    -- Mode 4 decodes four bitplanes into 4-bit pixel palette indices.
    do
        local vdp, ports = setupMode4()
        writeVRAM(ports, 0x0020, {
            0x80, 0x40, 0x20, 0x10, -- first four pixels are 1,2,4,8
        })
        writeVRAM(ports, 0x3800, { 0x01, 0x00 }) -- tile 1 at map (0,0)

        local pixels, priority = vdp:renderBackgroundLine(0)
        expectEqual(#pixels, 256, "Mode 4 line width")
        expectEqual(pixels[1], 1, "Mode 4 plane 0")
        expectEqual(pixels[2], 2, "Mode 4 plane 1")
        expectEqual(pixels[3], 4, "Mode 4 plane 2")
        expectEqual(pixels[4], 8, "Mode 4 plane 3")
        expectEqual(pixels[5], 0, "Mode 4 transparent-index background color")
        expectEqual(priority[1], false, "ordinary tile has no sprite priority")
    end

    -- Name table flags implement horizontal/vertical flip, palette and priority.
    do
        local vdp, ports = setupMode4()
        local tileBytes = {}
        for row = 0, 7 do
            local plane0 = row == 0 and 0x80 or 0
            local plane1 = row == 0 and 0x01 or (row == 7 and 0x80 or 0)
            table.insert(tileBytes, plane0)
            table.insert(tileBytes, plane1)
            table.insert(tileBytes, 0)
            table.insert(tileBytes, 0)
        end
        writeVRAM(ports, 0x0020, tileBytes)

        -- Tile 1, horizontally flipped, from sprite palette with priority.
        local flippedAttributes = 0x0001 + 0x0200 + 0x0800 + 0x1000
        writeVRAM(ports, 0x3800, {
            flippedAttributes % 0x100, math.floor(flippedAttributes / 0x100),
        })
        -- Tile 1, vertically flipped, at column 1.
        local verticalAttributes = 0x0001 + 0x0400
        writeVRAM(ports, 0x3802, {
            verticalAttributes % 0x100, math.floor(verticalAttributes / 0x100),
        })

        local pixels, priority = vdp:renderBackgroundLine(0)
        expectEqual(pixels[1], 18, "horizontal flip reads rightmost source pixel")
        expectEqual(pixels[8], 17, "horizontal flip reads leftmost source pixel")
        expectEqual(priority[1], true, "nonzero priority tile hides sprites")
        expectEqual(priority[2], false, "color zero remains transparent to sprites")
        expectEqual(pixels[9], 2, "vertical flip reads source row seven")
    end

    -- Horizontal scroll wraps the name table and exposes a blank fine-scroll
    -- region at the left edge when the low three scroll bits are nonzero.
    do
        local vdp, ports = setupMode4()
        local solidTile0, solidTile1, solidTile2 = {}, {}, {}
        for row = 0, 7 do
            for _ = 1, 4 do
                table.insert(solidTile0, 0xFF) -- color 1
                table.insert(solidTile1, 0xFF) -- color 2
                table.insert(solidTile2, 0xFF) -- color 3
            end
        end
        -- Set plane bytes precisely: tiles 0, 1, 2 use colors 1, 2 and 3.
        for row = 0, 7 do
            solidTile0[row * 4 + 1] = 0xFF
            solidTile0[row * 4 + 2] = 0
            solidTile0[row * 4 + 3] = 0
            solidTile0[row * 4 + 4] = 0
            solidTile1[row * 4 + 1] = 0
            solidTile1[row * 4 + 2] = 0xFF
            solidTile1[row * 4 + 3] = 0
            solidTile1[row * 4 + 4] = 0
            solidTile2[row * 4 + 1] = 0xFF
            solidTile2[row * 4 + 2] = 0xFF
            solidTile2[row * 4 + 3] = 0
            solidTile2[row * 4 + 4] = 0
        end
        writeVRAM(ports, 0x0000, solidTile0)
        writeVRAM(ports, 0x0020, solidTile1)
        writeVRAM(ports, 0x0040, solidTile2)

        -- Row 0 uses tile 1 in column 0 and tile 2 in column 31.
        writeVRAM(ports, 0x3800, { 1, 0 })
        writeVRAM(ports, 0x383E, { 2, 0 })

        writeRegister(ports, 8, 8)
        local scrolled = vdp:renderBackgroundLine(0)
        expectEqual(scrolled[1], 3, "horizontal scroll wraps from column 31")

        writeRegister(ports, 8, 7)
        local fineScrolled = vdp:renderBackgroundLine(0)
        expectEqual(fineScrolled[1], 19, "fine scroll blank uses backdrop")
        expectEqual(fineScrolled[7], 19, "fine scroll blank width")
        expectEqual(fineScrolled[8], 2, "fine scroll resumes at source pixel zero")
    end

    -- Vertical scroll wraps at 224 lines; R0 can lock vertical scroll in
    -- the rightmost eight output columns.
    do
        local vdp, ports = setupMode4()
        local row0, row1 = {}, {}
        for row = 0, 7 do
            for _ = 1, 4 do
                table.insert(row0, 0xFF)
                table.insert(row0, 0)
                table.insert(row0, 0)
                table.insert(row0, 0)
                table.insert(row1, 0)
                table.insert(row1, 0xFF)
                table.insert(row1, 0)
                table.insert(row1, 0)
            end
        end
        writeVRAM(ports, 0x0000, row0)
        writeVRAM(ports, 0x0020, row1)
        -- Entire row 0 selects tile 0; row 1 selects tile 1.
        local mapRow0, mapRow1 = {}, {}
        for column = 0, 31 do
            table.insert(mapRow0, 0)
            table.insert(mapRow0, 0)
            table.insert(mapRow1, 1)
            table.insert(mapRow1, 0)
        end
        writeVRAM(ports, 0x3800, mapRow0)
        writeVRAM(ports, 0x3840, mapRow1)

        writeRegister(ports, 9, 8)
        vdp:beginFrame()
        local scrolled, unmaskedPriority = vdp:renderBackgroundLine(0)
        expectEqual(scrolled[1], 2, "vertical scroll selects next tile row")
        expectEqual(unmaskedPriority[1], false, "vertical scroll priority default")

        writeRegister(ports, 9, 0)
        local scrollStillLatched = vdp:renderBackgroundLine(0)
        expectEqual(scrollStillLatched[1], 2,
            "R9 updates do not change vertical scroll during active frame")
        vdp:beginFrame()
        local nextFrame = vdp:renderBackgroundLine(0)
        expectEqual(nextFrame[1], 1, "new vertical scroll takes effect next frame")

        writeRegister(ports, 9, 8)
        vdp:beginFrame()
        writeRegister(ports, 0, 0x84) -- Mode 4 + vertical scroll lock right 8 columns.
        local locked = vdp:renderBackgroundLine(0)
        expectEqual(locked[1], 2, "vertical scroll remains active on left side")
        expectEqual(locked[193], 1, "rightmost eight columns ignore vertical scroll")

        writeRegister(ports, 9, 0)
        vdp:beginFrame()
        writeRegister(ports, 0, 0x44) -- Mode 4 + horizontal scroll lock top two rows.
        writeRegister(ports, 8, 7)
        local topLine = vdp:renderBackgroundLine(0)
        expectEqual(topLine[1], 1, "top two rows ignore horizontal scroll")
        local lowerLine = vdp:renderBackgroundLine(16)
        expectEqual(lowerLine[1], 19, "horizontal scroll applies below top two rows")
    end

    -- Left column masking, display blanking, RGB expansion and full-frame shape.
    do
        local vdp, ports = setupMode4()
        writeRegister(ports, 0, 0x24) -- Mode 4 + left column blank.
        local masked = vdp:renderBackgroundLine(0)
        for x = 1, 8 do
            expectEqual(masked[x], 19, "left column uses backdrop palette")
        end
        expectEqual(masked[9], 0, "pixels after left column are visible")

        writeRegister(ports, 1, 0x00)
        local blank = vdp:renderBackgroundLine(0)
        expectEqual(blank[1], 19, "display blanked to backdrop")
        expectEqual(blank[256], 19, "blank line spans full output width")

        vdp.cram[4] = 0x3B -- R=3, G=2, B=3.
        local red, green, blue = vdp:getPaletteRGB(3)
        expectEqual(red, 255, "CRAM red expansion")
        expectEqual(green, 170, "CRAM green expansion")
        expectEqual(blue, 255, "CRAM blue expansion")

        writeRegister(ports, 1, 0x40)
        local frame, framePriority = vdp:renderBackgroundFrame()
        expectEqual(#frame, 192, "rendered frame height")
        expectEqual(#frame[1], 256, "rendered frame width")
        expectEqual(#framePriority, 192, "priority frame height")
    end

    -- Mode 4 sprites use the split SAT layout, Y+1 positioning, 8x8
    -- patterns and the second CRAM palette.
    do
        local vdp, ports = setupMode4()
        local spritePattern = {}
        for row = 0, 7 do
            table.insert(spritePattern, 0xFF) -- plane 0: color 1 across row
            table.insert(spritePattern, 0)
            table.insert(spritePattern, 0)
            table.insert(spritePattern, 0)
        end
        writeVRAM(ports, 0x0020, spritePattern)
        setSpriteTable(ports, { 0xFF, 0xD0 }, { 10, 1 })

        local spritePixels, details = vdp:renderSpriteLine(0)
        expectEqual(details.selectedSpriteCount, 1, "one sprite selected")
        expectEqual(spritePixels[11], 17, "sprite uses palette entry 17")
        expectEqual(spritePixels[18], 17, "sprite spans eight horizontal pixels")
        expectEqual(spritePixels[10], 0, "sprite leaves preceding pixel transparent")
        expectEqual(vdp:getSnapshot().spriteCollision, false,
            "single sprite does not collide")
    end

    -- R1 selects 8x16 sprites; the tile number is forced even and the next
    -- tile supplies the bottom half. R1 bit 0 magnifies pixels twofold.
    do
        local vdp, ports = setupMode4()
        writeRegister(ports, 1, 0x42) -- Display + 8x16 sprites.
        local lowerTile = {}
        for row = 0, 7 do
            table.insert(lowerTile, row == 0 and 0x80 or 0)
            table.insert(lowerTile, row == 0 and 0x01 or 0)
            table.insert(lowerTile, 0)
            table.insert(lowerTile, 0)
        end
        writeVRAM(ports, 0x0060, lowerTile) -- Pattern 3; even pattern 2 selects it as lower tile.
        setSpriteTable(ports, { 0xFF, 0xD0 }, { 32, 3 })
        local lowerHalf = vdp:renderSpriteLine(8)
        expectEqual(lowerHalf[33], 17, "8x16 sprite selects second pattern tile")
        expectEqual(lowerHalf[40], 18, "8x16 lower tile decodes bitplane one")

        writeRegister(ports, 1, 0x41) -- Display + 2x magnification.
        local magnifiedPattern = {}
        for row = 0, 7 do
            table.insert(magnifiedPattern, row == 0 and 0x80 or 0)
            table.insert(magnifiedPattern, 0)
            table.insert(magnifiedPattern, 0)
            table.insert(magnifiedPattern, 0)
        end
        writeVRAM(ports, 0x0020, magnifiedPattern)
        setSpriteTable(ports, { 0xFF, 0xD0 }, { 40, 1 })
        local magnified = vdp:renderSpriteLine(0)
        expectEqual(magnified[41], 17, "magnified sprite first horizontal pixel")
        expectEqual(magnified[42], 17, "magnified sprite duplicates horizontal pixel")
        local magnifiedNextLine = vdp:renderSpriteLine(1)
        expectEqual(magnifiedNextLine[41], 17, "magnified sprite duplicates vertical line")
    end

    -- SMS1 and SMS2 use different horizontal magnification behavior:
    -- the first four line-buffer sprites expand in SMS1; SMS2 expands all eight.
    do
        local function makeZoomPattern(vdp, ports)
            local pattern = {}
            for row = 0, 7 do
                table.insert(pattern, 0xFF)
                table.insert(pattern, 0)
                table.insert(pattern, 0)
                table.insert(pattern, 0)
            end
            writeVRAM(ports, 0x0020, pattern)
        end

        local sms1 = VDP.new({ hardwareProfile = "sms1" })
        local sms1Ports = IOPortBus.new()
        sms1:mapToIOBus(sms1Ports)
        writeRegister(sms1Ports, 0, 0x04)
        writeRegister(sms1Ports, 1, 0x41)
        makeZoomPattern(sms1, sms1Ports)
        setSpriteTable(sms1Ports,
            { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xD0 },
            { 8, 1, 24, 1, 40, 1, 56, 1, 72, 1 })
        local sms1Pixels = sms1:renderSpriteLine(0)
        expectEqual(sms1Pixels[9], 17, "SMS1 first sprite starts at X=8")
        expectEqual(sms1Pixels[10], 17, "SMS1 first sprite is horizontally magnified")
        expectEqual(sms1Pixels[73], 17, "SMS1 fifth sprite begins at X=72")
        expectEqual(sms1Pixels[81], 0, "SMS1 fifth sprite is not horizontally magnified")

        local sms2 = VDP.new({ hardwareProfile = "sms2" })
        local sms2Ports = IOPortBus.new()
        sms2:mapToIOBus(sms2Ports)
        writeRegister(sms2Ports, 0, 0x04)
        writeRegister(sms2Ports, 1, 0x41)
        makeZoomPattern(sms2, sms2Ports)
        setSpriteTable(sms2Ports,
            { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xD0 },
            { 8, 1, 24, 1, 40, 1, 56, 1, 72, 1 })
        local sms2Pixels = sms2:renderSpriteLine(0)
        expectEqual(sms2Pixels[81], 17, "SMS2 fifth sprite is horizontally magnified")
    end

    -- R6 bit 2 switches sprite pattern lookup from VRAM $0000 to $2000.
    do
        local vdp, ports = setupMode4()
        local firstBank, secondBank = {}, {}
        for row = 0, 7 do
            table.insert(firstBank, 0xFF) -- color 1
            table.insert(firstBank, 0)
            table.insert(firstBank, 0)
            table.insert(firstBank, 0)

            table.insert(secondBank, 0)
            table.insert(secondBank, 0xFF) -- color 2
            table.insert(secondBank, 0)
            table.insert(secondBank, 0)
        end
        writeVRAM(ports, 0x0020, firstBank)
        writeVRAM(ports, 0x2020, secondBank)
        setSpriteTable(ports, { 0xFF, 0xD0 }, { 10, 1 })

        local defaultPattern = vdp:renderSpriteLine(0)
        expectEqual(defaultPattern[11], 17, "R6 default selects first pattern bank")

        writeRegister(ports, 6, 0x04)
        local upperPattern = vdp:renderSpriteLine(0)
        expectEqual(upperPattern[11], 18, "R6 bit 2 selects upper pattern bank")
    end

    -- R0 bit 5 blanks sprite output in the left column while preserving
    -- sprite evaluation and opaque-pixel collision detection behind the mask.
    do
        local vdp, ports = setupMode4()
        writeRegister(ports, 0, 0x24)
        local pattern = {}
        for row = 0, 7 do
            table.insert(pattern, 0xFF)
            table.insert(pattern, 0)
            table.insert(pattern, 0)
            table.insert(pattern, 0)
        end
        writeVRAM(ports, 0x0020, pattern)
        setSpriteTable(ports, { 0xFF, 0xD0 }, { 6, 1 })
        local pixels = vdp:renderSpriteLine(0)
        expectEqual(pixels[7], 0, "left column hides sprite pixel at X=6")
        expectEqual(pixels[8], 0, "left column hides sprite pixel at X=7")
        expectEqual(pixels[9], 17, "sprite output returns after left column mask")
    end

    -- Sprite overflow is evaluated while display output is disabled, but
    -- collision is not generated when the display is blanked.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        writeRegister(ports, 0, 0x04) -- Mode 4, display remains disabled.
        local ys, attributes = {}, {}
        for sprite = 0, 8 do
            table.insert(ys, 0xFF)
            table.insert(attributes, 20)
            table.insert(attributes, 0)
        end
        table.insert(ys, 0xD0)
        setSpriteTable(ports, ys, attributes)

        local pixels, details = vdp:renderSpriteLine(0)
        expectEqual(details.selectedSpriteCount, 8,
            "display-off mode still evaluates eight sprites")
        expectEqual(details.overflow, true,
            "display-off mode still detects the ninth sprite")
        expectEqual(details.collision, false,
            "display-off mode does not generate sprite collisions")
        expectEqual(pixels[21], 0, "display-off mode suppresses sprite pixels")
        expectEqual(vdp:getSnapshot().spriteOverflow, true,
            "display-off overflow status remains latched")
        expectEqual(vdp:getSnapshot().spriteCollision, false,
            "display-off collision status remains clear")
    end

    -- Sprite shift moves every object eight pixels left; SAT terminator $D0
    -- prevents later entries from being evaluated.
    do
        local vdp, ports = setupMode4()
        writeRegister(ports, 0, 0x0C) -- Mode 4 + sprite shift.
        local pattern = {}
        for row = 0, 7 do
            table.insert(pattern, 0xFF)
            table.insert(pattern, 0)
            table.insert(pattern, 0)
            table.insert(pattern, 0)
        end
        writeVRAM(ports, 0x0020, pattern)
        setSpriteTable(ports, { 0xFF, 0xD0, 0xFF }, { 12, 1, 12, 1 })
        local pixels, details = vdp:renderSpriteLine(0)
        expectEqual(pixels[5], 17, "sprite shift moves X=12 to X=4")
        expectEqual(pixels[12], 17, "shifted sprite final pixel")
        expectEqual(pixels[14], 0, "sprite width remains eight")
        expectEqual(details.selectedSpriteCount, 1,
            "Y terminator stops subsequent sprite entries")
    end

    -- More than eight vertically intersecting sprites overflow regardless
    -- of transparency or horizontal clipping. The first rejected table index
    -- is retained for diagnostics until the status port is read.
    do
        local vdp, ports = setupMode4()
        local ys, attributes = {}, {}
        for sprite = 0, 8 do
            table.insert(ys, 0xFF)
            table.insert(attributes, 0xFF) -- horizontally outside the visible area
            table.insert(attributes, 0) -- transparent pattern 0
        end
        table.insert(ys, 0xD0)
        setSpriteTable(ports, ys, attributes)

        local pixels, details = vdp:renderSpriteLine(0)
        expectEqual(details.selectedSpriteCount, 8, "eight-sprite scanline buffer")
        expectEqual(details.overflow, true, "ninth intersecting sprite overflows")
        expectEqual(details.overflowIndex, 8, "overflow reports first rejected index")
        expectEqual(vdp:getSnapshot().spriteOverflow, true, "overflow status is latched")
        expectEqual(vdp:getSnapshot().spriteOverflowIndex, 8, "overflow index snapshot")
        expectEqual(pixels[1], 0, "transparent offscreen sprites draw no pixels")
        expectEqual(ports:read(0x00BF), 0x40, "status reports sprite overflow")
        expectEqual(vdp:getSnapshot().spriteOverflow, false, "status read clears overflow")
    end

    -- Transparent pixels do not collide, even when sprite rectangles overlap.
    do
        local vdp, ports = setupMode4()
        local leftOnly, rightOnly = {}, {}
        for row = 0, 7 do
            table.insert(leftOnly, 0x80)
            table.insert(leftOnly, 0)
            table.insert(leftOnly, 0)
            table.insert(leftOnly, 0)
            table.insert(rightOnly, 0)
            table.insert(rightOnly, 0x01)
            table.insert(rightOnly, 0)
            table.insert(rightOnly, 0)
        end
        writeVRAM(ports, 0x0020, leftOnly)
        writeVRAM(ports, 0x0040, rightOnly)
        setSpriteTable(ports, { 0xFF, 0xFF, 0xD0 }, {
            10, 1,
            10, 2,
        })
        local pixels, details = vdp:renderSpriteLine(0)
        expectEqual(details.collision, false,
            "overlapping sprite boxes with disjoint opaque pixels do not collide")
        expectEqual(pixels[11], 17, "first sprite opaque pixel appears")
        expectEqual(pixels[18], 18, "second sprite opaque pixel appears")
    end

    -- Opaque pattern pixels entirely beyond the right edge are clipped and
    -- cannot generate sprite collision.
    do
        local vdp, ports = setupMode4()
        local rightEdgeOnly = {}
        for row = 0, 7 do
            table.insert(rightEdgeOnly, 0x01)
            table.insert(rightEdgeOnly, 0)
            table.insert(rightEdgeOnly, 0)
            table.insert(rightEdgeOnly, 0)
        end
        writeVRAM(ports, 0x0020, rightEdgeOnly)
        setSpriteTable(ports, { 0xFF, 0xFF, 0xD0 }, {
            255, 1,
            255, 1,
        })
        local pixels, details = vdp:renderSpriteLine(0)
        expectEqual(details.collision, false,
            "pixels completely beyond right edge do not collide")
        expectEqual(pixels[256], 0, "offscreen sprite pixels are clipped")
    end

    -- The ninth sprite is rejected before pattern evaluation and cannot
    -- cause collision with an earlier opaque sprite.
    do
        local vdp, ports = setupMode4()
        local opaque = {}
        for row = 0, 7 do
            table.insert(opaque, 0xFF)
            table.insert(opaque, 0)
            table.insert(opaque, 0)
            table.insert(opaque, 0)
        end
        writeVRAM(ports, 0x0020, opaque)

        local ys, attributes = {}, {}
        for sprite = 0, 8 do
            table.insert(ys, 0xFF)
            if sprite == 0 or sprite == 8 then
                table.insert(attributes, 20)
                table.insert(attributes, 1)
            else
                table.insert(attributes, 40 + sprite * 8)
                table.insert(attributes, 0)
            end
        end
        table.insert(ys, 0xD0)
        setSpriteTable(ports, ys, attributes)

        local pixels, details = vdp:renderSpriteLine(0)
        expectEqual(details.overflow, true, "ninth sprite sets overflow")
        expectEqual(details.collision, false, "rejected ninth sprite cannot collide")
        expectEqual(pixels[21], 17, "first sprite remains rendered")
        expectEqual(vdp:getSnapshot().spriteCollision, false,
            "rejected ninth sprite leaves collision status clear")
    end

    -- Opaque overlap between sprites latches collision; the earlier SAT
    -- entry wins sprite priority. Background-priority pixels then cover sprites.
    do
        local vdp, ports = setupMode4()
        local pattern = {}
        for row = 0, 7 do
            table.insert(pattern, 0xFF)
            table.insert(pattern, 0)
            table.insert(pattern, 0)
            table.insert(pattern, 0)
        end
        writeVRAM(ports, 0x0020, pattern)
        setSpriteTable(ports, { 0xFF, 0xFF, 0xD0 }, {
            10, 1,
            10, 1,
        })

        local spritePixels, details = vdp:renderSpriteLine(0)
        expectEqual(details.collision, true, "overlapping opaque sprites collide")
        expectEqual(vdp:getSnapshot().spriteCollision, true, "collision status latches")
        expectEqual(spritePixels[11], 17, "earlier sprite remains topmost")
        expectEqual(ports:read(0x00BF), 0x20, "status reports sprite collision")

        -- A nonzero priority background tile at the same pixel hides the sprite.
        local attributes = 0x1000 + 1
        writeVRAM(ports, 0x3802, {
            attributes % 0x100, math.floor(attributes / 0x100),
        })
        local frame = vdp:renderFrame()
        expectEqual(frame[1][11], 1, "priority background pixel covers sprite")
    end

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

    -- NTSC timing uses 228 Z80 T-states per scanline and 262 lines.
    -- The V counter wraps from $DA to $D5 on the documented scanline.
    do
        local vdp = VDP.new({ region = "ntsc" })
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        expectEqual(vdp:getTStatesPerScanline(), 228, "NTSC T-states per scanline")
        expectEqual(vdp:getScanlinesPerFrame(), 262, "NTSC scanlines per frame")
        expectEqual(ports:read(0x007E), 0x00, "NTSC V counter at frame start")
        expectEqual(vdp:advanceTStates(227), 0, "partial scanline does not advance")
        expectEqual(vdp:getScanline(), 0, "partial scanline index")
        expectEqual(vdp:getSnapshot().tStatesIntoScanline, 227,
            "partial scanline T-state position")
        expectEqual(vdp:advanceTStates(1), 1, "one T-state completes scanline")
        expectEqual(vdp:getScanline(), 1, "NTSC scanline advances")
        expectEqual(ports:read(0x007E), 0x01, "V counter increments")

        expectEqual(vdp:advanceTStates(218 * 228), 218,
            "advance to NTSC V-counter wrap")
        expectEqual(vdp:getScanline(), 219, "NTSC wrap scanline index")
        expectEqual(ports:read(0x007E), 0xD5, "NTSC V counter wraps to $D5")

        expectEqual(vdp:advanceTStates(43 * 228), 43,
            "advance through remainder of NTSC frame")
        expectEqual(vdp:getScanline(), 0, "NTSC frame wraps to line zero")
        expectEqual(vdp:getSnapshot().frameCount, 1, "NTSC frame count increments")
    end

    -- PAL timing uses 230 T-states per scanline and 313 lines; its V counter
    -- wraps from $F2 to $BA at the documented line boundary.
    do
        local vdp = VDP.new({ region = "pal" })
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)

        expectEqual(vdp:getTStatesPerScanline(), 230, "PAL T-states per scanline")
        expectEqual(vdp:getScanlinesPerFrame(), 313, "PAL scanlines per frame")
        expectEqual(vdp:advanceTStates(242 * 230), 242, "advance to PAL line 242")
        expectEqual(ports:read(0x007E), 0xF2, "PAL V counter upper range")
        expectEqual(vdp:advanceTStates(230), 1, "advance across PAL V-counter wrap")
        expectEqual(vdp:getScanline(), 243, "PAL wrap scanline index")
        expectEqual(ports:read(0x007E), 0xBA, "PAL V counter wraps to $BA")
        expectEqual(vdp:advanceTStates(70 * 230), 70, "finish PAL frame")
        expectEqual(vdp:getScanline(), 0, "PAL frame returns to line zero")
        expectEqual(vdp:getSnapshot().frameCount, 1, "PAL frame count increments")
    end

    -- VBlank becomes pending after 192 active scanlines. R1.IE0 gates the
    -- Z80 INT line, while reading the status acknowledges the pending flag.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        writeRegister(ports, 1, 0x20) -- VBlank interrupt enable.

        expectEqual(vdp:advanceTStates(191 * 228), 191,
            "advance through 191 visible scanlines")
        expectEqual(vdp:isFrameInterruptPending(), false,
            "VBlank is not pending before line 192")
        expectEqual(vdp:advanceTStates(228), 1,
            "complete final visible scanline")
        expectEqual(vdp:getScanline(), 192, "VBlank begins at line 192")
        expectEqual(vdp:isFrameInterruptPending(), false,
            "VINT is not raised at the start of line 192")
        expectEqual(vdp:advanceTStates(201), 0,
            "VINT remains pending until measured in-line phase")
        expectEqual(vdp:isFrameInterruptPending(), false,
            "VINT flag is clear immediately before event")
        expectEqual(vdp:advanceTStates(1), 0,
            "VINT event occurs at its modeled T-state")
        expectEqual(vdp:isFrameInterruptPending(), true, "VBlank pending is latched")
        expectEqual(vdp:isInterruptLineAsserted(), true, "R1.IE0 asserts frame IRQ")
        expectEqual(ports:read(0x00BF), 0x80, "VBlank status bit")
        expectEqual(vdp:isFrameInterruptPending(), false,
            "status read acknowledges VBlank")
        expectEqual(vdp:isInterruptLineAsserted(), false,
            "status read deasserts frame IRQ")
    end

    -- HINT is asserted near HBlank, not at the beginning of the next line.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        writeRegister(ports, 0, 0x14)
        writeRegister(ports, 10, 0)

        expectEqual(vdp:advanceTStates(202), 0,
            "HINT not pending just before the modeled HBlank phase")
        expectEqual(vdp:isInterruptLineAsserted(), false,
            "raster IRQ remains low before HBlank")
        expectEqual(vdp:advanceTStates(1), 0,
            "HINT event occurs at HBlank phase")
        expectEqual(vdp:isInterruptLineAsserted(), true,
            "R10 zero asserts HINT at first line HBlank")
        expectEqual(vdp:getScanline(), 0,
            "HINT phase precedes scanline counter increment")
        expectEqual(vdp:getSnapshot().tStatesIntoScanline, 203,
            "HINT phase T-state position")
    end

    -- R10 underflows after value+1 visible scanlines. R0.IE1 gates the raster
    -- IRQ line, and the pending request is cleared by reading the status port.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        writeRegister(ports, 0, 0x14) -- Mode 4 + line interrupt enable.
        writeRegister(ports, 10, 0x01)

        expectEqual(vdp:advanceTStates(228), 1, "first line after R10 reload")
        expectEqual(vdp:getSnapshot().lineCounter, 0, "R10 counter decrements")
        expectEqual(vdp:isInterruptLineAsserted(), false,
            "line IRQ not pending before counter underflow")
        expectEqual(vdp:advanceTStates(228), 1, "second line underflows R10")
        expectEqual(vdp:getSnapshot().lineInterruptPending, true,
            "line interrupt pending flag is set")
        expectEqual(vdp:isInterruptLineAsserted(), true,
            "R0.IE1 asserts raster IRQ")
        expectEqual(ports:read(0x00BF), 0,
            "line IRQ is not reported as VBlank in status bit 7")
        expectEqual(vdp:isInterruptLineAsserted(), false,
            "status read acknowledges line IRQ")
    end

    -- R10 values $C0-$FF disable raster interrupts on the standard
    -- 192-line mode; underflow on scanline 192 is intentionally suppressed.
    do
        for _, value in ipairs({ 0xC0, 0xD5, 0xFF }) do
            local vdp = VDP.new()
            local ports = IOPortBus.new()
            vdp:mapToIOBus(ports)
            writeRegister(ports, 0, 0x14)
            writeRegister(ports, 10, value)

            expectEqual(vdp:advanceTStates(262 * 228), 262,
                "complete NTSC frame with disabled R10 value")
            expectEqual(vdp:isInterruptLineAsserted(), false,
                string.format("R10 $%02X does not generate raster IRQ", value))
            expectEqual(vdp:getSnapshot().lineInterruptPending, false,
                "disabled R10 leaves no raster pending flag")
        end
    end

    -- R10=$BF underflows on the last active scanline; the next line is
    -- counted but is not allowed to generate a raster interrupt.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        writeRegister(ports, 0, 0x14)
        writeRegister(ports, 10, 0xBF)

        expectEqual(vdp:advanceTStates(191 * 228), 191,
            "advance before final active line")
        expectEqual(vdp:isInterruptLineAsserted(), false,
            "R10 BF not pending before last active line ends")
        expectEqual(vdp:advanceTStates(228), 1,
            "complete final active line")
        expectEqual(vdp:isInterruptLineAsserted(), true,
            "R10 BF asserts raster IRQ on final active line")
    end

    -- R10 is sampled when the internal counter reloads, not on each write.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        writeRegister(ports, 0, 0x14)
        writeRegister(ports, 10, 1)
        vdp:advanceTStates(228) -- Current counter reaches zero.
        writeRegister(ports, 10, 2)
        vdp:advanceTStates(228) -- Underflow reloads with the new R10 value.
        expectEqual(vdp:isInterruptLineAsserted(), true,
            "current R10 write takes effect on counter reload")
        ports:read(0x00BF)
        vdp:advanceTStates(2 * 228)
        expectEqual(vdp:isInterruptLineAsserted(), false,
            "reloaded R10=2 counts two further scanlines")
        vdp:advanceTStates(228)
        expectEqual(vdp:isInterruptLineAsserted(), true,
            "R10=2 interrupts after three scanlines")
    end

    -- Raster IRQ synchronization reaches the CPU and clears on status read.
    do
        local vdp = VDP.new()
        local ports = IOPortBus.new()
        vdp:mapToIOBus(ports)
        local memoryBus = {}
        function memoryBus:read(_)
            return 0x00
        end
        function memoryBus:write(_, _)
            return true
        end
        local cpu = Z80CPU.new(memoryBus, {
            IFF1 = true,
            IFF2 = true,
            interruptMode = 1,
        }, ports)

        writeRegister(ports, 0, 0x14)
        writeRegister(ports, 10, 0)
        expectEqual(vdp:advanceTStates(228 * 2, cpu), 2,
            "advance through two raster interrupt lines")
        expectEqual(cpu:isINTLineAsserted(), true,
            "VDP line IRQ reaches Z80 INT input")
        expectEqual(cpu:step(), 13, "Z80 accepts raster INT")
        expectEqual(cpu:getRegisters():get16("PC"), 0x0038,
            "raster INT vectors using IM 1")
        ports:read(0x00BF)
        vdp:syncCPUInterrupt(cpu)
        expectEqual(cpu:isINTLineAsserted(), false,
            "status read deasserts Z80 raster INT")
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
