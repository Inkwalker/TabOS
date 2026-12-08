local paths = require("paths")
local Gate = require("input_gate")
local make_bundle_require = require("bundle_require")
local Runner = {}
Runner.__index = Runner

function Runner.new(raw_input, report, services)
    return setmetatable({input = raw_input, report = report, services = services,
        launches = 0, sessions = {}}, Runner)
end

local function session_key(path)
    return fs.fat_name_key(paths.resolve_path(path, "/"))
end

function Runner:session(path)
    return self.sessions[session_key(path)]
end

function Runner:has_session(path)
    return self:session(path) ~= nil
end

function Runner:forget(path)
    local key = session_key(path)
    local existed = self.sessions[key] ~= nil
    self.sessions[key] = nil
    collectgarbage("collect")
    return existed
end

-- Shells can request the same deferred transition as the app's os.suspend().
function Runner:suspend()
    if self.app then self.app.suspend_requested = true end
end

function Runner:active()
    return self.app ~= nil
end

function Runner:finish(reason)
    local app = self.app
    if not app then return end
    self.app = nil -- Cleanup and stale app requests cannot affect another app.
    local cleanup = app.env and rawget(app.env, "deinit")
    if type(cleanup) == "function" then
        local ok, err = pcall(cleanup, reason)
        if not ok then self.report(err) end
    end
    audio.stop() -- Includes queued playback; the native stop-all cannot lose to a full queue.
    local input = app.input or self.input
    input.txt()
    cleanup = nil
    app.env, app.input, app.args, app.file_dialog = nil, nil, nil, nil
    if self.services and self.services.on_finish then self.services.on_finish(reason) end
    collectgarbage("collect")
end

function Runner:transition()
    local app = self.app
    if app.exit_requested then
        self:finish("exit")
    elseif app.suspend_requested then
        app.suspend_requested = nil
        local opening = app.open_requested
        app.open_requested = nil
        local ok, err = pcall(function()
            local save = rawget(app.env, "save_state")
            local state, message
            if save then state, message = save() end
            if app.exit_requested then return end
            if state == nil and message ~= nil then error(message, 0) end
            assert(state == nil or (type(state) == "table" and getmetatable(state) == nil),
                "save_state must return a plain table or nil")
            self.sessions[session_key(app.path)] = {state = state, args = app.args}
        end)
        -- Requests made from save_state belong to this attempt, not the next frame.
        app.suspend_requested = nil
        app.open_requested = nil
        app.file_dialog = nil
        if app.exit_requested then
            if not ok then self.report(err) end
            self:finish("exit")
        elseif ok then
            self:finish("suspend")
            if opening then self.services.open(opening) end
        else
            self.report(err)
        end
    elseif not rawget(app.env, "update") then
        self:finish("exit")
    elseif app.file_dialog then
        local request = app.file_dialog
        app.file_dialog = nil
        self.services.file_dialog(request)
    end
end

local function request_file_dialog(app, options, callback)
    if type(options) ~= "table" or (options.mode ~= "open" and options.mode ~= "save") then
        return nil, "Expected file dialog mode open or save"
    end
    if type(callback) ~= "function" then return nil, "Expected a file dialog callback" end
    if app.file_dialog then return nil, "A file dialog is already queued" end
    local directory, name, root = options.directory, options.name, options.root
    for _, path in pairs({directory = directory, root = root}) do
        if type(path) ~= "string" or path:sub(1, 1) ~= "/" or path:find("[%c\\]") then
            return nil, "Expected an absolute dialog directory or root"
        end
    end
    if name ~= nil and (type(name) ~= "string" or name == "" or name == "." or name == ".."
        or name:find("[/%c\\]")) then
        return nil, "Expected a filename"
    end
    app.file_dialog = {
        options = {mode = options.mode, directory = directory, name = name, root = root},
        callback = callback,
    }
    return true
end

function Runner:complete_file_dialog(callback, path, err)
    local app = self.app
    if not app then return end
    app.input.reset()
    local ok, detail = pcall(callback, path, err)
    if ok then
        self:transition()
    else
        self.report(detail)
        self:finish("error")
    end
end

function Runner:launch(path, args, env)
    assert(not self.app, "an app is already running")
    assert(env == nil or type(env) == "table", "expected an app environment table")
    path = paths.resolve_path(path, "/")
    local key = session_key(path)
    local saved = self.sessions[key]
    local explicit_args = args ~= nil and #args > 0
    if not explicit_args then args = saved and saved.args or {} end
    args = {table.unpack(args)}
    self.launches = self.launches + 1
    local app = {path = path, args = args}
    self.app = app
    local ok, err = pcall(function()
        env = env or {}
        if getmetatable(env) == nil then setmetatable(env, {__index = _ENV}) end
        app.input = Gate.new(rawget(env, "input") or self.input)
        ---@diagnostic disable-next-line: duplicate-set-field
        app.input.update = function() end -- Hardware is polled once by the shell.
        env.input = app.input
        local app_os = {}
        for key, value in pairs(rawget(env, "os") or {}) do app_os[key] = value end
        env.os = app_os
        app_os.exit = function() app.exit_requested = true end
        app_os.suspend = function() app.suspend_requested = true end
        app_os.path = function(relative_path)
            assert(type(relative_path) == "string", "expected a path string")
            return paths.resolve_path(relative_path, path)
        end
        if self.services then
            app_os.open = function(path, mode)
                if not app.open_requested then
                    app.open_requested = {path = path, mode = mode}
                    app.suspend_requested = true
                end
            end
            app_os.refresh_app_registry = self.services.refresh
            if self.services.file_dialog then
                app_os.file_dialog = function(options, callback)
                    if self.app ~= app then return nil, "App is no longer active" end
                    return request_file_dialog(app, options, callback)
                end
            end
        end
        app.env, env._G = env, env
        local app_require, app_loaded = make_bundle_require(path, env)
        env.require = app_require
        env.package = {loaded = app_loaded}
        local chunk = paths.check(loadfile(path .. "/app.lua", "t", env))
        chunk(table.unpack(args))
        for _, name in ipairs({"init", "update", "deinit", "save_state"}) do
            local hook = rawget(env, name)
            assert(hook == nil or type(hook) == "function", name .. " must be a function")
        end
        if app.exit_requested or app.suspend_requested then return end
        local start = rawget(env, "init")
        if start then start(saved and saved.state, explicit_args) end
        app.initialized = true
    end)
    if not ok then
        self.report(err)
        self:finish("error")
        return nil, err
    end
    -- A top-level exit/suspend skips init and has not consumed the incoming state.
    if app.initialized then self.sessions[key] = nil end
    saved, args = nil, nil
    self:transition()
    return true
end

function Runner:update(dt)
    local app = self.app
    if not app then return end
    app.input.refresh()
    local callback = rawget(app.env, "update")
    -- A rejected suspension can leave even an app without update active for retry.
    if not callback then
        if app.exit_requested or app.suspend_requested then self:transition() end
        return
    end
    local ok, err = pcall(callback, dt)
    callback = nil -- Do not retain an environment through its hook during cleanup/GC.
    if not ok then
        self.report(err)
        self:finish("error")
    else
        self:transition()
    end
end

return Runner
