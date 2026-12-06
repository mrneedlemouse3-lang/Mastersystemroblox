--[[
    Gearsystem Core - Sega 8-bit cartridge header inspection

    Reads the standard 16-byte TMR SEGA header used by Master System and
    Game Gear software. This module reports metadata only: it never rejects
    a ROM for a missing/incorrect header, never selects a mapper and never
    assumes the declared ROM size equals the actual dump length.
]]
local CartridgeHeader = {}

local HEADER_SIZE = 16
local SIGNATURE = {
    0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41, -- "TMR SEGA"
}
local HEADER_OFFSETS = {
    0x7FF0,
    0x3FF0,
    0x1FF0,
}
local REGION_NAMES = {
    [0x3] = "Master System (Japan)",
    [0x4] = "Master System (Export)",
    [0x5] = "Game Gear (Japan)",
    [0x6] = "Game Gear (Export)",
    [0x7] = "Game Gear (International)",
}
local ROM_SIZE_BYTES = {
    [0x0A] = 8 * 1024,
    [0x0B] = 16 * 1024,
    [0x0C] = 32 * 1024,
    [0x0D] = 48 * 1024,
    [0x0E] = 64 * 1024,
    [0x0F] = 128 * 1024,
    [0x00] = 256 * 1024,
    [0x01] = 512 * 1024,
    [0x02] = 1024 * 1024,
}

local function decodeProductCode(lowByte, highByte, extraNibble)
    -- The two packed-BCD bytes are stored low byte first. The extra
    -- hexadecimal digit occupies the high nibble of the version byte.
    local packed = highByte * 0x100 + lowByte
    local digits = {
        math.floor(packed / 0x1000),
        math.floor(packed / 0x0100) % 0x10,
        math.floor(packed / 0x0010) % 0x10,
        packed % 0x10,
    }

    for _, digit in ipairs(digits) do
        if digit > 9 then
            return nil, false
        end
    end

    local bcd = string.char(
        0x30 + digits[1],
        0x30 + digits[2],
        0x30 + digits[3],
        0x30 + digits[4]
    )
    if extraNibble == 0 then
        return bcd, true
    end
    return tostring(extraNibble) .. bcd, true
end

local function hasSignatureAt(romBytes, offset)
    if #romBytes < offset + HEADER_SIZE then
        return false
    end

    for index = 1, #SIGNATURE do
        if romBytes[offset + index] ~= SIGNATURE[index] then
            return false
        end
    end
    return true
end

local function findHeader(romBytes)
    for _, offset in ipairs(HEADER_OFFSETS) do
        if hasSignatureAt(romBytes, offset) then
            return offset
        end
    end
    return nil
end

