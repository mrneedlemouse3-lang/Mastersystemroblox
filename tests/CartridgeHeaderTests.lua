-- Deterministic tests for TMR SEGA cartridge metadata inspection.
local Core = game:GetService("ReplicatedStorage")
    :WaitForChild("Gearsystem")
    :WaitForChild("Core")
local CartridgeHeader = require(Core:WaitForChild("CartridgeHeader"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function makeROM(size, headerOffset, regionAndSize)
    local rom = table.create and table.create(size) or {}
    for index = 1, size do
        rom[index] = 0xFF
    end

    if headerOffset ~= nil then
        local bytes = {
            0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41,
            0x00, 0x00, -- reserved
            0xE2, 0x16, -- checksum $16E2, little-endian
            0x26, 0x70, 0x21, -- packed product bytes + version 1
            regionAndSize,
        }
        for index, value in ipairs(bytes) do
            rom[headerOffset + index] = value
        end
    end
    return rom
end

local function containsWarning(metadata, fragment)
    for _, warning in ipairs(metadata.warnings) do
        if string.find(warning, fragment, 1, true) ~= nil then
            return true
        end
    end
    return false
end

local function run()
    -- Standard 32 KiB export SMS cartridge header at $7FF0.
    do
        local rom = makeROM(0x8000, 0x7FF0, 0x4C)
        local metadata = CartridgeHeader.inspect(rom)
        expectEqual(metadata.headerPresent, true, "TMR header present")
        expectEqual(metadata.headerOffset, 0x7FF0, "standard header offset")
        expectEqual(metadata.headerSize, 16, "header length")
        expectEqual(metadata.actualSizeBytes, 0x8000, "actual ROM size")
        expectEqual(metadata.regionCode, 4, "SMS export region code")
        expectEqual(metadata.regionName, "Master System (Export)", "SMS export label")
        expectEqual(metadata.system, "Master System", "SMS platform")
        expectEqual(metadata.isMasterSystem, true, "SMS compatible region")
        expectEqual(metadata.isGameGear, false, "not Game Gear")
        expectEqual(metadata.romSizeCode, 0x0C, "32 KiB size code")
        expectEqual(metadata.declaredSizeBytes, 0x8000, "declared 32 KiB")
        expectEqual(metadata.declaredSizeMatchesDump, true, "declared size matches dump")
        expectEqual(metadata.checksum, 0x16E2, "little-endian checksum field")
        expectEqual(metadata.checksumRangeCode, 0x0C, "checksum range selector")
        expectEqual(metadata.checksumValidation, "not_checked",
            "checksum is not falsely reported as validated")
        expectEqual(metadata.productCodeBytes[1], 0x26, "raw product code byte 1")
        expectEqual(metadata.productCodeBytes[2], 0x70, "raw product code byte 2")
        expectEqual(metadata.productCode, "27026", "decoded product code")
        expectEqual(metadata.productCodeValid, true, "valid product BCD")
        expectEqual(metadata.productCodeExtraNibble, 2, "product code high nibble")
        expectEqual(metadata.version, 1, "header version nibble")
        expectEqual(#metadata.warnings, 0, "valid metadata has no warnings")
    end

    -- The BIOS can search at $3FF0 and $1FF0 for smaller cartridges.
    do
        local sixteenKB = CartridgeHeader.inspect(
            makeROM(0x4000, 0x3FF0, 0x4B)
        )
        expectEqual(sixteenKB.headerOffset, 0x3FF0, "16 KiB header location")
        expectEqual(sixteenKB.declaredSizeBytes, 0x4000, "16 KiB declared size")

        local eightKB = CartridgeHeader.inspect(
            makeROM(0x2000, 0x1FF0, 0x3A)
        )
        expectEqual(eightKB.headerOffset, 0x1FF0, "8 KiB header location")
        expectEqual(eightKB.regionName, "Master System (Japan)", "SMS Japan region")
        expectEqual(eightKB.romSizeCode, 0x0A, "8 KiB size code")
        expectEqual(eightKB.declaredSizeBytes, 0x2000, "8 KiB declared size")
    end

    -- When multiple signatures exist, the standard $7FF0 header has priority.
    do
        local rom = makeROM(0x8000, 0x3FF0, 0x4B)
        local bytes = {
            0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41,
        }
        for index, value in ipairs(bytes) do
            rom[0x7FF0 + index] = value
        end
        rom[0x7FFA + 1] = 0x00
        rom[0x7FFA + 2] = 0x00
        rom[0x7FFF + 1] = 0x4C
        local metadata = CartridgeHeader.inspect(rom)
        expectEqual(metadata.headerOffset, 0x7FF0, "preferred standard offset")
        expectEqual(metadata.romSizeCode, 0x0C, "preferred header size code")
    end

    -- Game Gear regions are identified but not silently accepted as SMS.
    do
        local gameGear = CartridgeHeader.inspect(
            makeROM(0x8000, 0x7FF0, 0x5C)
        )
        expectEqual(gameGear.system, "Game Gear", "Game Gear platform")
        expectEqual(gameGear.isGameGear, true, "Game Gear region")
        expectEqual(gameGear.isMasterSystem, false, "Game Gear is not SMS")
        assert(containsWarning(gameGear, "Game Gear"),
            "Game Gear metadata must include a platform warning")
    end

    -- A declared size mismatch is diagnostic only; dumps can be larger than
    -- the checksum/size code without becoming invalid or being truncated.
    do
        local rom = makeROM(0x40000, 0x7FF0, 0x4C)
        local metadata = CartridgeHeader.inspect(rom)
        expectEqual(metadata.headerPresent, true, "mismatched dump still has header")
        expectEqual(metadata.actualSizeBytes, 0x40000, "full dump size retained")
        expectEqual(metadata.declaredSizeBytes, 0x8000, "header declared size retained")
        expectEqual(metadata.declaredSizeMatchesDump, false, "size mismatch reported")
        assert(containsWarning(metadata, "differs from dump size"),
            "mismatched size should be reported as a warning")
    end

    -- Unknown region and size codes remain inspectable and produce warnings.
    do
        local metadata = CartridgeHeader.inspect(
            makeROM(0x8000, 0x7FF0, 0x89)
        )
        expectEqual(metadata.headerPresent, true, "unknown codes retain header")
        expectEqual(metadata.regionCode, 8, "unknown region code preserved")
        expectEqual(metadata.romSizeCode, 9, "unknown size code preserved")
        expectEqual(metadata.regionName, nil, "unknown region is not guessed")
        expectEqual(metadata.declaredSizeBytes, nil, "unknown size is not guessed")
        assert(containsWarning(metadata, "Unknown TMR SEGA region"),
            "unknown region warning")
        assert(containsWarning(metadata, "Unknown TMR SEGA ROM size"),
            "unknown size warning")
    end

    -- The packed-BCD product code uses the extra nibble as a decimal
    -- prefix, while retaining raw bytes. The nibble 5 plus BCD 3412 is 53412.
    do
        local rom = makeROM(0x8000, 0x7FF0, 0x4C)
        rom[0x7FFC + 1] = 0x12
        rom[0x7FFC + 2] = 0x34
        rom[0x7FFC + 3] = 0x50
        local metadata = CartridgeHeader.inspect(rom)
        expectEqual(metadata.productCode, "53412",
            "product code prefix and little-endian BCD decode")
        expectEqual(metadata.productCodeValid, true,
            "valid packed BCD product code")
    end

    -- Invalid BCD nibbles do not get converted into a fabricated product ID.
    do
        local rom = makeROM(0x8000, 0x7FF0, 0x4C)
        rom[0x7FFC + 1] = 0xFA
        local metadata = CartridgeHeader.inspect(rom)
        expectEqual(metadata.productCode, nil,
            "invalid BCD product code remains undecoded")
        expectEqual(metadata.productCodeValid, false,
            "invalid BCD product code is marked invalid")
        expectEqual(metadata.productCodeBytes[1], 0xFA,
            "invalid raw product code byte is still preserved")
    end

    -- Known problematic checksum-range size codes are flagged without
    -- discarding the header or inventing an invalidity decision.
    do
        local buggySize = CartridgeHeader.inspect(
            makeROM(0xC000, 0x7FF0, 0x4D)
        )
        expectEqual(buggySize.declaredSizeBytes, 48 * 1024,
            "48 KiB size code remains decoded")
        assert(containsWarning(buggySize, "checksum issues"),
            "known problematic checksum size code warning")
    end

    -- A matching signature with malformed remaining header bytes fails with
    -- a clear byte-array validation error rather than a nil arithmetic error.
    do
        local malformed = makeROM(0x8000, 0x7FF0, 0x4C)
        malformed[0x7FFA + 1] = "not-a-byte"
        local ok, message = pcall(function()
            CartridgeHeader.inspect(malformed)
        end)
        expectEqual(ok, false, "malformed TMR header byte")
        assert(string.find(tostring(message), "TMR SEGA header byte", 1, true) ~= nil,
            "malformed header reports the exact validation contract")
    end

    -- Standard export SMS BIOS checksum for size code C covers $0000-$7FEF.
    -- The checksum bytes live in the excluded header and therefore do not
    -- contribute to this calculation.
    do
        local rom = makeROM(0x8000, 0x7FF0, 0x4C)
        for address = 0, 0x7FEF do
            rom[address + 1] = 0x00
        end
        rom[0x7FFA + 1] = 0x00
        rom[0x7FFA + 2] = 0x00

        local metadata = CartridgeHeader.inspect(rom)
        local checksum = CartridgeHeader.verifyChecksum(rom, metadata, "sega")
        expectEqual(checksum.status, "verified", "valid 32 KiB BIOS checksum")
        expectEqual(checksum.storedChecksum, 0, "stored zero checksum")
        expectEqual(checksum.calculatedChecksum, 0, "calculated zero checksum")
        expectEqual(checksum.bytesChecked, 0x7FF0, "32 KiB checksum range length")
        expectEqual(checksum.ranges[1].startOffset, 0, "checksum range start")
        expectEqual(checksum.ranges[1].endOffset, 0x7FF0, "checksum range end")
        expectEqual(checksum.reason, nil, "valid checksum has no failure reason")

        rom[0x0100 + 1] = 0x01
        local mismatch = CartridgeHeader.verifyChecksum(
            rom,
            CartridgeHeader.inspect(rom),
            "sega"
        )
        expectEqual(mismatch.status, "mismatch", "damaged ROM checksum mismatch")
        expectEqual(mismatch.calculatedChecksum, 1, "mismatch calculated value")
        expectEqual(mismatch.reason,
            "stored_checksum_differs_from_calculated_value",
            "checksum mismatch reason")
    end

    -- Size code F includes the first 32 KiB and the banked range through
    -- $1FFFF under the standard Sega mapper checksum sequence.
    do
        local rom = makeROM(0x20000, 0x7FF0, 0x4F)
        for address = 0, 0x7FEF do
            rom[address + 1] = 0x00
        end
        for address = 0x8000, 0x1FFFF do
            rom[address + 1] = 0x00
        end
        rom[0x7FFA + 1] = 0x00
        rom[0x7FFA + 2] = 0x00

        local checksum = CartridgeHeader.verifyChecksum(
            rom, CartridgeHeader.inspect(rom), "sega"
        )
        expectEqual(checksum.status, "verified", "valid 128 KiB BIOS checksum")
        expectEqual(checksum.bytesChecked, 0x1FFF0,
            "128 KiB checksum windows length")
        expectEqual(#checksum.ranges, 2, "128 KiB checksum range count")
        expectEqual(checksum.ranges[2].startOffset, 0x8000,
            "upper checksum range start")
        expectEqual(checksum.ranges[2].endOffset, 0x20000,
            "upper checksum range end")
    end

    -- Size code 0 extends the standard Sega checksum to 256 KiB.
    do
        local rom = makeROM(0x40000, 0x7FF0, 0x40)
        for address = 0, 0x7FEF do
            rom[address + 1] = 0x00
        end
        for address = 0x8000, 0x3FFFF do
            rom[address + 1] = 0x00
        end
        rom[0x7FFA + 1] = 0x00
        rom[0x7FFA + 2] = 0x00

        local checksum = CartridgeHeader.verifyChecksum(
            rom, CartridgeHeader.inspect(rom), "sega"
        )
        expectEqual(checksum.status, "verified", "valid 256 KiB BIOS checksum")
        expectEqual(checksum.bytesChecked, 0x3FFF0,
            "256 KiB checksum window length")
        expectEqual(#checksum.ranges, 3, "256 KiB checksum range count")
        expectEqual(checksum.ranges[3].startOffset, 0x20000,
            "third checksum range start")
        expectEqual(checksum.ranges[3].endOffset, 0x40000,
            "third checksum range end")
    end

    -- Unsupported mapper/region/range and truncated checksum windows are not
    -- labelled as invalid. A real BIOS may use mapper-specific bank paging.
    do
        local rom = makeROM(0x8000, 0x7FF0, 0x4C)
        local metadata = CartridgeHeader.inspect(rom)
        local wrongMapper = CartridgeHeader.verifyChecksum(rom, metadata, "codemasters")
        expectEqual(wrongMapper.status, "not_checked", "Codemasters checksum not inferred")
        expectEqual(wrongMapper.reason, "standard_sega_mapper_not_confirmed",
            "non-standard mapper reason")

        local noMapper = CartridgeHeader.verifyChecksum(rom, metadata)
        expectEqual(noMapper.status, "not_checked", "mapper must be explicit")

        local japanese = makeROM(0x8000, 0x7FF0, 0x3C)
        local japaneseResult = CartridgeHeader.verifyChecksum(
            japanese, CartridgeHeader.inspect(japanese), "sega"
        )
        expectEqual(japaneseResult.status, "not_checked",
            "Japanese SMS header is not export BIOS checksum target")
        expectEqual(japaneseResult.reason, "export_sms_bios_checksum_not_applicable",
            "Japanese checksum reason")

        local unsupportedSize = makeROM(0xC000, 0x7FF0, 0x4D)
        local unsupportedResult = CartridgeHeader.verifyChecksum(
            unsupportedSize, CartridgeHeader.inspect(unsupportedSize), "sega"
        )
        expectEqual(unsupportedResult.status, "not_checked",
            "buggy 48 KiB checksum range not validated")
        expectEqual(unsupportedResult.reason, "checksum_range_code_not_supported",
            "unsupported range reason")

        local shortDump = makeROM(0x10000, 0x7FF0, 0x4F)
        local incomplete = CartridgeHeader.verifyChecksum(
            shortDump, CartridgeHeader.inspect(shortDump), "sega"
        )
        expectEqual(incomplete.status, "incomplete",
            "short dump does not produce false checksum mismatch")
        expectEqual(incomplete.requiredSizeBytes, 0x20000,
            "required checksum range length")
        expectEqual(incomplete.actualSizeBytes, 0x10000,
            "actual short dump length")
    end

    -- Missing and truncated signatures return a safe not-present result.
    do
        local noHeader = CartridgeHeader.inspect(makeROM(0x8000, nil))
        expectEqual(noHeader.headerPresent, false, "missing header")
        expectEqual(noHeader.actualSizeBytes, 0x8000, "headerless actual size")
        expectEqual(noHeader.checksum, nil, "headerless checksum")

        local shortROM = { 0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41 }
        local truncated = CartridgeHeader.inspect(shortROM)
        expectEqual(truncated.headerPresent, false, "truncated header is not accepted")
    end

    return true
end

return { run = run }
