-- Tests ordered startup, rollback, idempotence and best-effort shutdown.
local WorldRuntime = require(game:GetService("ServerScriptService")
    :WaitForChild("Gearsystem")
    :WaitForChild("World")
    :WaitForChild("WorldRuntime"))

local function expectEqual(actual, expected, label)
    assert(actual == expected, string.format(
        "%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)
    ))
end

local function newComponent(name, events, behavior)
    behavior = behavior or {}
    local component = {}
    function component:start()
        table.insert(events, name .. ":start")
        if behavior.startError then
            error(behavior.startError)
        end
        if behavior.startResult == false then
            return false, behavior.startReason
        end
        return true
    end
    function component:stop()
        table.insert(events, name .. ":stop")
        if behavior.stopError then
            error(behavior.stopError)
        end
        if behavior.stopResult == false then
            return false, behavior.stopReason
        end
        return true
    end
    return component
end

local function run()
    local events = {}
    local discovery = newComponent("discovery", events)
    local service = newComponent("service", events)
    local runtime = WorldRuntime.new({
        discovery = discovery,
        sessionService = service,
    })

    expectEqual(runtime:isStarted(), false, "runtime begins stopped")
    expectEqual(runtime:start(), true, "runtime starts")
    expectEqual(runtime:isStarted(), true, "runtime reports started")
    expectEqual(table.concat(events, ","), "discovery:start,service:start",
        "discovery starts before session service")

    expectEqual(runtime:start(), true, "start is idempotent")
    expectEqual(#events, 2, "idempotent start invokes no components")

    expectEqual(runtime:stop(), true, "runtime stops")
    expectEqual(runtime:isStarted(), false, "runtime reports stopped")
    expectEqual(table.concat(events, ","),
        "discovery:start,service:start,service:stop,discovery:stop",
        "service stops before discovery")
    expectEqual(runtime:stop(), true, "stop is idempotent")
    expectEqual(#events, 4, "idempotent stop invokes no components")

    local failedDiscoveryEvents = {}
    local failedDiscovery = newComponent("discovery", failedDiscoveryEvents, {
        startResult = false,
        startReason = "house_container_enumeration_failed",
    })
    local unusedService = newComponent("service", failedDiscoveryEvents)
    local discoveryFailureRuntime = WorldRuntime.new({
        discovery = failedDiscovery,
        sessionService = unusedService,
    })
    local started, reason = discoveryFailureRuntime:start()
    expectEqual(started, false, "discovery failure aborts startup")
    expectEqual(reason, "house_container_enumeration_failed",
        "discovery failure reason is preserved")
    expectEqual(table.concat(failedDiscoveryEvents, ","),
        "discovery:start", "service is not started after discovery failure")

    local rollbackEvents = {}
    local rollbackDiscovery = newComponent("discovery", rollbackEvents)
    local failedService = newComponent("service", rollbackEvents, {
        startResult = false,
        startReason = "remote_connection_failed",
    })
    local rollbackRuntime = WorldRuntime.new({
        discovery = rollbackDiscovery,
        sessionService = failedService,
    })
    started, reason = rollbackRuntime:start()
    expectEqual(started, false, "service failure aborts startup")
    expectEqual(reason, "remote_connection_failed",
        "service failure reason is preserved")
    expectEqual(table.concat(rollbackEvents, ","),
        "discovery:start,service:start,discovery:stop",
        "service failure rolls discovery back")
    expectEqual(rollbackRuntime:isStarted(), false,
        "failed startup leaves runtime stopped")

    local cleanupEvents = {}
    local cleanupService = newComponent("service", cleanupEvents, {
        stopError = "injected stop failure",
    })
    local cleanupDiscovery = newComponent("discovery", cleanupEvents)
    local cleanupRuntime = WorldRuntime.new({
        discovery = cleanupDiscovery,
        sessionService = cleanupService,
    })
    expectEqual(cleanupRuntime:start(), true, "cleanup scenario starts")
    local stopped, stopReason = cleanupRuntime:stop()
    expectEqual(stopped, false, "service cleanup failure is reported")
    expectEqual(stopReason, "world_stop_failed",
        "service cleanup exception has a stable reason")
    expectEqual(table.concat(cleanupEvents, ","),
        "discovery:start,service:start,service:stop,discovery:stop",
        "discovery cleanup runs even after service stop throws")
    expectEqual(cleanupRuntime:isStarted(), false,
        "runtime leaves started state after cleanup attempt")

    local rollbackCleanupEvents = {}
    local badDiscovery = newComponent("discovery", rollbackCleanupEvents, {
        stopResult = false,
        stopReason = "house_discovery_disconnect_failed",
    })
    local badService = newComponent("service", rollbackCleanupEvents, {
        startResult = false,
        startReason = "remote_connection_failed",
    })
    local rollbackCleanupRuntime = WorldRuntime.new({
        discovery = badDiscovery,
        sessionService = badService,
    })
    started, reason = rollbackCleanupRuntime:start()
    expectEqual(started, false, "startup remains failed when rollback fails")
    expectEqual(reason,
        "remote_connection_failed; discovery rollback: house_discovery_disconnect_failed",
        "rollback failure is included without hiding startup failure")

    return true
end

return { run = run }
