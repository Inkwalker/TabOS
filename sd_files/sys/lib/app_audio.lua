local AppAudio = {}
AppAudio.__index = AppAudio

function AppAudio.new(native, system_volume)
    if type(system_volume) ~= "number" or not (system_volume >= 0 and system_volume <= 1) then
        system_volume = 1
    end
    return setmetatable({native = native, system_volume = system_volume, app_gain = 1}, AppAudio)
end

function AppAudio:set_system_volume(volume)
    if self.native.set_master_volume(volume * self.app_gain) then
        self.system_volume = volume
    end
end

function AppAudio:create_proxy()
    local proxy = {}
    for key, value in pairs(self.native) do proxy[key] = value end
    function proxy.set_master_volume(volume)
        if self.active_proxy ~= proxy then return false end
        local gain = tonumber(volume)
        if not gain or not (gain >= 0 and gain <= 1) then
            error("bad argument #1 to 'set_master_volume' (expected volume from 0 to 1)", 2)
        end
        local queued = self.native.set_master_volume(self.system_volume * gain)
        if queued then self.app_gain = gain end
        return queued
    end
    self.active_proxy = proxy
    return proxy
end

function AppAudio:reset()
    self.active_proxy = nil
    self.app_gain = 1
    self.native.set_master_volume(self.system_volume)
end

return AppAudio
