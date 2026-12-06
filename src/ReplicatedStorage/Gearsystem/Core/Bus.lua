--[[
    Gearsystem Core - Z80 memory bus

    Address map for the initial Master System configuration:
      $0000-$BFFF  Cartridge ROM / mapped cartridge device
      $C000-$DFFF  8 KiB system RAM
      $E000-$FFFF  Mirror of system RAM

    Cartridge writes are offered to the cartridge first. Writes in
    $C000-$FFFF are also written to system RAM, which preserves the
    mirrored values of mapper registers at $FFFC-$FFFF.

    Z80 I/O ports are a separate address space and are intentionally
    not handled by this memory bus.
]]
local Bus = {}
Bus.__index = Bus

local ADDRESS_MASK = 0xFFFF
local RAM_START = 0xC000

local function normalizeAddress(address)
    assert(type(address) == "number", "Address must be a number")
    return math.floor(address) % (ADDRESS_MASK + 1)
end

local function normalizeByte(value)
    assert(type(value) == "number", "Bus value must be a number")
    return math.floor(value) % 0x100
end

function Bus.new(memory, cartridge)
    assert(type(memory) == "table", "System memory is required")
    assert(type(memory.read) == "function", "Memory must implement read(address)")
    assert(type(memory.write) == "function", "Memory must implement write(address, value)")

    if cartridge ~= nil then
        assert(type(cartridge) == "table", "Cartridge must be a table")
        assert(type(cartridge.read) == "function", "Cartridge must implement read(address)")
        assert(type(cartridge.write) == "function", "Cartridge must implement write(address, value)")
    end

    local self = setmetatable({}, Bus)
    self.memory = memory
    self.cartridge = cartridge
    return self
end

function Bus:read(address)
    local normalized = normalizeAddress(address)

    if normalized < RAM_START then
        if self.cartridge ~= nil then
            local cartridgeValue = self.cartridge:read(normalized)
            if cartridgeValue ~= nil then
                return cartridgeValue
            end
        end
        return 0xFF
    end

    return self.memory:read(normalized)
end

function Bus:write(address, value)
    local normalized = normalizeAddress(address)
    local byteValue = normalizeByte(value)
    local cartridgeHandled = false

    if self.cartridge ~= nil then
        cartridgeHandled = self.cartridge:write(normalized, byteValue) == true
    end

    if normalized >= RAM_START then
        local memoryHandled = self.memory:write(normalized, byteValue) == true
        return memoryHandled or cartridgeHandled
    end

    return cartridgeHandled
end

return Bus
