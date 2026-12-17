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
    expectEqual(registry:resolve("house-alpha"), record, "resolve returns exact record")
    expectEqual(registry:resolveByModel(model), record, "model index returns exact record")
    expectEqual(registry:isOwner("house-alpha", 101), true, "registered owner recognized")
    expectEqual(registry:isOwner("house-alpha", 202), false, "other users are not owners")

    registered, reason = registry:register(record)
    expectEqual(registered, false, "duplicate house ids rejected")
    expectEqual(reason, "house_already_registered", "duplicate ID reason")
    expectEqual(registry:getCount(), 1, "duplicate ID does not change count")
    registered, reason = registry:register({
        id = "house-alpha-alias", ownerUserId = 303, model = model,
    })
    expectEqual(registered, false, "duplicate physical model rejected")
    expectEqual(reason, "house_model_already_registered", "duplicate model reason")
    expectEqual(registry:getCount(), 1, "duplicate model does not change count")

    registered, reason = registry:register({ id = "house-missing-model", ownerUserId = 202 })
    expectEqual(registered, false, "missing model rejected")
    expectEqual(reason, "missing_house_model", "missing model reason")
    for index, invalidModel in ipairs({ false, "Workspace.House", 42 }) do
        registered, reason = registry:register({
            id = "house-invalid-model-" .. tostring(index),
            ownerUserId = 202, model = invalidModel,
        })
        expectEqual(registered, false, "primitive model rejected")
        expectEqual(reason, "invalid_house_model", "invalid model reason")
        expectEqual(registry:getCount(), 1, "invalid model does not change count")
    end
    local invalidLookup, invalidLookupReason = registry:resolveByModel("Workspace.House")
    expectEqual(invalidLookup, nil, "primitive lookup rejected")
    expectEqual(invalidLookupReason, "invalid_house_model", "invalid lookup reason")
    local missingLookup, missingLookupReason = registry:resolveByModel({})
    expectEqual(missingLookup, nil, "unknown model not resolved")
    expectEqual(missingLookupReason, "house_not_registered", "unknown model reason")

    local invalidUserIds = { 0, -1, 1.5, math.huge, 0 / 0, 10000000000000000 }
    for index, invalidUserId in ipairs(invalidUserIds) do
        registered, reason = registry:register({
            id = "house-invalid-owner-" .. tostring(index),
            ownerUserId = invalidUserId, model = {},
        })
        expectEqual(registered, false, "invalid owner ID rejected")
        expectEqual(reason, "invalid_house_identity", "invalid owner reason")
        expectEqual(registry:getCount(), 1, "invalid owner does not change count")
    end
    registered, reason = registry:register({
        id = "house-max-safe-owner", ownerUserId = 9007199254740991, model = {},
    })
    expectEqual(registered, true, "maximum safe integer accepted")
    expectEqual(registry:getCount(), 2, "boundary owner increments count")
    registry:unregister("house-max-safe-owner")

    local removed, removeReason = registry:unregister("house-alpha", {})
    expectEqual(removed, false, "stale cleanup cannot remove live record")
    expectEqual(removeReason, "house_record_mismatch", "identity guard reason")
    expectEqual(registry:resolveByModel(model), record, "stale cleanup preserves reverse index")

    removed = registry:unregister("house-alpha", record)
    expectEqual(removed, true, "matching record can be unregistered")
    expectEqual(registry:getCount(), 0, "unregister decrements count")
    local resolved, resolveReason = registry:resolve("house-alpha")
    expectEqual(resolved, nil, "unregistered ID no longer resolvable")
    expectEqual(resolveReason, "house_not_registered", "missing record reason")
    local removedModel, removedModelReason = registry:resolveByModel(model)
    expectEqual(removedModel, nil, "unregistered model no longer resolvable")
    expectEqual(removedModelReason, "house_not_registered", "removed model reason")

    local replacement = { id = "house-alpha-replacement", ownerUserId = 101, model = model }
    registered, reason = registry:register(replacement)
    expectEqual(registered, true, "model can be registered after removal")
    expectEqual(registry:resolveByModel(model), replacement, "reverse index points to replacement")
    expectEqual(registry:getCount(), 1, "replacement increments count once")
    return true
end
return { run = run }
