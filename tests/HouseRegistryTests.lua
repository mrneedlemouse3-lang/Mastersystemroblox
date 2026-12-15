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
    expectEqual(registry:resolveByModel(model), record,
        "model lookup returns the exact registered record")
    expectEqual(registry:isOwner("house-alpha", 101), true,
        "registered owner is recognized")
    expectEqual(registry:isOwner("house-alpha", 202), false,
        "other users are not owners")

    registered, reason = registry:register(record)
    expectEqual(registered, false, "duplicate house ids are rejected")
    expectEqual(reason, "house_already_registered", "duplicate rejection reason")
    expectEqual(registry:getCount(), 1, "duplicate does not change count")

    registered, reason = registry:register({
        id = "house-alpha-alias", ownerUserId = 303, model = model,
    })
    expectEqual(registered, false,
        "one physical model cannot be registered under two house ids")
    expectEqual(reason, "house_model_already_registered",
        "duplicate model rejection reason")
    expectEqual(registry:getCount(), 1,
        "duplicate model does not change registry count")

    registered, reason = registry:register({
        id = "house-missing-model", ownerUserId = 202,
    })
    expectEqual(registered, false, "record without a model is rejected")
    expectEqual(reason, "missing_house_model", "missing model reason")

    for index, invalidModel in ipairs({ false, "Workspace.House", 42 }) do
        registered, reason = registry:register({
            id = "house-invalid-model-" .. tostring(index),
            ownerUserId = 202,
            model = invalidModel,
        })
        expectEqual(registered, false, "primitive model reference is rejected")
        expectEqual(reason, "invalid_house_model", "invalid model reason")
        expectEqual(registry:getCount(), 1,
            "invalid model does not change registry count")
    end
    local invalidLookup, invalidLookupReason = registry:resolveByModel("Workspace.House")
    expectEqual(invalidLookup, nil, "primitive model lookup is rejected")
    expectEqual(invalidLookupReason, "invalid_house_model",
        "invalid model lookup reason")
    local missingLookup, missingLookupReason = registry:resolveByModel({})
    expectEqual(missingLookup, nil, "unknown model is not resolved")
    expectEqual(missingLookupReason, "house_not_registered",
        "unknown model lookup reason")

    local invalidUserIds = {
        0,
        -1,
        1.5,
        math.huge,
        0 / 0,
        10000000000000000,
    }
    for index, invalidUserId in ipairs(invalidUserIds) do
        registered, reason = registry:register({
            id = "house-invalid-owner-" .. tostring(index),
            ownerUserId = invalidUserId,
            model = {},
        })
        expectEqual(registered, false, "invalid owner user id is rejected")
        expectEqual(reason, "invalid_house_identity",
            "invalid owner identity rejection reason")
        expectEqual(registry:getCount(), 1,
            "invalid owner does not change registry count")
    end

    registered, reason = registry:register({
        id = "house-max-safe-owner",
        ownerUserId = 9007199254740991,
        model = {},
    })
    expectEqual(registered, true,
        "maximum exactly representable integer user id is accepted")
    expectEqual(registry:getCount(), 2,
        "valid boundary owner increments registry count")
    registry:unregister("house-max-safe-owner")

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
    local removedModel, removedModelReason = registry:resolveByModel(model)
    expectEqual(removedModel, nil, "unregistered model is no longer resolvable")
    expectEqual(removedModelReason, "house_not_registered",
        "unregistered model lookup reason")

    return true
end

return { run = run }
