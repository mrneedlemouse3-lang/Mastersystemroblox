--[[
    Gearsystem Core - SMS machine integration and clock coordinator

    Owns one deterministic console instance. CPU instructions execute against
    the memory and I/O buses; the VDP and PSG advance by the aggregate T-state
    count returned by each completed CPU instruction. Port $3E controls the
    cartridge/RAM/joypad gates, and the CPU samples the VDP INT line between
    complete instructions.

    This is instruction-boundary scheduling. It does not yet interleave
    VDP access, wait states or interrupt acknowledge at individual M-cycles.
]]
local Machine = {}
Machine.__index = Machine

local Core = script.Parent
local Memory = require(Core:WaitForChild("Memory"))
local SegaMapper = require(Core:WaitForChild("SegaMapper"))
local Bus = require(Core:WaitForChild("Bus"))
local MemoryControl = require(Core:WaitForChild("MemoryControl"))
local IOPortBus = require(Core:WaitForChild("IOPortBus"))
local VDP = require(Core:WaitForChild("VDP"))
local PSG = require(Core:WaitForChild("PSG"))
local ControllerPorts = require(Core:WaitForChild("ControllerPorts"))
local Z80CPU = require(Core:WaitForChild("Z80CPU"))
local CartridgeHeader = require(Core:WaitForChild("CartridgeHeader"))

local function copyState(state)
    if state == nil then
        return nil
    end
    assert(type(state) == "table", "CPU state must be a table")
    local result = {}
    for key, value in pairs(state) do
        result[key] = value
    end
    return result
end

local function copySnapshotValue(value)
    if type(value) ~= "table" then
        return value
    end

    local result = {}
    for key, nestedValue in pairs(value) do
        result[key] = copySnapshotValue(nestedValue)
    end
    return result
end

local function validateTStateBudget(budget)
    assert(type(budget) == "number" and budget % 1 == 0 and budget >= 0,
        "T-state budget must be a non-negative integer")
end

function Machine.new(romBytes, options)
    options = options or {}
    assert(type(options) == "table", "Machine options must be a table")

    local self = setmetatable({}, Machine)
    self.cartridge = CartridgeHeader.inspect(romBytes)
    self.cartridgeChecksum = CartridgeHeader.verifyChecksum(
        romBytes,
        self.cartridge,
        "sega"
    )
    self.ramFillValue = options.ramFillValue or 0
    self.memory = Memory.new(self.ramFillValue)
    self.mapper = SegaMapper.new(romBytes, {
        cartridgeRAMSize = options.cartridgeRAMSize or 0,
        cartridgeRAMFillValue = options.cartridgeRAMFillValue or 0,
    })
    self.memoryControl = MemoryControl.new(options.memoryControlValue)
    self.memoryBus = Bus.new(self.memory, self.mapper, self.memoryControl)
    self.ioBus = IOPortBus.new(options.unmappedIOValue)
    self.memoryControl:mapToIOBus(self.ioBus)
    self.vdp = VDP.new({
        hardwareProfile = options.hardwareProfile or "sms2",
        region = options.region or "ntsc",
    })
    self.vdp:mapToIOBus(self.ioBus)
    self.psg = PSG.new({
        region = options.region or "ntsc",
        sampleRate = options.sampleRate or 0,
        sampleBufferCapacity = options.sampleBufferCapacity,
    })
    self.psg:mapToIOBus(self.ioBus)
    self.controllers = ControllerPorts.new(self.memoryControl)
    self.controllers:setTHTransitionCallback(function()
        self.vdp:latchHCounter()
    end)
    self.controllers:mapToIOBus(self.ioBus)

    self.initialCPUState = copyState(options.cpuState)
    self.cpu = Z80CPU.new(self.memoryBus, self.initialCPUState, self.ioBus)
    self.totalTStates = 0
    return self
end

-- Execute one whole Z80 instruction/interrupt acknowledge, then advance the
-- VDP by the same number of T-states and synchronize its interrupt output.
function Machine:step()
    local consumed = self.cpu:step()
    self.vdp:advanceTStates(consumed, self.cpu)
    self.psg:advanceTStates(consumed)
    self.totalTStates = self.totalTStates + consumed
    return consumed
end

-- Execute complete instructions until the requested clock budget is reached
-- or exceeded. This mirrors Z80CPU:runFor but also advances the VDP each step.
function Machine:runFor(tStateBudget)
    validateTStateBudget(tStateBudget)
    local consumed = 0
    while consumed < tStateBudget do
        consumed = consumed + self:step()
    end
    return consumed
end

function Machine:reset(cpuState)
    if cpuState ~= nil then
        self.initialCPUState = copyState(cpuState)
    end

    self.memory:reset(self.ramFillValue)
    self.memoryControl:reset()
    self.mapper:reset()
    self.vdp:reset()
    self.psg:reset()
    self.controllers:reset()
    self.cpu:reset(self.initialCPUState)
    self.totalTStates = 0
end

function Machine:getTotalTStates()
    return self.totalTStates
end

function Machine:getFrameCount()
    return self.vdp.frameCount
end

function Machine:getVideoFrame()
    return self.vdp:renderFrame()
end

-- Return captured mono PCM samples when Machine.new was given sampleRate.
function Machine:drainAudioSamples(maxSamples)
    return self.psg:drainSamples(maxSamples)
end

function Machine:setControllerButton(player, button, pressed)
    self.controllers:setButton(player, button, pressed)
end

function Machine:getSnapshot()
    return {
        totalTStates = self.totalTStates,
        cpuTotalTStates = self.cpu:getTotalTStates(),
        halted = self.cpu:isHalted(),
        q = self.cpu:getQ(),
        cartridge = copySnapshotValue(self.cartridge),
        cartridgeChecksum = copySnapshotValue(self.cartridgeChecksum),
        registers = self.cpu:getRegisters():snapshot(),
        mapper = self.mapper:getSnapshot(),
        frameCount = self.vdp.frameCount,
        scanline = self.vdp.scanline,
        tStatesIntoScanline = self.vdp.tStatesIntoScanline,
        interruptLineAsserted = self.cpu:isINTLineAsserted(),
        vdp = self.vdp:getSnapshot(),
        psg = self.psg:getSnapshot(),
        memoryControl = self.memoryControl:getSnapshot(),
        controllers = self.controllers:getSnapshot(),
    }
end

return Machine
