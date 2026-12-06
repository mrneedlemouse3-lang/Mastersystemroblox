--[[ 
    Gearsystem Core - Z80 I/O port bus

    The Z80 has a separate 16-bit I/O address space. Devices are registered
    by the low 8 bits because common 8-bit peripherals decode only that byte;
    handlers still receive the complete 16-bit address for devices that use
    the upper address byte (for example, the immediate IN/OUT instructions).
    
    Unmapped reads return the configured open-bus value (0xFF by default).
]]
local IOPortBus = {}
IOPortBus.__index = IOPortBus

local function assertInteger(value, minimum, maximum, label)
    assert(type(value) == "number" and value % 1 == 0
        and value >= minimum and value <= maximum,
        string.format("%s must be an integer from %d to %d", label, minimum, maximum))
    return value
end

function IOPortBus.new(unmappedReadValue)
    if unmappedReadValue == nil then
        unmappedReadValue = 0xFF
    end
    assertInteger(unmappedReadValue, 0, 0xFF, "Unmapped read value")

    local self = setmetatable({}, IOPortBus)
    self.unmappedReadValue = unmappedReadValue
    self.handlers = {}
    return self
end

function IOPortBus:mapPort(port, handler)
    assertInteger(port, 0, 0xFF, "I/O port")
    assert(type(handler) == "table", "I/O port handler must be a table")
    assert(handler.read == nil or type(handler.read) == "function",
        "I/O port read handler must be a function")
    assert(handler.write == nil or type(handler.write) == "function",
        "I/O port write handler must be a function")
    assert(handler.read ~= nil or handler.write ~= nil,
        "I/O port handler must implement read or write")
    local existing = self.handlers[port]
    if existing ~= nil then
        -- Several SMS devices share a port but use opposite bus directions:
        -- VDP reads $7E/$7F while the PSG accepts writes at both addresses.
        assert(handler.read == nil or existing.read == nil,
            string.format("I/O port 0x%02X already has a read handler", port))
        assert(handler.write == nil or existing.write == nil,
            string.format("I/O port 0x%02X already has a write handler", port))

        if handler.read ~= nil then
            existing.read = handler.read
        end
        if handler.write ~= nil then
            existing.write = handler.write
        end
        return true
    end

    self.handlers[port] = handler
    return true
end

function IOPortBus:unmapPort(port)
    assertInteger(port, 0, 0xFF, "I/O port")
    if self.handlers[port] == nil then
        return false
    end
    self.handlers[port] = nil
    return true
end

function IOPortBus:read(address)
    assertInteger(address, 0, 0xFFFF, "I/O address")
    local lowPort = address % 0x100
    local handler = self.handlers[lowPort]
    if handler == nil or handler.read == nil then
        return self.unmappedReadValue
    end

    local value = handler:read(address, lowPort)
    if value == nil then
        return self.unmappedReadValue
    end
    return assertInteger(value, 0, 0xFF, "I/O read value")
end

function IOPortBus:write(address, value)
    assertInteger(address, 0, 0xFFFF, "I/O address")
    assertInteger(value, 0, 0xFF, "I/O write value")
    local lowPort = address % 0x100
    local handler = self.handlers[lowPort]
    if handler == nil or handler.write == nil then
        return false
    end

    handler:write(address, lowPort, value)
    return true
end

return IOPortBus
