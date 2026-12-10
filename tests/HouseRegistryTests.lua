-- Deterministic tests for the server-owned live house registry.
local HouseRegistry = require(game:GetService("ServerScriptService")
    :WaitForChild("Gearsystem")
    :WaitForChild("World")
    :WaitForChild("HouseRegistry"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s", label, tostring(expected), tostring(actual)
    ))
end

local function run()
    local registry = HouseRegistry.new()
    local model = {}
    local record = { id = "house-alpha", ownerUserId = 101, model = model }

    local registered, reason = registry:register(record)
    expectEqual(registered, true, "valid server house record registers")
    expectEqual(reason, nil, "successful registration has no error")
    expectEqual(registry:getCount(), 1, "registry count increments")
    expectEqual(registry:resolve("house-alpha"), record,
        "resolve returns the exact registered record")
    expectEqual(registry:isOwner("house-alpha", 101), true,
        "registered owner is recognized")
    expectEqual(registry:isOwner("house-alpha", 202), false,
        "other users are not owners")

    registered, reason = registry:register(record)
    expectEqual(registered, false, "duplicate house ids are rejected")
    expectEqual(reason, "house_already_registered", "duplicate rejection reason")
    expectEqual(registry:getCount(), 1, "duplicate does not change count")

    registered, reason = registry:register({
        id = "house-missing-model", ownerUserId = 202,
    })
    expectEqual(registered, false, "record without a model is rejected")
    expectEqual(reason, "missing_house_model", "missing model reason")

    local removed, removeReason = registry:unregister("house-alpha", {})
    expectEqual(removed, false, "stale cleanup cannot remove a replacement record")
    expectEqual(removeReason, "house_record_mismatch", "identity guard reason")
    expectEqual(registry:resolve("house-alpha"), record,
        "mismatched cleanup preserves the live record")

    removed = registry:unregister("house-alpha", record)
    expectEqual(removed, true, "matching record can be unregistered")
    expectEqual(registry:getCount(), 0, "unregister decrements count")
    local resolved, resolveReason = registry:resolve("house-alpha")
    expectEqual(resolved, nil, "unregistered house is no longer resolvable")
    expectEqual(resolveReason, "house_not_registered", "missing record reason")

    return true
end

return { run = run }
