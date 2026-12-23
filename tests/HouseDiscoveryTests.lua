-- Deterministic tests for server-side house model discovery.
local HouseRegistry = require(game:GetService("ServerScriptService")
    :WaitForChild("Gearsystem"):WaitForChild("World"):WaitForChild("HouseRegistry"))
local HouseDiscovery = require(game:GetService("ServerScriptService")
    :WaitForChild("Gearsystem"):WaitForChild("World"):WaitForChild("HouseDiscovery"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format("%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)))
end

local function newSignal()
    local signal = { listeners = {} }
    function signal:Connect(callback)
        local connection = { Connected = true }
        function connection:Disconnect()
            self.Connected = false
        end
        table.insert(signal.listeners, { callback = callback, connection = connection })
        return connection
    end
    function signal:Fire(value)
        for _, item in ipairs(signal.listeners) do
            if item.connection.Connected then
                item.callback(value)
            end
        end
    end
    return signal
end

local function newModel(id, ownerUserId)
    local attributes = { GearsystemHouseId = id, OwnerUserId = ownerUserId }
    local model = {}
    function model:IsA(className)
        return className == "Model"
    end
    function model:GetAttribute(name)
        return attributes[name]
    end
    return model
end

local function newContainer(children)
    local container = {
        children = children or {},
        ChildAdded = newSignal(),
        ChildRemoved = newSignal(),
    }
    function container:GetChildren()
        local result = {}
        for index, child in ipairs(self.children) do
            result[index] = child
        end
        return result
    end
    return container
end

local function run()
    local registry = HouseRegistry.new()
    local alpha = newModel("house-alpha", 101)
    local decoration = { IsA = function() return false end }
    local container = newContainer({ alpha, decoration })
    local errors = {}
    local discovery = HouseDiscovery.new(registry, container, function(reason, model)
        table.insert(errors, { reason = reason, model = model })
    end)

    local started, reason = discovery:start()
    expectEqual(started, true, "discovery starts")
    expectEqual(reason, nil, "successful start has no reason")
    expectEqual(registry:getCount(), 1, "initial marked model is registered")
    expectEqual(registry:resolve("house-alpha").model, alpha, "record retains model identity")
    expectEqual(discovery:getTrackedCount(), 1, "only house models are tracked")
    started = discovery:start()
    expectEqual(started, true, "start is idempotent")
    expectEqual(registry:getCount(), 1, "idempotent start does not duplicate records")

    local beta = newModel("house-beta", 202)
    table.insert(container.children, beta)
    container.ChildAdded:Fire(beta)
    expectEqual(registry:getCount(), 2, "added marked model is registered")
    expectEqual(registry:resolveByModel(beta).ownerUserId, 202, "added model resolves to owner")

    table.remove(container.children, 1)
    container.ChildRemoved:Fire(alpha)
    expectEqual(registry:getCount(), 1, "removed model is unregistered")
    expectEqual(registry:resolve("house-alpha"), nil, "removed house is no longer resolvable")

    local malformed = newModel("house-malformed", nil)
    table.insert(container.children, malformed)
    container.ChildAdded:Fire(malformed)
    expectEqual(registry:getCount(), 1, "missing owner is not registered")
    expectEqual(discovery:getLastError(), "missing_house_owner", "missing owner is reported")

    local invalidOwner = newModel("house-invalid-owner", 12.5)
    table.insert(container.children, invalidOwner)
    container.ChildAdded:Fire(invalidOwner)
    expectEqual(registry:getCount(), 1, "fractional owner is not registered")
    expectEqual(discovery:getLastError(), "invalid_house_owner", "invalid owner is reported")

    local invalidId = newModel("   ", 404)
    table.insert(container.children, invalidId)
    container.ChildAdded:Fire(invalidId)
    expectEqual(registry:getCount(), 1, "blank house id is not registered")
    expectEqual(discovery:getLastError(), "invalid_house_id", "invalid id is reported")

    local unreadable = newModel("house-unreadable", 505)
    function unreadable:GetAttribute(name)
        if name == "OwnerUserId" then
            error("simulated attribute access failure")
        end
        return "house-unreadable"
    end
    table.insert(container.children, unreadable)
    container.ChildAdded:Fire(unreadable)
    expectEqual(registry:getCount(), 1, "unreadable metadata is not registered")
    expectEqual(discovery:getLastError(), "house_attribute_read_failed",
        "attribute access failure is reported distinctly")
    expectEqual(#errors, 4, "error callback receives each invalid addition")

    local stopped, stopReason = discovery:stop()
    expectEqual(stopped, true, "stop cleans up successfully")
    expectEqual(stopReason, nil, "successful stop has no reason")
    expectEqual(registry:getCount(), 0, "stop unregisters discovery-owned records")
    expectEqual(discovery:getTrackedCount(), 0, "stop clears tracked models")
    container.ChildAdded:Fire(newModel("house-after-stop", 303))
    expectEqual(registry:getCount(), 0, "stopped discovery ignores later additions")
    -- A failed initial scan must roll back only records created by this instance.
    local isolatedRegistry = HouseRegistry.new()
    local externallyOwned = newModel("house-existing", 606)
    local externalRecord = {
        id = "house-existing",
        ownerUserId = 606,
        model = externallyOwned,
    }
    expectEqual(isolatedRegistry:register(externalRecord), true,
        "pre-existing registry record is installed")

    local firstCandidate = newModel("house-first", 707)
    local duplicateCandidate = newModel("house-existing", 808)
    local retryContainer = newContainer({ firstCandidate, duplicateCandidate })
    local retryDiscovery = HouseDiscovery.new(isolatedRegistry, retryContainer)
    local retryStarted, retryReason = retryDiscovery:start()
    expectEqual(retryStarted, false, "duplicate initial identity aborts discovery")
    expectEqual(retryReason, "house_already_registered",
        "initial registration failure is returned")
    expectEqual(isolatedRegistry:getCount(), 1,
        "failed start rolls back its partial registrations")
    expectEqual(isolatedRegistry:resolve("house-existing"), externalRecord,
        "failed start preserves records owned by another component")
    expectEqual(retryDiscovery:getTrackedCount(), 0,
        "failed start clears its tracked records")
    expectEqual(retryContainer.ChildAdded.listeners[1].connection.Connected, false,
        "failed start disconnects the added listener")
    expectEqual(retryContainer.ChildRemoved.listeners[1].connection.Connected, false,
        "failed start disconnects the removed listener")

    table.remove(retryContainer.children, 2)
    local retried, retryAgainReason = retryDiscovery:start()
    expectEqual(retried, true, "discovery can retry after failed initialization")
    expectEqual(retryAgainReason, nil, "successful retry has no reason")
    expectEqual(isolatedRegistry:getCount(), 2,
        "successful retry registers its own candidate")
    expectEqual(retryDiscovery:stop(), true, "retried discovery stops cleanly")
    expectEqual(isolatedRegistry:getCount(), 1,
        "stop preserves the external record")
    expectEqual(isolatedRegistry:resolve("house-existing"), externalRecord,
        "external record remains resolvable after stop")
    return true
end

return { run = run }
