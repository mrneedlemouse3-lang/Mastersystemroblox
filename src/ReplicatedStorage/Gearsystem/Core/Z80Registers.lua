--[[
    Gearsystem Core - Z80 register file

    Stores primary/alternate register pairs, index registers, SP/PC/WZ,
    I/R and interrupt flip-flops. Instruction decoding and cycle timing
    belong to the CPU module, not this register file.
]]
local Z80Registers = {}
Z80Registers.__index = Z80Registers

local RESET_STATE = {
    AF = 0x0040,
    BC = 0x0000,
    DE = 0x0000,
    HL = 0x0000,
    AF2 = 0x0000,
    BC2 = 0x0000,
    DE2 = 0x0000,
    HL2 = 0x0000,
    IX = 0xFFFF,
    IY = 0xFFFF,
    SP = 0xDFF0,
    PC = 0x0000,
    WZ = 0x0000,
    I = 0x00,
    R = 0x00,
    IFF1 = false,
    IFF2 = false,
    interruptMode = 0,
}

local PAIR_NAMES = {
    "AF", "BC", "DE", "HL",
    "AF2", "BC2", "DE2", "HL2",
    "IX", "IY", "SP", "PC", "WZ",
}
local PAIR_LOOKUP = {}
for _, pairName in ipairs(PAIR_NAMES) do
    PAIR_LOOKUP[pairName] = true
end

local BYTE_MAP = {
    A = { pair = "AF", high = true },
    F = { pair = "AF", high = false },
    B = { pair = "BC", high = true },
    C = { pair = "BC", high = false },
    D = { pair = "DE", high = true },
    E = { pair = "DE", high = false },
    H = { pair = "HL", high = true },
    L = { pair = "HL", high = false },

    A2 = { pair = "AF2", high = true },
    F2 = { pair = "AF2", high = false },
    B2 = { pair = "BC2", high = true },
    C2 = { pair = "BC2", high = false },
    D2 = { pair = "DE2", high = true },
    E2 = { pair = "DE2", high = false },
    H2 = { pair = "HL2", high = true },
    L2 = { pair = "HL2", high = false },

    IXH = { pair = "IX", high = true },
    IXL = { pair = "IX", high = false },
    IYH = { pair = "IY", high = true },
    IYL = { pair = "IY", high = false },
    WZH = { pair = "WZ", high = true },
    WZL = { pair = "WZ", high = false },
}

local function assertIntegerInRange(value, minimum, maximum, label)
    assert(
        type(value) == "number"
            and value % 1 == 0
            and value >= minimum
            and value <= maximum,
        string.format("%s must be an integer from %d to %d", label, minimum, maximum)
    )
    return value
end

local function assertBoolean(value, label)
    assert(type(value) == "boolean", label .. " must be a boolean")
    return value
end

function Z80Registers.new(initialState)
    local self = setmetatable({}, Z80Registers)
    self:reset(initialState)
    return self
end

function Z80Registers:reset(initialState)
    assert(initialState == nil or type(initialState) == "table",
        "Initial register state must be a table")

    local state = {}
    for key, defaultValue in pairs(RESET_STATE) do
        local value = defaultValue
        if initialState ~= nil and initialState[key] ~= nil then
            value = initialState[key]
        end

        if key == "IFF1" or key == "IFF2" then
            state[key] = assertBoolean(value, key)
        elseif key == "interruptMode" then
            state[key] = assertIntegerInRange(value, 0, 2, key)
        elseif key == "I" or key == "R" then
            state[key] = assertIntegerInRange(value, 0, 0xFF, key)
        else
            state[key] = assertIntegerInRange(value, 0, 0xFFFF, key)
        end
    end

    if initialState ~= nil then
        for key in pairs(initialState) do
            assert(RESET_STATE[key] ~= nil, "Unknown initial register field: " .. tostring(key))
        end
    end

    for key, value in pairs(state) do
        self[key] = value
    end
    -- Counts explicit writes to F so the CPU can distinguish an instruction
    -- that writes flags from one whose resulting flag byte merely stays equal.
    -- POP AF and EX AF,AF' update the pair without incrementing this counter.
    self.flagWriteCount = 0
end

function Z80Registers:get16(name)
    assert(type(name) == "string", "Register pair name must be a string")
    assert(PAIR_LOOKUP[name] == true, "Unknown 16-bit register pair: " .. name)
    return self[name]
end

function Z80Registers:set16(name, value)
    assert(type(name) == "string", "Register pair name must be a string")
    assert(RESET_STATE[name] ~= nil and name ~= "I" and name ~= "R"
        and name ~= "IFF1" and name ~= "IFF2" and name ~= "interruptMode",
        "Unknown 16-bit register pair: " .. name)
    self[name] = assertIntegerInRange(value, 0, 0xFFFF, name)
end

function Z80Registers:get8(name)
    assert(type(name) == "string", "Register name must be a string")

    if name == "I" or name == "R" then
        return self[name]
    end

    local definition = BYTE_MAP[name]
    assert(definition ~= nil, "Unknown 8-bit register: " .. name)

    if name == "F" then
        self.flagWriteCount = self.flagWriteCount + 1
    end

    local pairValue = self[definition.pair]
    if definition.high then
        return math.floor(pairValue / 0x100)
    end
    return pairValue % 0x100
end

function Z80Registers:set8(name, value)
    assert(type(name) == "string", "Register name must be a string")
    value = assertIntegerInRange(value, 0, 0xFF, name)

    if name == "I" or name == "R" then
        self[name] = value
        return
    end

    local definition = BYTE_MAP[name]
    assert(definition ~= nil, "Unknown 8-bit register: " .. name)

    local pairValue = self[definition.pair]
    if definition.high then
        self[definition.pair] = (value * 0x100) + (pairValue % 0x100)
    else
        self[definition.pair] = (math.floor(pairValue / 0x100) * 0x100) + value
    end
end

function Z80Registers:getFlagWriteCount()
    return self.flagWriteCount
end

function Z80Registers:incrementRefreshRegister()
    local highBit = self.R - (self.R % 0x80)
    local lowSeven = (self.R % 0x80 + 1) % 0x80
    self.R = highBit + lowSeven
    return self.R
end

function Z80Registers:exchangeAF()
    self.AF, self.AF2 = self.AF2, self.AF
end

function Z80Registers:exchangeGeneral()
    self.BC, self.BC2 = self.BC2, self.BC
    self.DE, self.DE2 = self.DE2, self.DE
    self.HL, self.HL2 = self.HL2, self.HL
end

function Z80Registers:setInterruptFlipFlops(iff1, iff2)
    self.IFF1 = assertBoolean(iff1, "IFF1")
    self.IFF2 = assertBoolean(iff2, "IFF2")
end

function Z80Registers:getInterruptFlipFlops()
    return self.IFF1, self.IFF2
end

function Z80Registers:setInterruptMode(mode)
    self.interruptMode = assertIntegerInRange(mode, 0, 2, "Interrupt mode")
end

function Z80Registers:getInterruptMode()
    return self.interruptMode
end

function Z80Registers:snapshot()
    local state = {}
    for key in pairs(RESET_STATE) do
        state[key] = self[key]
    end
    return state
end

return Z80Registers
