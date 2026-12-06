-- Client-side presenter for a Sega Master System 256x192 indexed frame.
-- One EditableImage can be shared by the TV and exterior screen ImageLabels,
-- avoiding duplicate image memory and multiple display-side updates per frame.

local FrameSurface = {}
FrameSurface.__index = FrameSurface

local FRAME_WIDTH = 256
local FRAME_HEIGHT = 192
local PALETTE_SIZE = 32
local ALPHA_OPAQUE = 255

local function isByte(value)
    return type(value) == "number"
        and value % 1 == 0
        and value >= 0
        and value <= 255
end

local function restoreLabels(labels, previousContents, count)
    for index = 1, count do
        local label = labels[index]
        local previous = previousContents[index]
        pcall(function()
            label.ImageContent = previous
        end)
    end
end

function FrameSurface.new(options)
    assert(type(options) == "table", "FrameSurface options are required")
    assert(options.assetService ~= nil
        and type(options.assetService.CreateEditableImage) == "function",
        "AssetService is required")
    assert(type(options.imageLabels) == "table" and #options.imageLabels > 0,
        "At least one ImageLabel is required")

    local vector2New = options.vector2New
    if vector2New == nil then
        vector2New = function(x, y)
            return Vector2.new(x, y)
        end
    end

    local contentFromObject = options.contentFromObject
    if contentFromObject == nil then
        contentFromObject = function(image)
            return Content.fromObject(image)
        end
    end

    local createBuffer = options.createBuffer
    if createBuffer == nil then
        createBuffer = function(length)
            return buffer.create(length)
        end
    end

    local writeU32 = options.writeU32
    if writeU32 == nil then
        writeU32 = function(pixelBuffer, offset, value)
            buffer.writeu32(pixelBuffer, offset, value)
        end
    end

    local vectorSize = vector2New(FRAME_WIDTH, FRAME_HEIGHT)
    local created, image = pcall(function()
        return options.assetService:CreateEditableImage({
            Size = vectorSize,
        })
    end)
    if not created or image == nil then
        return nil, "editable_image_unavailable"
    end

    local contentOK, imageContent = pcall(contentFromObject, image)
    if not contentOK then
        pcall(function()
            image:Destroy()
        end)
        return nil, "editable_image_content_failed"
    end

    local previousContents = {}
    local assignedCount = 0
    for index, label in ipairs(options.imageLabels) do
        if label == nil then
            restoreLabels(options.imageLabels, previousContents, assignedCount)
            pcall(function()
                image:Destroy()
            end)
            return nil, "invalid_image_label"
        end

        local readOK, previous = pcall(function()
            return label.ImageContent
        end)
        if not readOK then
            restoreLabels(options.imageLabels, previousContents, assignedCount)
            pcall(function()
                image:Destroy()
            end)
            return nil, "image_label_unavailable"
        end
        previousContents[index] = previous

        local writeOK = pcall(function()
            label.ImageContent = imageContent
        end)
        if not writeOK then
            restoreLabels(options.imageLabels, previousContents, assignedCount)
            pcall(function()
                image:Destroy()
            end)
            return nil, "image_label_assignment_failed"
        end
        assignedCount = index
    end

    local bufferOK, pixelBuffer = pcall(createBuffer,
        FRAME_WIDTH * FRAME_HEIGHT * 4
    )
    if not bufferOK or pixelBuffer == nil then
        restoreLabels(options.imageLabels, previousContents, assignedCount)
        pcall(function()
            image:Destroy()
        end)
        return nil, "pixel_buffer_unavailable"
    end

    local self = setmetatable({}, FrameSurface)
    self.image = image
    self.imageLabels = options.imageLabels
    self.previousContents = previousContents
    self.pixelBuffer = pixelBuffer
    self.vector2New = vector2New
    self.writeU32 = writeU32
    self.destroyed = false
    self.updateCount = 0
    return self
end

function FrameSurface:update(frame, vdp)
    if self.destroyed then
        return false, "destroyed"
    end
    if type(frame) ~= "table" or #frame ~= FRAME_HEIGHT then
        return false, "invalid_frame_height"
    end
    if vdp == nil or type(vdp.getPaletteRGB) ~= "function" then
        return false, "invalid_vdp"
    end

    local palette = {}
    for paletteIndex = 0, PALETTE_SIZE - 1 do
        local ok, red, green, blue = pcall(
            vdp.getPaletteRGB, vdp, paletteIndex
        )
        if not ok or not isByte(red) or not isByte(green) or not isByte(blue) then
            return false, "invalid_palette_color"
        end
        palette[paletteIndex + 1] = { red, green, blue }
    end

    for y = 1, FRAME_HEIGHT do
        local row = frame[y]
        if type(row) ~= "table" or #row ~= FRAME_WIDTH then
            return false, "invalid_frame_width"
        end

        for x = 1, FRAME_WIDTH do
            local paletteIndex = row[x]
            if type(paletteIndex) ~= "number"
                or paletteIndex % 1 ~= 0
                or paletteIndex < 0
                or paletteIndex >= PALETTE_SIZE then
                return false, "invalid_palette_index"
            end

            local color = palette[paletteIndex + 1]
            local offset = ((y - 1) * FRAME_WIDTH + (x - 1)) * 4

            -- buffer integer writes are little-endian, matching EditableImage
            -- RGBA byte order: R, G, B, A. One write replaces four byte writes.
            local packedRGBA = color[1]
                + color[2] * 0x100
                + color[3] * 0x10000
                + ALPHA_OPAQUE * 0x1000000
            self.writeU32(self.pixelBuffer, offset, packedRGBA)
        end
    end

    local wrote = pcall(function()
        self.image:WritePixelsBuffer(
            self.vector2New(0, 0),
            self.vector2New(FRAME_WIDTH, FRAME_HEIGHT),
            self.pixelBuffer
        )
    end)
    if not wrote then
        return false, "write_failed"
    end

    self.updateCount = self.updateCount + 1
    return true, self.updateCount
end

function FrameSurface:destroy()
    if self.destroyed then
        return true
    end

    restoreLabels(
        self.imageLabels,
        self.previousContents,
        #self.imageLabels
    )
    pcall(function()
        self.image:Destroy()
    end)

    self.image = nil
    self.pixelBuffer = nil
    self.destroyed = true
    return true
end

return FrameSurface
