-- Coordinates the server-side house discovery and session service lifecycles.
-- Construction and Roblox Instance ownership remain the responsibility of the
-- server bootstrap; this module only provides ordered startup and rollback.
local WorldRuntime = {}
WorldRuntime.__index = WorldRuntime

local function invoke(component, methodName)
    local method = component[methodName]
    if type(method) ~= "function" then
        return false, "invalid_" .. methodName .. "_component"
    end
    local ok, succeeded, reason = pcall(method, component)
    if not ok then
        return false, "world_" .. methodName .. "_failed"
    end
    if succeeded ~= true then
        return false, reason or ("world_" .. methodName .. "_failed")
    end
    return true
end

function WorldRuntime.new(options)
    assert(type(options) == "table", "World runtime options are required")
    assert(type(options.discovery) == "table",
        "House discovery component is required")
    assert(type(options.sessionService) == "table",
        "Session service component is required")

    return setmetatable({
        discovery = options.discovery,
        sessionService = options.sessionService,
        state = "stopped",
    }, WorldRuntime)
end

function WorldRuntime:start()
    if self.state == "started" then
        return true
    end
    if self.state ~= "stopped" then
        return false, "world_runtime_busy"
    end

    self.state = "starting"
    local discovered, discoveryReason = invoke(self.discovery, "start")
    if not discovered then
        self.state = "stopped"
        return false, discoveryReason
    end

    local serviceStarted, serviceReason = invoke(self.sessionService, "start")
    if not serviceStarted then
        -- Discovery owns only its own registrations; its stop implementation
        -- uses expected-record identity so unrelated registry entries survive.
        local rolledBack, rollbackReason = invoke(self.discovery, "stop")
        self.state = "stopped"
        if not rolledBack then
            return false, serviceReason .. "; discovery rollback: " .. rollbackReason
        end
        return false, serviceReason
    end

    self.state = "started"
    return true
end

function WorldRuntime:stop()
    if self.state == "stopped" then
        return true
    end
    if self.state ~= "started" then
        return false, "world_runtime_busy"
    end

    self.state = "stopping"
    -- Always attempt both cleanups. A SessionService failure must not leave
    -- house discovery listeners running, or vice versa.
    local serviceStopped, serviceReason = invoke(self.sessionService, "stop")
    local discoveryStopped, discoveryReason = invoke(self.discovery, "stop")
    self.state = "stopped"

    if not serviceStopped then
        return false, serviceReason
    end
    if not discoveryStopped then
        return false, discoveryReason
    end
    return true
end

function WorldRuntime:isStarted()
    return self.state == "started"
end

return WorldRuntime
