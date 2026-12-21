-- Server-side adapter that discovers explicitly marked house Models.
-- The bootstrap owns the registry; clients never provide discovery records.
local HouseDiscovery = {}
HouseDiscovery.__index = HouseDiscovery

local HOUSE_ID_ATTRIBUTE = "GearsystemHouseId"
local OWNER_USER_ID_ATTRIBUTE = "OwnerUserId"
local MAX_SAFE_INTEGER = 9007199254740991

local function validHouseId(value)
    return type(value) == "string" and string.match(value, "%S") ~= nil
end

local function validUserId(value)
    return type(value) == "number" and value % 1 == 0
        and value >= 1 and value <= MAX_SAFE_INTEGER
end

local function disconnect(connection)
    if connection == nil then
        return true
    end
    if type(connection) ~= "table" and type(connection) ~= "userdata" then
        return false
    end
    local disconnectMethod = connection.Disconnect
    if type(disconnectMethod) ~= "function" then
        return false
    end
    disconnectMethod(connection)
    return true
end

function HouseDiscovery.new(registry, container, onError)
    assert(type(registry) == "table", "registry is required")
    assert(type(container) == "table" or type(container) == "userdata",
        "container must be an Instance-like reference")
    assert(onError == nil or type(onError) == "function", "onError must be a function")
    return setmetatable({
        registry = registry,
        container = container,
        onError = onError,
        tracked = {},
        connections = {},
        started = false,
        lastError = nil,
    }, HouseDiscovery)
end

function HouseDiscovery:_report(reason, model)
    self.lastError = reason
    if self.onError ~= nil then
        pcall(self.onError, reason, model)
    end
end

function HouseDiscovery:_describe(model)
    if type(model) ~= "table" and type(model) ~= "userdata" then
        return nil, nil, false
    end
    if type(model.IsA) ~= "function" or type(model.GetAttribute) ~= "function" then
        return nil, nil, false
    end
    local ok, isModel = pcall(model.IsA, model, "Model")
    if not ok or isModel ~= true then
        return nil, nil, false
    end
    local idOk, houseId = pcall(model.GetAttribute, model, HOUSE_ID_ATTRIBUTE)
    if not idOk then
        return nil, nil, true, "house_attribute_read_failed"
    end
    if houseId == nil then
        return nil, nil, false
    end
    local ownerOk, ownerUserId = pcall(model.GetAttribute, model, OWNER_USER_ID_ATTRIBUTE)
    if not ownerOk then
        return nil, nil, true, "house_attribute_read_failed"
    end
    return houseId, ownerUserId, true
end

function HouseDiscovery:_registerModel(model)
    if self.tracked[model] ~= nil then
        return true
    end
    local houseId, ownerUserId, isCandidate, describeReason = self:_describe(model)
    if not isCandidate then
        return true
    end
    if describeReason ~= nil then
        return false, describeReason
    end
    if not validHouseId(houseId) then
        return false, "invalid_house_id"
    end
    if ownerUserId == nil then
        return false, "missing_house_owner"
    end
    if not validUserId(ownerUserId) then
        return false, "invalid_house_owner"
    end
    local record = { id = houseId, ownerUserId = ownerUserId, model = model }
    local registered, reason = self.registry:register(record)
    if not registered then
        return false, reason
    end
    self.tracked[model] = record
    return true
end

function HouseDiscovery:_unregisterModel(model)
    local record = self.tracked[model]
    if record == nil then
        return true
    end
    local removed, reason = self.registry:unregister(record.id, record)
    if not removed then
        return false, reason
    end
    self.tracked[model] = nil
    return true
end

function HouseDiscovery:_connect(signal, callback)
    if signal == nil or type(signal.Connect) ~= "function" then
        return false, "invalid_house_container_signal"
    end
    local ok, connection = pcall(signal.Connect, signal, callback)
    if not ok or connection == nil or type(connection.Disconnect) ~= "function" then
        return false, "house_discovery_connection_failed"
    end
    table.insert(self.connections, connection)
    return true
end

function HouseDiscovery:_cleanup()
    local firstError = nil
    for index = #self.connections, 1, -1 do
        local ok, disconnected = pcall(disconnect, self.connections[index])
        if (not ok or disconnected ~= true) and firstError == nil then
            firstError = "house_discovery_disconnect_failed"
        end
        self.connections[index] = nil
    end
    local models = {}
    for model in pairs(self.tracked) do
        table.insert(models, model)
    end
    for _, model in ipairs(models) do
        local ok, removed, reason = pcall(self._unregisterModel, self, model)
        if (not ok or removed ~= true) and firstError == nil then
            firstError = ok and reason or "house_discovery_cleanup_failed"
        end
    end
    self.started = false
    return firstError == nil, firstError
end

function HouseDiscovery:start()
    if self.started then
        return true
    end
    self.lastError = nil
    local addedOk, addedReason = self:_connect(self.container.ChildAdded, function(model)
        if not self.started then
            return
        end
        local ok, reason = self:_registerModel(model)
        if not ok then
            self:_report(reason, model)
        end
    end)
    if not addedOk then
        self:_cleanup()
        self.lastError = addedReason
        return false, addedReason
    end
    local removedOk, removedReason = self:_connect(self.container.ChildRemoved, function(model)
        local ok, reason = self:_unregisterModel(model)
        if not ok then
            self:_report(reason, model)
        end
    end)
    if not removedOk then
        self:_cleanup()
        self.lastError = removedReason
        return false, removedReason
    end
    self.started = true
    local ok, children = pcall(self.container.GetChildren, self.container)
    if not ok or type(children) ~= "table" then
        self:_cleanup()
        self.lastError = "house_container_enumeration_failed"
        return false, self.lastError
    end
    for _, model in ipairs(children) do
        local registered, reason = self:_registerModel(model)
        if not registered then
            self:_cleanup()
            self.lastError = reason
            return false, reason
        end
    end
    return true
end

function HouseDiscovery:stop()
    return self:_cleanup()
end

function HouseDiscovery:getLastError()
    return self.lastError
end

function HouseDiscovery:getTrackedCount()
    local count = 0
    for _ in pairs(self.tracked) do
        count = count + 1
    end
    return count
end

return HouseDiscovery
