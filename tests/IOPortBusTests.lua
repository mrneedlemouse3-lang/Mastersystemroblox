-- Deterministic tests for the independent Z80 I/O port bus.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Core = ReplicatedStorage:WaitForChild("Gearsystem"):WaitForChild("Core")
local IOPortBus = require(Core:WaitForChild("IOPortBus"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function run()
    local bus = IOPortBus.new()
    expectEqual(bus:read(0x0000), 0xFF, "unmapped default read")
    expectEqual(bus:read(0x12FE), 0xFF, "unmapped high-address read")

    local device = { lastAddress = nil, lastWrite = nil }
    function device:read(address, lowPort)
        self.lastAddress = address
        self.lastLowPort = lowPort
        return 0x5A
    end
    function device:write(address, lowPort, value)
        self.lastAddress = address
        self.lastLowPort = lowPort
        self.lastWrite = value
    end

    expectEqual(bus:mapPort(0xBE, device), true, "map VDP-like port")
    expectEqual(bus:read(0x34BE), 0x5A, "read keeps upper I/O address")
    expectEqual(device.lastAddress, 0x34BE, "read handler full address")
    expectEqual(device.lastLowPort, 0xBE, "read handler decoded port")
    expectEqual(bus:write(0x12BE, 0xA6), true, "write mapped port")
    expectEqual(device.lastAddress, 0x12BE, "write handler full address")
    expectEqual(device.lastWrite, 0xA6, "write handler value")

    local ok = pcall(function()
        bus:mapPort(0xBE, device)
    end)
    expectEqual(ok, false, "duplicate port mapping rejected")

    expectEqual(bus:unmapPort(0xBE), true, "unmap port")
    expectEqual(bus:unmapPort(0xBE), false, "unmap missing port")
    expectEqual(bus:read(0x00BE), 0xFF, "unmapped port returns open bus")
    expectEqual(bus:write(0x00BE, 0x11), false, "unmapped write not handled")

    local writeOnly = { writes = 0 }
    function writeOnly:write(_, _, _)
        self.writes = self.writes + 1
    end
    bus:mapPort(0x7F, writeOnly)
    expectEqual(bus:read(0x007F), 0xFF, "write-only port read default")
    expectEqual(bus:write(0x017F, 0x22), true, "write-only port accepts write")
    expectEqual(writeOnly.writes, 1, "write-only handler called")

    -- The SMS maps read and write functions from different devices to the
    -- same low port: VDP counters are read while the PSG receives writes.
    do
        local sharedBus = IOPortBus.new()
        local writes = {}
        sharedBus:mapPort(0x7F, {
            read = function()
                return 0x93
            end,
        })
        sharedBus:mapPort(0x7F, {
            write = function(_, _, _, value)
                table.insert(writes, value)
            end,
        })
        expectEqual(sharedBus:read(0x007F), 0x93,
            "shared port preserves VDP read handler")
        expectEqual(sharedBus:write(0x007F, 0x90), true,
            "shared port routes PSG write handler")
        expectEqual(writes[1], 0x90, "shared port stores PSG write")

        expectEqual(pcall(function()
            sharedBus:mapPort(0x7F, { read = function() return 0 end })
        end), false, "duplicate read handler still rejected")
        expectEqual(pcall(function()
            sharedBus:mapPort(0x7F, { write = function() end })
        end), false, "duplicate write handler still rejected")
        expectEqual(sharedBus:read(0x007F), 0x93,
            "duplicate mapping rejection preserves existing handlers")
    end

    local customOpenBus = IOPortBus.new(0x00)
    expectEqual(customOpenBus:read(0xFFFF), 0x00, "custom open-bus value")
    return true
end

return { run = run }
