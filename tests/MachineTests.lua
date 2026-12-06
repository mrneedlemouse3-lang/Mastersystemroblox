-- Deterministic integration tests for a complete SMS machine instance.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Core = ReplicatedStorage:WaitForChild("Gearsystem"):WaitForChild("Core")
local Machine = require(Core:WaitForChild("Machine"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function makeROM(program)
    local rom = {}
    for index = 1, 0x4000 do
        rom[index] = 0x00 -- NOP-filled 16 KiB test cartridge.
    end
    for address, value in pairs(program or {}) do
        rom[address + 1] = value
    end
    return rom
end

local function run()
    -- Machine snapshots expose standard TMR SEGA cartridge metadata while
    -- keeping a size mismatch diagnostic-only and preserving the complete ROM.
    do
        local rom = makeROM()
        local headerOffset = 0x3FF0
        local header = {
            0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41,
            0x00, 0x00, 0xE2, 0x16, 0x26, 0x70, 0x20, 0x4C,
        }
        for index, value in ipairs(header) do
            rom[headerOffset + index] = value
        end

        local machine = Machine.new(rom)
        local cartridge = machine:getSnapshot().cartridge
        expectEqual(cartridge.headerPresent, true,
            "machine detects TMR SEGA header")
        expectEqual(cartridge.headerOffset, 0x3FF0,
            "machine reports detected header offset")
        expectEqual(cartridge.regionName, "Master System (Export)",
            "machine exposes cartridge region")
        expectEqual(cartridge.romSizeCode, 0x0C,
            "machine exposes declared ROM size code")
        expectEqual(cartridge.declaredSizeBytes, 0x8000,
            "machine exposes declared ROM capacity")
        expectEqual(cartridge.actualSizeBytes, 0x4000,
            "machine preserves actual ROM size separately")
        expectEqual(cartridge.declaredSizeMatchesDump, false,
            "machine reports size mismatch without rejecting cartridge")
        expectEqual(cartridge.checksumValidation, "not_checked",
            "parser does not claim checksum was validated")
        expectEqual(machine:getSnapshot().cartridgeChecksum.status, "not_checked",
            "non-standard header offset does not receive guessed checksum result")
        expectEqual(machine.mapper.romSize, 0x4000,
            "machine keeps mapper ROM at full supplied length")

        local snapshot = machine:getSnapshot()
        snapshot.cartridge.reservedBytes[1] = 0xFF
        snapshot.cartridge.productCodeBytes[1] = 0xFF
        snapshot.cartridge.warnings[1] = "external mutation"
        expectEqual(machine.cartridge.reservedBytes[1], 0x00,
            "cartridge snapshot reserved bytes are defensive copies")
        expectEqual(machine.cartridge.productCodeBytes[1], 0x26,
            "cartridge snapshot product bytes are defensive copies")
        assert(machine.cartridge.warnings[1] ~= "external mutation",
            "cartridge snapshot warnings are defensive copies")
    end

    -- Machine performs the safe standard Sega export checksum check when the
    -- header, mapper profile, offset and declared checksum range are known.
    do
        local rom = {}
        for index = 1, 0x8000 do
            rom[index] = 0x00 -- Zero-filled data has a zero 32 KiB checksum.
        end
        local header = {
            0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41,
            0x00, 0x00, 0x00, 0x00, -- reserved and checksum
            0x26, 0x70, 0x20, -- packed product code and revision
            0x4C, -- SMS export, 32 KiB checksum range
        }
        for index, value in ipairs(header) do
            rom[0x7FF0 + index] = value
        end

        local machine = Machine.new(rom)
        local checksum = machine:getSnapshot().cartridgeChecksum
        expectEqual(checksum.status, "verified",
            "machine validates standard Sega export checksum")
        expectEqual(checksum.calculatedChecksum, 0,
            "machine calculated checksum")
        expectEqual(checksum.storedChecksum, 0,
            "machine stored checksum")
        expectEqual(checksum.bytesChecked, 0x7FF0,
            "machine checksum range")

        local snapshot = machine:getSnapshot()
        snapshot.cartridgeChecksum.ranges[1].endOffset = 0
        expectEqual(machine.cartridgeChecksum.ranges[1].endOffset, 0x7FF0,
            "checksum ranges in snapshots are defensive deep copies")
    end

    -- One Machine owns and wires the CPU, memory, Sega mapper, I/O bus and VDP.
    do
        local machine = Machine.new(makeROM({
            [0] = 0x3E, [1] = 0x34, -- LD A,$34
            [2] = 0xD3, [3] = 0xBF, -- OUT ($BF),A - command byte 1
            [4] = 0x3E, [5] = 0x52, -- LD A,$52
            [6] = 0xD3, [7] = 0xBF, -- OUT ($BF),A - VRAM write command
            [8] = 0x3E, [9] = 0xA5, -- LD A,$A5
            [10] = 0xD3, [11] = 0xBE, -- OUT ($BE),A - VRAM data
        }))

        expectEqual(machine:step(), 7, "machine LD A,n")
        expectEqual(machine:step(), 11, "machine OUT control byte one")
        expectEqual(machine:step(), 7, "machine second LD A,n")
        expectEqual(machine:step(), 11, "machine OUT control byte two")
        expectEqual(machine:step(), 7, "machine third LD A,n")
        expectEqual(machine:step(), 11, "machine OUT VDP data")
        expectEqual(machine.vdp:readVRAM(0x1234), 0xA5,
            "single machine wires Z80 output to VDP VRAM")
        expectEqual(machine:getTotalTStates(), machine.cpu:getTotalTStates(),
            "machine and CPU clocks remain synchronized")
        expectEqual(machine.vdp:getSnapshot().tStatesIntoScanline, 54,
            "VDP clock advances after every completed instruction")
    end

    -- Machine options select hardware/region and provide an independent RAM
    -- fill profile; reset restores all machine components without unmapping I/O.
    do
        local machine = Machine.new(makeROM(), {
            region = "pal",
            hardwareProfile = "sms1",
            ramFillValue = 0xA5,
        })
        expectEqual(machine.vdp.region, "pal", "machine PAL region")
        expectEqual(machine.psg:getSnapshot().inputClockHz, 3546893,
            "machine PAL PSG input clock")
        expectEqual(machine.vdp.hardwareProfile, "sms1", "machine SMS1 VDP profile")
        expectEqual(machine.vdp:getTStatesPerScanline(), 230, "machine PAL line length")
        expectEqual(machine.memory:read(0xC000), 0xA5, "configured RAM fill")
        machine.memory:write(0xC000, 0x55)
        machine:step()
        machine.vdp:writeControl(0x20)
        machine:reset()

        expectEqual(machine:getTotalTStates(), 0, "machine reset clock")
        expectEqual(machine.cpu:getTotalTStates(), 0, "CPU reset clock")
        expectEqual(machine.vdp:getScanline(), 0, "VDP reset scanline")
        expectEqual(machine.memory:read(0xC000), 0xA5, "RAM reset restores configured fill")
        expectEqual(machine.vdp:getSnapshot().controlLatchPending, false,
            "VDP reset clears command latch")
        expectEqual(machine.ioBus:write(0x00BF, 0x20), true,
            "VDP remains mapped after machine reset")
    end

    -- Machine.runFor advances CPU and VDP together. VINT raises the Z80 line
    -- at the configured in-scanline phase and the next instruction boundary
    -- accepts the interrupt.
    do
        local machine = Machine.new(makeROM(), {
            cpuState = {
                IFF1 = true,
                IFF2 = true,
                interruptMode = 1,
            },
        })
        machine.ioBus:write(0x00BF, 0x20)
        machine.ioBus:write(0x00BF, 0x81) -- Enable VINT.
        local budget = 192 * 228 + 202
        local consumed = machine:runFor(budget)
        expectEqual(consumed, budget + 2,
            "machine scheduler rounds up to whole CPU instructions")
        expectEqual(machine:getFrameCount(), 0, "first frame has not wrapped")
        expectEqual(machine.vdp:isFrameInterruptPending(), true,
            "machine VDP VINT is pending")
        expectEqual(machine.cpu:isINTLineAsserted(), true,
            "machine forwards VDP VINT to Z80 INT")
        expectEqual(machine:step(), 13, "machine accepts VDP interrupt")
        expectEqual(machine.cpu:getRegisters():get16("PC"), 0x0038,
            "machine interrupt vector IM 1")
        expectEqual(machine:getTotalTStates(), machine.cpu:getTotalTStates(),
            "machine clock remains equal to CPU clock after IRQ acknowledge")
    end

    -- Machine exposes a palette-indexed frame without forcing Roblox rendering.
    do
        local machine = Machine.new(makeROM())
        machine.vdp:writeControl(0x04)
        machine.vdp:writeControl(0x80) -- Enable Mode 4.
        machine.vdp:writeControl(0x40)
        machine.vdp:writeControl(0x81) -- Enable display.
        local frame = machine:getVideoFrame()
        expectEqual(#frame, 192, "machine frame height")
        expectEqual(#frame[1], 256, "machine frame width")
    end

    -- The integrated machine routes PSG writes through $7F and exposes
    -- controller input on $DC/$DD. Optional PCM capture follows CPU time.
    do
        local machine = Machine.new(makeROM({
            [0] = 0x3E, [1] = 0x90, -- LD A,$90: channel 0 maximum volume
            [2] = 0xD3, [3] = 0x7F, -- OUT ($7F),A
            [4] = 0x3E, [5] = 0x8E, -- LD A,$8E: channel 0 tone low nibble
            [6] = 0xD3, [7] = 0x7F,
            [8] = 0x3E, [9] = 0x0F, -- LD A,$0F: tone high six bits
            [10] = 0xD3, [11] = 0x7F,
        }), { sampleRate = 44100 })

        for _ = 1, 6 do
            machine:step()
        end
        local psgState = machine.psg:getSnapshot()
        expectEqual(psgState.toneRegisters[1], 0x0FE,
            "Z80 OUT $7F configures PSG tone divider")
        expectEqual(psgState.volumeRegisters[1], 0,
            "Z80 OUT $7F configures PSG channel volume")
        machine.ioBus:write(0x007E, 0x9F)
        expectEqual(machine.psg:getSnapshot().volumeRegisters[1], 15,
            "PSG also accepts writes mirrored through $7E")
        machine.ioBus:write(0x007F, 0x90)
        expectEqual(machine.psg:getSnapshot().volumeRegisters[1], 0,
            "PSG writes remain available at the H-counter port $7F")

        machine:setControllerButton(1, "Up", true)
        expectEqual(machine.ioBus:read(0x00DC), 0xFE,
            "controller P1 input is visible at $DC")
        expectEqual(machine.ioBus:read(0x00C0), 0xFE,
            "controller P1 input is visible through $DC mirror")
        expectEqual(machine:getSnapshot().controllers.portDC, 0xFE,
            "machine snapshot includes controller state")
        expectEqual(machine:getSnapshot().q, 0,
            "machine snapshot includes reset Z80 Q latch")

        expectEqual(machine:runFor(1000), 1000,
            "integrated PSG advances with machine T-states")
        local audioSamples = machine:drainAudioSamples()
        expectEqual(#audioSamples, 12,
            "machine exposes CPU-clocked PCM samples")

        machine:reset()
        expectEqual(machine.psg:getSnapshot().toneRegisters[1], 0,
            "machine reset resets PSG registers")
        expectEqual(machine.ioBus:read(0x00DC), 0xFF,
            "machine reset releases controller buttons")
    end

    -- The VDP H counter is captured by either controller TH output edge and
    -- remains readable at $7F while the PSG continues to accept writes there.
    do
        local machine = Machine.new(makeROM())
        machine.vdp:advanceTStates(31)
        expectEqual(machine.vdp:getCurrentHCounter(), 0x00,
            "integrated VDP reaches active-display H-counter phase")
        expectEqual(machine.controllers:writeControl(0xDD), true,
            "P1 TH output transition is accepted")
        local captured = machine.vdp:getSnapshot().hCounterLatched
        expectEqual(captured, 0x00, "P1 TH edge captures the VDP counter")
        expectEqual(machine.vdp:getSnapshot().hCounterLatchValid, true,
            "Machine connects controller TH to VDP latch")
        machine.vdp:advanceTStates(64)
        expectEqual(machine.ioBus:read(0x007F), captured,
            "CPU reads the captured value through $7F")
        machine.ioBus:write(0x007F, 0x90)
        expectEqual(machine.psg:getSnapshot().volumeRegisters[1], 0,
            "same $7F address still routes writes to the PSG")
        expectEqual(machine.ioBus:read(0x007F), captured,
            "PSG write does not disturb the H-counter latch")
        machine:reset()
        expectEqual(machine.vdp:getSnapshot().hCounterLatchValid, false,
            "Machine reset clears the VDP H-counter latch")
        expectEqual(machine.ioBus:read(0x007F), 0x00,
            "reset H-counter latch returns its deterministic placeholder")
    end

    -- Port $3E controls the cartridge window, work RAM and controller I/O
    -- independently; reset restores the direct-cartridge machine profile.
    do
        local machine = Machine.new(makeROM())
        expectEqual(machine.memoryControl:getValue(), 0xAB,
            "machine starts with BIOS-post-boot cartridge profile")
        expectEqual(machine.memoryBus:read(0x0000), 0,
            "machine cartridge starts enabled")
        machine.memoryBus:write(0xC000, 0x5A)

        machine.ioBus:write(0x003E, 0xEB) -- Disable cartridge.
        expectEqual(machine.memoryBus:read(0x0000), 0xFF,
            "memory control disables cartridge ROM")
        expectEqual(machine.memoryBus:read(0xC000), 0x5A,
            "cartridge disable preserves internal RAM")
        machine.ioBus:write(0x003E, 0xBB) -- Disable internal RAM.
        expectEqual(machine.memoryBus:read(0xC000), 0xFF,
            "memory control disables internal RAM")
        expectEqual(machine.memoryBus:write(0xC000, 0xA5), false,
            "memory control blocks writes to disabled RAM")

        machine:setControllerButton(1, "Up", true)
        machine.ioBus:write(0x003E, 0xAF) -- Disable controller I/O only.
        expectEqual(machine.ioBus:read(0x00DC), 0xFF,
            "memory control disables joypad input")
        machine.ioBus:write(0x003E, 0xAB)
        expectEqual(machine.memoryBus:read(0x0000), 0,
            "machine re-enables cartridge")
        expectEqual(machine.memoryBus:read(0xC000), 0x5A,
            "machine restores original RAM contents")
        expectEqual(machine.ioBus:read(0x00DC), 0xFE,
            "machine re-enables controller input")

        machine.ioBus:write(0x003E, 0xFF)
        machine:reset()
        expectEqual(machine.memoryControl:getValue(), 0xAB,
            "machine reset restores configured memory control")
        expectEqual(machine.memoryBus:read(0x0000), 0,
            "machine reset restores cartridge access")
        expectEqual(machine.memoryBus:read(0xC000), 0,
            "machine reset restores system RAM access and contents")
    end

    -- Optional cartridge SRAM is connected by the mapper and persists
    -- across a machine reset. The onboard RAM is disabled while the $C000
    -- cartridge SRAM window is selected, avoiding bus contention.
    do
        local machine = Machine.new(makeROM(), {
            cartridgeRAMSize = 0x8000,
            cartridgeRAMFillValue = 0xA5,
            memoryControlValue = 0xBB,
        })
        expectEqual(machine.mapper:getCartridgeRAMSize(), 0x8000,
            "machine configures 32 KiB cartridge SRAM")
        expectEqual(machine:getSnapshot().mapper.cartridgeRAMSize, 0x8000,
            "machine snapshot exposes cartridge SRAM capacity")

        machine.memoryBus:write(0xFFFC, 0x10)
        expectEqual(machine:getSnapshot().mapper.systemRAMOverlayEnabled, true,
            "machine snapshot reports C000 SRAM overlay")
        expectEqual(machine.memoryBus:read(0xC000), 0xA5,
            "machine exposes cartridge SRAM in work RAM window")
        machine.memoryBus:write(0xC000, 0x5A)
        expectEqual(machine.memoryBus:read(0xC000), 0x5A,
            "machine reads back cartridge SRAM data")
        expectEqual(machine.memory:read(0xC000), 0,
            "cartridge SRAM write does not alter internal system RAM")

        machine:reset()
        expectEqual(machine.memoryControl:getValue(), 0xBB,
            "machine reset restores RAM-disabled cartridge SRAM profile")
        machine.memoryBus:write(0xFFFC, 0x10)
        expectEqual(machine.memoryBus:read(0xC000), 0x5A,
            "machine reset preserves cartridge SRAM contents")
    end

    return true
end

return { run = run }
