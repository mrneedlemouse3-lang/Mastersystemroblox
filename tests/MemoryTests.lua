-- Deterministic unit tests for Gearsystem Core system RAM.
-- Run from a Roblox test harness with this ModuleScript required.
local Memory = require(game:GetService("ReplicatedStorage")
    :WaitForChild("Gearsystem")
    :WaitForChild("Core")
    :WaitForChild("Memory"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function run()
    local memory = Memory.new()
    expectEqual(memory:read(0x0000), 0xFF, "unmapped lower memory")
    expectEqual(memory:write(0x0000, 0x12), false, "ignore ROM write")
    expectEqual(memory:read(0x0000), 0xFF, "ROM area remains unmapped")

    expectEqual(memory:write(0xC000, 0x12), true, "write RAM start")
    expectEqual(memory:read(0xC000), 0x12, "read RAM start")
    expectEqual(memory:read(0xE000), 0x12, "first RAM mirror")

    memory:write(0xDFFF, 0xAB)
    expectEqual(memory:read(0xFFFF), 0xAB, "last RAM byte mirror")
    memory:write(0xFFFF, 0x1FF)
    expectEqual(memory:read(0xDFFF), 0xFF, "byte values wrap to 8 bits")

    memory:write(0xC123, 0x45)
    expectEqual(memory:read(0xE123), 0x45, "offset mirror")

    memory:reset(0xA5)
    expectEqual(memory:read(0xC000), 0xA5, "reset fills RAM")
    expectEqual(memory:read(0xFFFF), 0xA5, "reset fills mirrored RAM")

    memory:write(0x1C000, 0x67)
    expectEqual(memory:read(0xC000), 0x67, "address wraps to 16 bits")
    return true
end

return { run = run }
