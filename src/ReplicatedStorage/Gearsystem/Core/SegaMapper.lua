--[[
    Gearsystem Core - Sega standard cartridge mapper

    Maps 16 KiB ROM banks into the Master System cartridge window.
    The first 1 KiB ($0000-$03FF) always comes from ROM bank 0.
    Mapper registers are written at $FFFC-$FFFF. The system bus is
    responsible for also storing those writes in mirrored system RAM.

    This initial implementation covers ROM banking and stores $FFFC.
    Cartridge RAM overlays and non-Sega mapper variants are not yet
    implemented.
]]
local SegaMapper = {}
SegaMapper.__index = SegaMapper

local ADDRESS_MASK = 0xFFFF
local BANK_SIZE = 0x4000
local FIXED_ROM_SIZE = 0x0400
local ROM_END = 0xBFFF

local function normalizeAddress(address)
    assert(type(address) == "number", "Address must be a number")
    return math.floor(address) % (ADDRESS_MASK + 1)
end

local function normalizeByte(value)
    assert(type(value) == "number", "Mapper value must be a number")
    return math.floor(value) % 0x100
end

function SegaMapper.new(romBytes)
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

    local self = setmetatable({}, SegaMapper)
    self.rom = rom
    self.romSize = romSize
    self.bankCount = math.ceil(romSize / BANK_SIZE)
    self:reset()
    return self
end

function SegaMapper:reset()
    -- Standard power-up mapping: banks 0, 1 and 2 in the three slots.
    self.controlRegister = 0
    self.bankRegisters = {
        [0] = 0,
        [1] = 1,
        [2] = 2,
    }
end

function SegaMapper:read(address)
    local normalized = normalizeAddress(address)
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

    if normalized == 0xFFFC then
        self.controlRegister = byteValue
        return true
    end

    if normalized >= 0xFFFD and normalized <= 0xFFFF then
        local slot = normalized - 0xFFFD
        self.bankRegisters[slot] = byteValue
        return true
    end

    -- Ordinary writes to ROM are ignored by this mapper.
    return false
end

function SegaMapper:getControlRegister()
    return self.controlRegister
end

function SegaMapper:getBankRegister(slot)
    assert(
        type(slot) == "number" and slot % 1 == 0 and slot >= 0 and slot <= 2,
        "Mapper slot must be 0, 1 or 2"
    )
    return self.bankRegisters[slot]
end

return SegaMapper
