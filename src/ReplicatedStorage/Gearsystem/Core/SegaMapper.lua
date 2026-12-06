--[[
    Gearsystem Core - Sega standard cartridge mapper

    Maps 16 KiB ROM banks into the Master System cartridge window.
    The first 1 KiB ($0000-$03FF) always comes from ROM bank 0.
    Mapper registers are written at $FFFC-$FFFF.

    Optional cartridge SRAM supports the common 8/16/32 KiB capacities:
      $FFFC bit 3: map SRAM over slot 2 ($8000-$BFFF)
      $FFFC bit 2: select SRAM bank for slot 2 (32 KiB SRAM only)
      $FFFC bit 4: map SRAM over system RAM ($C000-$FFFF)

    SRAM contents survive mapper reset. System-RAM mirror behavior and the
    $3E gating of cartridge selection are handled by the system Bus.
]]
local SegaMapper = {}
SegaMapper.__index = SegaMapper

local ADDRESS_MASK = 0xFFFF
local BANK_SIZE = 0x4000
local FIXED_ROM_SIZE = 0x0400
local ROM_END = 0xBFFF
local RAM_START = 0xC000
local RAM_SIZES = {
    [0x2000] = true,
    [0x4000] = true,
    [0x8000] = true,
}

local function normalizeAddress(address)
    assert(type(address) == "number", "Address must be a number")
    return math.floor(address) % (ADDRESS_MASK + 1)
end

local function normalizeByte(value)
    assert(type(value) == "number", "Mapper value must be a number")
    return math.floor(value) % 0x100
end

local function validateRAMSize(size)
    assert(type(size) == "number" and size % 1 == 0
        and (size == 0 or RAM_SIZES[size] == true),
        "Cartridge RAM size must be 0, 8192, 16384 or 32768 bytes")
    return size
end

function SegaMapper.new(romBytes, options)
    options = options or {}
    assert(type(options) == "table", "Mapper options must be a table")
    assert(type(romBytes) == "table", "ROM must be provided as a byte array")

    local romSize = #romBytes
    assert(romSize > 0, "ROM cannot be empty")

    local rom = table.create and table.create(romSize) or {}
    for index = 1, romSize do
        local value = romBytes[index]
        assert(
            type(value) == "number"
                and value >= 0
                and value <= 0xFF
                and value % 1 == 0,
            string.format("ROM byte at index %d must be an integer from 0 to 255", index)
        )
        rom[index] = value
    end

    local ramSize = validateRAMSize(options.cartridgeRAMSize or 0)
    local ramFill = options.cartridgeRAMFillValue or 0
    assert(type(ramFill) == "number" and ramFill % 1 == 0
        and ramFill >= 0 and ramFill <= 0xFF,
        "Cartridge RAM fill value must be an integer from 0 to 255")

    local self = setmetatable({}, SegaMapper)
    self.rom = rom
    self.romSize = romSize
    self.bankCount = math.ceil(romSize / BANK_SIZE)
    self.cartridgeRAMSize = ramSize
    self.cartridgeRAM = nil

    if ramSize > 0 then
        self.cartridgeRAM = table.create and table.create(ramSize) or {}
        for index = 1, ramSize do
            self.cartridgeRAM[index] = ramFill
        end
    end

    self:reset()
    return self
end

function SegaMapper:reset()
    -- Deterministic emulator reset profile: banks 0, 1 and 2 in the slots.
    -- Some real mapper revisions have undefined/reset-dependent registers.
    -- Do not clear SRAM: battery-backed cartridge contents persist.
    self.controlRegister = 0
    self.bankRegisters = {
        [0] = 0,
        [1] = 1,
        [2] = 2,
    }
end

function SegaMapper:_getCartridgeRAMOffset(address)
    if self.cartridgeRAM == nil then
        return nil
    end

    local normalized = normalizeAddress(address)
    local control = self.controlRegister

    if normalized >= 0x8000 and normalized <= 0xBFFF
        and bit32.band(control, 0x08) ~= 0 then
        local bank = bit32.band(control, 0x04) ~= 0 and 1 or 0
        local offset = bank * BANK_SIZE + (normalized - 0x8000)
        return offset % self.cartridgeRAMSize
    end

    if normalized >= RAM_START and bit32.band(control, 0x10) ~= 0 then
        -- The $C000-$FFFF overlay is always the first 16 KiB of cartridge
        -- SRAM. On a 32 KiB part it aliases slot-2 bank zero; bit 2 selects
        -- the slot-2 bank only and never changes this fixed system-RAM window.
        -- Smaller SRAM capacities repeat their available bytes as needed.
        return (normalized - RAM_START) % self.cartridgeRAMSize
    end

    return nil
end

function SegaMapper:isCartridgeRAMMapped(address)
    return self:_getCartridgeRAMOffset(address) ~= nil
end

function SegaMapper:getCartridgeRAMSize()
    return self.cartridgeRAMSize
end

function SegaMapper:read(address)
    local normalized = normalizeAddress(address)
    local ramOffset = self:_getCartridgeRAMOffset(normalized)
    if ramOffset ~= nil then
        return self.cartridgeRAM[ramOffset + 1]
    end

    if normalized > ROM_END then
        return nil
    end

    local bank
    local bankOffset

    if normalized < FIXED_ROM_SIZE then
        -- Keep reset code and interrupt vectors available regardless of paging.
        bank = 0
        bankOffset = normalized
    else
        local slot = math.floor(normalized / BANK_SIZE)
        bank = self.bankRegisters[slot] % self.bankCount
        bankOffset = normalized % BANK_SIZE
    end

    local romIndex = bank * BANK_SIZE + bankOffset + 1
    if romIndex > self.romSize then
        -- Unpopulated bytes in a partial final bank read as open-bus high.
        return 0xFF
    end

    return self.rom[romIndex]
end

function SegaMapper:write(address, value)
    local normalized = normalizeAddress(address)
    local byteValue = normalizeByte(value)
    local registerHandled = false

    if normalized == 0xFFFC then
        self.controlRegister = byteValue
        registerHandled = true
    elseif normalized >= 0xFFFD and normalized <= 0xFFFF then
        local slot = normalized - 0xFFFD
        self.bankRegisters[slot] = byteValue
        registerHandled = true
    end

    local ramOffset = self:_getCartridgeRAMOffset(normalized)
    if ramOffset ~= nil then
        self.cartridgeRAM[ramOffset + 1] = byteValue
        return true
    end

    return registerHandled
end

function SegaMapper:getControlRegister()
    return self.controlRegister
end

function SegaMapper:getSnapshot()
    return {
        controlRegister = self.controlRegister,
        romBankRegisters = {
            self.bankRegisters[0],
            self.bankRegisters[1],
            self.bankRegisters[2],
        },
        cartridgeRAMSize = self.cartridgeRAMSize,
        slot2RAMEnabled = bit32.band(self.controlRegister, 0x08) ~= 0,
        slot2RAMBank = bit32.band(self.controlRegister, 0x04) ~= 0 and 1 or 0,
        systemRAMOverlayEnabled = bit32.band(self.controlRegister, 0x10) ~= 0,
    }
end

function SegaMapper:getBankRegister(slot)
    assert(
        type(slot) == "number" and slot % 1 == 0 and slot >= 0 and slot <= 2,
        "Mapper slot must be 0, 1 or 2"
    )
    return self.bankRegisters[slot]
end

return SegaMapper
