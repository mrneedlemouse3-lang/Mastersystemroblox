-- Run all deterministic Gearsystem Core and World tests from Roblox Studio.
local testRoot = game:GetService("ServerStorage"):WaitForChild("GearsystemTests")

local testModules = {
    "CartridgeHeaderTests",
    "MemoryTests",
    "SegaMapperTests",
    "BusTests",
    "IOPortBusTests",
    "MemoryControlTests",
    "ControllerPortsTests",
    "PSGTests",
    "VDPTests",
    "MachineTests",
    "Z80ALUTests",
    "Z80RegistersTests",
    "WorldSessionTests",
    "HouseRegistryTests",
    "HouseDiscoveryTests",
    "WorldSessionServiceTests",
    "WorldRuntimeTests",
    "FrameSurfaceTests",
    "EmulationRunnerTests",
    "SessionInputRouterTests",
    "SessionInputSenderTests",
    "SessionInputBindingsTests",
    "SessionInputClientBridgeTests",
    "SessionInputTimelineReplayerTests",
    "HouseSessionRuntimeTests",
    "StudioAudioStreamWriterAdapterTests",
    "Z80CPUTests",
}

local function run()
    for _, moduleName in ipairs(testModules) do
        local suite = require(testRoot:WaitForChild(moduleName))
        assert(type(suite.run) == "function", moduleName .. " must expose run()")
        assert(suite.run() == true, moduleName .. " did not complete successfully")
    end

    return true
end

return { run = run }
