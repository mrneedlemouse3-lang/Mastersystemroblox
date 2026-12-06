--[[
    Gearsystem Core - System RAM
    Sega Master System work RAM: 8 KiB mapped at $C000-$DFFF and mirrored
    at $E000-$FFFF. Cartridge and I/O decoding belong to the bus layer.
]]
local Memory = {}
Memory.__index = Memory

local ADDRESS_MASK = 0xFFFF
local RAM_START = 0xC000
local RAM_SIZE = 0x2000

local function normalizeByte(value)
    assert(type(value) == "number", "RAM value must be a number")
    return math.floor(value) % 0x100
end

function Memory.new(fillValue)
    local self = setmetatable({}, Memory)
    self.ram = {}
    self:reset(fillValue or 0)
    return self
end

function Memory:reset(fillValue)
    local value = normalizeByte(fillValue or 0)
    for index = 1, RAM_SIZE do
        self.ram[index] = value
    end
end

function Memory:isMapped(address)
    assert(type(address) == "number", "Address must be a number")
    local normalized = math.floor(address) % 0x10000
    return normalized >= RAM_START
end

function Memory:read(address)
    assert(type(address) == "number", "Address must be a number")
    local normalized = math.floor(address) % 0x10000
    if normalized < RAM_START then
        return 0xFF
    end
    local offset = (normalized - RAM_START) % RAM_SIZE
    return self.ram[offset + 1]
end

function Memory:write(address, value)
    assert(type(address) == "number", "Address must be a number")
    local normalized = math.floor(address) % 0x10000
    if normalized < RAM_START then
        return false
    end
    local offset = (normalized - RAM_START) % RAM_SIZE
    self.ram[offset + 1] = normalizeByte(value)
    return true
end

function Memory:readBlock(address, length)
    assert(type(address) == "number", "Address must be a number")
    assert(type(length) == "number" and length >= 0, "Length must be non-negative")
    local result = table.create and table.create(length) or {}
    for index = 1, length do
        result[index] = self:read(address + index - 1)
    end
    return result
end

return Memory