function CartridgeHeader.inspect(romBytes)
    assert(type(romBytes) == "table", "ROM must be provided as a byte array")
    assert(#romBytes > 0, "ROM cannot be empty")

    local actualSize = #romBytes
    local offset = findHeader(romBytes)
    if offset == nil then
        return {
            headerPresent = false,
            headerOffset = nil,
            headerSize = 0,
            actualSizeBytes = actualSize,
            regionCode = nil,
            regionName = nil,
            system = nil,
            romSizeCode = nil,
            declaredSizeBytes = nil,
            declaredSizeMatchesDump = nil,
            checksum = nil,
            checksumRangeCode = nil,
            checksumValidation = "not_checked",
            productCodeBytes = nil,
            productCode = nil,
            productCodeValid = false,
            productCodeExtraNibble = nil,
            version = nil,
            warnings = { "TMR SEGA header not found at $1FF0, $3FF0 or $7FF0" },
        }
    end

    local function byteAt(relativeOffset)
        return romBytes[offset + relativeOffset + 1]
    end

    for relativeOffset = 0, HEADER_SIZE - 1 do
        local value = byteAt(relativeOffset)
        assert(
            type(value) == "number"
                and value % 1 == 0
                and value >= 0
                and value <= 0xFF,
            string.format(
                "TMR SEGA header byte at ROM offset 0x%X must be an integer from 0 to 255",
                offset + relativeOffset
            )
        )
    end

    local regionAndSize = byteAt(15)
    local regionCode = math.floor(regionAndSize / 0x10)
    local romSizeCode = regionAndSize % 0x10
    local declaredSize = ROM_SIZE_BYTES[romSizeCode]
    local regionName = REGION_NAMES[regionCode]
    local isMasterSystem = regionCode == 0x3 or regionCode == 0x4
    local isGameGear = regionCode >= 0x5 and regionCode <= 0x7
    local checksum = byteAt(10) + byteAt(11) * 0x100
    local productByte1 = byteAt(12)
    local productByte2 = byteAt(13)
    local productByte3 = byteAt(14)
    local productExtraNibble = math.floor(productByte3 / 0x10)
    local productCode, productCodeValid = decodeProductCode(
        productByte1, productByte2, productExtraNibble
    )
    local warnings = {}

    if regionName == nil then
        table.insert(warnings, string.format(
            "Unknown TMR SEGA region code 0x%X", regionCode
        ))
    end

    if declaredSize == nil then
        table.insert(warnings, string.format(
            "Unknown TMR SEGA ROM size code 0x%X", romSizeCode
        ))
    elseif declaredSize ~= actualSize then
        -- Real ROM headers may deliberately declare a smaller checksum
        -- window than the complete dump. This is diagnostic, not fatal.
        table.insert(warnings, string.format(
            "Declared ROM size (%d bytes) differs from dump size (%d bytes)",
            declaredSize,
            actualSize
        ))
    end

    if romSizeCode == 0x0D or romSizeCode == 0x02 then
        table.insert(warnings, string.format(
            "ROM size code 0x%X is known to cause checksum issues in some BIOS versions",
            romSizeCode
        ))
    end

    if isGameGear then
        table.insert(warnings,
            "Header identifies Game Gear software, not Master System software")
    elseif not isMasterSystem and regionName == nil then
        table.insert(warnings,
            "Header region does not identify a supported SMS/Game Gear system")
    end

    return {
        headerPresent = true,
        headerOffset = offset,
        headerSize = HEADER_SIZE,
        actualSizeBytes = actualSize,
        regionAndSizeByte = regionAndSize,
        regionCode = regionCode,
        regionName = regionName,
        system = isMasterSystem and "Master System"
            or (isGameGear and "Game Gear" or "Unknown"),
        isMasterSystem = isMasterSystem,
        isGameGear = isGameGear,
        romSizeCode = romSizeCode,
        declaredSizeBytes = declaredSize,
        declaredSizeMatchesDump = declaredSize ~= nil
            and declaredSize == actualSize,
        -- The checksum field is stored little-endian. Its verification
        -- range depends on the low nibble and is intentionally not computed
        -- yet; malformed and inconsistent commercial headers are common.
        checksum = checksum,
        checksumRangeCode = romSizeCode,
        checksumValidation = "not_checked",
        reservedBytes = { byteAt(8), byteAt(9) },
        productCodeBytes = { productByte1, productByte2, productByte3 },
        productCode = productCode,
        productCodeValid = productCodeValid,
        productCodeExtraNibble = productExtraNibble,
        version = productByte3 % 0x10,
        warnings = warnings,
    }
end

-- BIOS checksum windows documented for the standard Sega mapper.
-- Offsets are zero-based and end-exclusive. The 16-byte header at $7FF0
-- is outside the first range, so the stored checksum field is not summed.
local CHECKSUM_RANGES = {
    [0x0C] = {
        { 0x0000, 0x7FF0 },
    },
    [0x0E] = {
        { 0x0000, 0x7FF0 },
        { 0x8000, 0x20000 },
    },
    [0x0F] = {
        { 0x0000, 0x7FF0 },
        { 0x8000, 0x20000 },
    },
    [0x00] = {
        { 0x0000, 0x7FF0 },
        { 0x8000, 0x20000 },
        { 0x20000, 0x40000 },
    },
}

local function copyRanges(ranges)
    local result = {}
    for index, range in ipairs(ranges) do
        result[index] = {
            startOffset = range[1],
            endOffset = range[2],
        }
    end
    return result
end

function CartridgeHeader.verifyChecksum(romBytes, metadata, mapperProfile)
    assert(type(romBytes) == "table", "ROM must be provided as a byte array")
    assert(type(metadata) == "table", "Cartridge metadata must be a table")

    local function notChecked(reason)
        return {
            status = "not_checked",
            reason = reason,
            storedChecksum = metadata.checksum,
            calculatedChecksum = nil,
            ranges = {},
            bytesChecked = 0,
        }
    end

    if metadata.headerPresent ~= true then
        return notChecked("header_missing")
    end
    if mapperProfile ~= "sega" then
        return notChecked("standard_sega_mapper_not_confirmed")
    end
    if metadata.headerOffset ~= 0x7FF0 then
        return notChecked("checksum_header_offset_not_supported")
    end
    if metadata.regionCode ~= 0x4 then
        return notChecked("export_sms_bios_checksum_not_applicable")
    end

    local ranges = CHECKSUM_RANGES[metadata.checksumRangeCode]
    if ranges == nil then
        return notChecked("checksum_range_code_not_supported")
    end

    local requiredSize = 0
    local bytesChecked = 0
    for _, range in ipairs(ranges) do
        requiredSize = math.max(requiredSize, range[2])
        bytesChecked = bytesChecked + (range[2] - range[1])
    end
    if #romBytes < requiredSize then
        return {
            status = "incomplete",
            reason = "checksum_range_extends_beyond_rom_dump",
            storedChecksum = metadata.checksum,
            calculatedChecksum = nil,
            ranges = copyRanges(ranges),
            bytesChecked = 0,
            requiredSizeBytes = requiredSize,
            actualSizeBytes = #romBytes,
        }
    end

    local checksum = 0
    for _, range in ipairs(ranges) do
        for offset = range[1], range[2] - 1 do
            local value = romBytes[offset + 1]
            assert(
                type(value) == "number"
                    and value % 1 == 0
                    and value >= 0
                    and value <= 0xFF,
                string.format(
                    "ROM byte at checksum offset 0x%X must be an integer from 0 to 255",
                    offset
                )
            )
            checksum = (checksum + value) % 0x10000
        end
    end

    local matches = checksum == metadata.checksum
    local reason = nil
    if not matches then
        reason = "stored_checksum_differs_from_calculated_value"
    end
    return {
        status = matches and "verified" or "mismatch",
        reason = reason,
        storedChecksum = metadata.checksum,
        calculatedChecksum = checksum,
        ranges = copyRanges(ranges),
        bytesChecked = bytesChecked,
        requiredSizeBytes = requiredSize,
        actualSizeBytes = #romBytes,
    }
end

return CartridgeHeader
