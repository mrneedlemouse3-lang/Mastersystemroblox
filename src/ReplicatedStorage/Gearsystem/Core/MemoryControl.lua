--[[
    Gearsystem Core - Sega Master System memory-enable register ($3E)

    Active-low enable bits are modeled for the single-cartridge profile:
      bit 2: controller I/O chip
      bit 3: system BIOS ROM (no BIOS image is currently mounted)
      bit 4: internal work RAM
      bit 5: card slot (not implemented)
      bit 6: cartridge slot
      bit 7: expansion slot (not implemented)

    The standalone emulator starts in the common BIOS-post-boot cartridge
    profile $AB: cartridge, RAM and controller I/O enabled; BIOS/card/expansion
    disabled. This is not the physical power-on state before BIOS execution.
]]
local MemoryControl = {}
MemoryControl.__index = MemoryControl

local DEFAULT_GAME_PROFILE = 0xAB

local function assertByte(value, label)
    assert(type(value) == "number" and value % 1 == 0
        and value >= 0 and value <= 0xFF,
        string.format("%s must be an integer from 0 to 255", label))
    return value
end

function MemoryControl.new(initialValue)
    if initialValue == nil then
        initialValue = DEFAULT_GAME_PROFILE
    end
    assertByte(initialValue, "Memory control value")

    local self = setmetatable({}, MemoryControl)
    self.initialValue = initialValue
    self:reset()
    return self
end

function MemoryControl:reset(value)
    if value ~= nil then
        assertByte(value, "Memory control value")
        self.initialValue = value
    end
    self.value = self.initialValue
end

function MemoryControl:write(value)
    self.value = assertByte(value, "Memory control value")
    return true
end

function MemoryControl:getValue()
    return self.value
end

local function isEnabled(value, mask)
    return bit32.band(value, mask) == 0
end

function MemoryControl:isControllerIOEnabled()
    return isEnabled(self.value, 0x04)
end

function MemoryControl:isSystemBIOSEnabled()
    return isEnabled(self.value, 0x08)
end

function MemoryControl:isSystemRAMEnabled()
    return isEnabled(self.value, 0x10)
end

function MemoryControl:isCardSlotEnabled()
    return isEnabled(self.value, 0x20)
end

function MemoryControl:isCartridgeSlotEnabled()
    return isEnabled(self.value, 0x40)
end

function MemoryControl:isExpansionSlotEnabled()
    return isEnabled(self.value, 0x80)
end

function MemoryControl:mapToIOBus(ioBus)
    assert(type(ioBus) == "table" and type(ioBus.mapPort) == "function",
        "Memory control requires an I/O bus with mapPort(port, handler)")
    local handler = {
        write = function(_, _address, _lowPort, value)
            self:write(value)
        end,
    }

    -- The SMS memory-enable register is decoded on even ports in $00-$3E.
    for port = 0x00, 0x3E, 2 do
        ioBus:mapPort(port, handler)
    end
    return true
end

function MemoryControl:getSnapshot()
    return {
        value = self.value,
        controllerIOEnabled = self:isControllerIOEnabled(),
        systemBIOSEnabled = self:isSystemBIOSEnabled(),
        systemRAMEnabled = self:isSystemRAMEnabled(),
        cardSlotEnabled = self:isCardSlotEnabled(),
        cartridgeSlotEnabled = self:isCartridgeSlotEnabled(),
        expansionSlotEnabled = self:isExpansionSlotEnabled(),
    }
end

return MemoryControl
