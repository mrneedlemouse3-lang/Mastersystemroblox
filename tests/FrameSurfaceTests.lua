-- Tests the indexed-frame to RGBA EditableImage adapter with injected APIs.
local FrameSurface = require(game:GetService("StarterPlayer")
    :WaitForChild("StarterPlayerScripts")
    :WaitForChild("Gearsystem")
    :WaitForChild("Interface")
    :WaitForChild("FrameSurface"))

local WIDTH = 256
local HEIGHT = 192

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newFrame(fill)
    local frame = {}
    for y = 1, HEIGHT do
        local row = {}
        for x = 1, WIDTH do
            row[x] = fill or 0
        end
        frame[y] = row
    end
    return frame
end

local function run()
    local imageCreations = 0
    local image = {
        writes = {},
        destroyed = false,
    }

    function image:WritePixelsBuffer(position, size, pixelBuffer)
        table.insert(self.writes, {
            position = position,
            size = size,
            pixelBuffer = pixelBuffer,
        })
    end

    function image:Destroy()
        self.destroyed = true
    end

    local assetService = {}
    function assetService:CreateEditableImage(options)
        imageCreations = imageCreations + 1
        expectEqual(options.Size.X, WIDTH, "EditableImage width")
        expectEqual(options.Size.Y, HEIGHT, "EditableImage height")
        return image
    end

    local tvLabel = { ImageContent = "original-tv-content" }
    local billboardLabel = { ImageContent = "original-billboard-content" }

    local function createBuffer(length)
        return {
            length = length,
            bytes = {},
        }
    end

    local u32WriteCount = 0
    local function writeU32(pixelBuffer, offset, value)
        u32WriteCount = u32WriteCount + 1
        pixelBuffer.bytes[offset + 1] = value % 0x100
        pixelBuffer.bytes[offset + 2] = math.floor(value / 0x100) % 0x100
        pixelBuffer.bytes[offset + 3] = math.floor(value / 0x10000) % 0x100
        pixelBuffer.bytes[offset + 4] = math.floor(value / 0x1000000) % 0x100
    end

    local surface, reason = FrameSurface.new({
        assetService = assetService,
        imageLabels = { tvLabel, billboardLabel },
        vector2New = function(x, y)
            return { X = x, Y = y }
        end,
        contentFromObject = function(editableImage)
            return { object = editableImage }
        end,
        createBuffer = createBuffer,
        writeU32 = writeU32,
    })

    expectEqual(reason, nil, "surface creation reason")
    expectEqual(surface ~= nil, true, "surface is created")
    expectEqual(imageCreations, 1, "one EditableImage is created")
    expectEqual(tvLabel.ImageContent.object, image,
        "TV uses the created EditableImage")
    expectEqual(billboardLabel.ImageContent.object, image,
        "billboard shares the same EditableImage")

    local frame = newFrame(0)
    frame[1][1] = 1
    frame[HEIGHT][WIDTH] = 31

    local vdp = {}
    function vdp:getPaletteRGB(index)
        return index * 8, index * 4, index * 2
    end

    local updated, updateCount = surface:update(frame, vdp)
    expectEqual(updated, true, "valid frame is written")
    expectEqual(updateCount, 1, "first frame update count")
    expectEqual(#image.writes, 1, "one display-side image write per frame")
    expectEqual(u32WriteCount, WIDTH * HEIGHT,
        "one packed 32-bit buffer write per pixel")

    local write = image.writes[1]
    expectEqual(write.position.X, 0, "write origin x")
    expectEqual(write.position.Y, 0, "write origin y")
    expectEqual(write.size.X, WIDTH, "write width")
    expectEqual(write.size.Y, HEIGHT, "write height")
    expectEqual(write.pixelBuffer.length, WIDTH * HEIGHT * 4,
        "reusable RGBA buffer length")

    -- First pixel uses CRAM index 1: R=8, G=4, B=2, A=255.
    expectEqual(write.pixelBuffer.bytes[1], 8, "first pixel red")
    expectEqual(write.pixelBuffer.bytes[2], 4, "first pixel green")
    expectEqual(write.pixelBuffer.bytes[3], 2, "first pixel blue")
    expectEqual(write.pixelBuffer.bytes[4], 255, "first pixel alpha")

    -- Last pixel is palette index 31: R=248, G=124, B=62, A=255.
    local lastPixelOffset = (WIDTH * HEIGHT - 1) * 4
    expectEqual(write.pixelBuffer.bytes[lastPixelOffset + 1], 248,
        "last pixel red")
    expectEqual(write.pixelBuffer.bytes[lastPixelOffset + 2], 124,
        "last pixel green")
    expectEqual(write.pixelBuffer.bytes[lastPixelOffset + 3], 62,
        "last pixel blue")
    expectEqual(write.pixelBuffer.bytes[lastPixelOffset + 4], 255,
        "last pixel alpha")
    expectEqual(u32WriteCount, WIDTH * HEIGHT,
        "each pixel is emitted with one 32-bit write")

    local invalidFrame = { {} }
    local invalid, invalidReason = surface:update(invalidFrame, vdp)
    expectEqual(invalid, false, "wrong height frame is rejected")
    expectEqual(invalidReason, "invalid_frame_height",
        "wrong height rejection reason")
    expectEqual(#image.writes, 1, "invalid frame is not written")

    frame[10][10] = 32
    invalid, invalidReason = surface:update(frame, vdp)
    expectEqual(invalid, false, "palette index outside CRAM is rejected")
    expectEqual(invalidReason, "invalid_palette_index",
        "invalid palette index reason")
    expectEqual(#image.writes, 1, "invalid palette frame is not written")

    expectEqual(surface:destroy(), true, "surface destroys")
    expectEqual(image.destroyed, true, "EditableImage contents are released")
    expectEqual(tvLabel.ImageContent, "original-tv-content",
        "TV content is restored on destroy")
    expectEqual(billboardLabel.ImageContent, "original-billboard-content",
        "billboard content is restored on destroy")
    expectEqual(surface:destroy(), true, "destroy is idempotent")
    updated, updateCount = surface:update(newFrame(0), vdp)
    expectEqual(updated, false, "destroyed surface cannot update")
    expectEqual(updateCount, "destroyed", "destroyed update reason")

    return true
end

return { run = run }
