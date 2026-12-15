-- Server-owned registry of live house records.
-- This module deliberately does not inspect Workspace or trust client data;
-- the server bootstrap registers records after validating its own house model.
local HouseRegistry = {}
HouseRegistry.__index = HouseRegistry

local MAX_SAFE_INTEGER = 9007199254740991

local function validHouseId(value)
    return type(value) == "string" and string.match(value, "%S") ~= nil
end

local function validUserId(value)
    return type(value) == "number" and value % 1 == 0
        and value >= 1 and value <= MAX_SAFE_INTEGER
end

local function validModelReference(value)
    local valueType = type(value)
    return valueType == "table" or valueType == "userdata"
end

function HouseRegistry.new()
    return setmetatable({ records = {}, count = 0 }, HouseRegistry)
end

function HouseRegistry:register(record)
    if type(record) ~= "table" then
        return false, "invalid_house_record"
    end
    local houseId = record.id
    if not validHouseId(houseId) or not validUserId(record.ownerUserId) then
        return false, "invalid_house_identity"
    end
    if record.model == nil then
        return false, "missing_house_model"
    end
    if not validModelReference(record.model) then
        return false, "invalid_house_model"
    end
    if self.records[houseId] ~= nil then
        return false, "house_already_registered"
    end
    -- A physical model represents exactly one house. Prevent aliases that
    -- could otherwise resolve to different owners/sessions for the same model.
    for _, existingRecord in pairs(self.records) do
        if existingRecord.model == record.model then
            return false, "house_model_already_registered"
        end
    end
    self.records[houseId] = record
    self.count = self.count + 1
    return true
end

function HouseRegistry:unregister(houseId, expectedRecord)
    if not validHouseId(houseId) then
        return false, "invalid_house_id"
    end
    local record = self.records[houseId]
    if record == nil then
        return false, "house_not_registered"
    end
    if expectedRecord ~= nil and record ~= expectedRecord then
        return false, "house_record_mismatch"
    end
    self.records[houseId] = nil
    self.count = self.count - 1
    return true, record
end

function HouseRegistry:resolve(houseId)
    if not validHouseId(houseId) then
        return nil, "invalid_house_id"
    end
    local record = self.records[houseId]
    if record == nil then
        return nil, "house_not_registered"
    end
    return record
end

-- Resolve a live record by its unique physical model reference. This is useful
-- to validate server-side discovery callbacks without trusting client IDs.
function HouseRegistry:resolveByModel(model)
    if not validModelReference(model) then
        return nil, "invalid_house_model"
    end
    for _, record in pairs(self.records) do
        if record.model == model then
            return record
        end
    end
    return nil, "house_not_registered"
end

function HouseRegistry:isOwner(houseId, userId)
    local record = self.records[houseId]
    return record ~= nil and validUserId(userId)
        and record.ownerUserId == userId
end

function HouseRegistry:getCount()
    return self.count
end

return HouseRegistry
