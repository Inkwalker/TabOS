#include "audio.hpp"
#include "sound.hpp"

#include <cstring>

#include "lua/module_definition.hpp"

extern "C" {
#include "lauxlib.h"
}

namespace tabos::audio {
namespace {

constexpr const char* sound_type = "audio.Sound";

std::size_t check_voice(lua_State* state)
{
    const auto index = luaL_checkinteger(state, 1);
    luaL_argcheck(state, index >= 1 && index <= static_cast<lua_Integer>(voice_count), 1,
                  lua_pushfstring(state, "expected voice 1..%d", static_cast<int>(voice_count)));
    return index - 1;
}

int release_sound(lua_State* state)
{
    auto** sound = static_cast<Sound**>(luaL_checkudata(state, 1, sound_type));
    if (*sound) {
        (*sound)->release();
        *sound = nullptr;
    }
    return 0;
}

int load_sound(lua_State* state)
{
    std::size_t length;
    const char* path = luaL_checklstring(state, 1, &length);
    luaL_argcheck(state, std::strlen(path) == length, 1, "invalid WAV path");

    auto** sound = static_cast<Sound**>(lua_newuserdatauv(state, sizeof(Sound*), 0));
    *sound = nullptr;
    luaL_setmetatable(state, sound_type);
    const char* error = nullptr;
    *sound = load_wav(path, error);
    if (!*sound) {
        lua_pushnil(state);
        lua_pushstring(state, error);
        return 2;
    }
    return 1;
}

int play_wav(lua_State* state)
{
    const auto voice = lua_isnil(state, 1) ? all_voices : check_voice(state);
    auto** sound = static_cast<Sound**>(luaL_checkudata(state, 2, sound_type));
    luaL_argcheck(state, *sound != nullptr, 2, "invalid sound");
    lua_pushboolean(state, play_wav(voice, **sound));
    return 1;
}

double check_volume(lua_State* state, int argument)
{
    const auto volume = luaL_checknumber(state, argument);
    luaL_argcheck(state, volume >= 0 && volume <= 1, argument, "expected volume from 0 to 1");
    return volume;
}

double check_frequency(lua_State* state, int argument)
{
    const auto hz = luaL_checknumber(state, argument);
    constexpr int frequency_limit = sample_rate / 2;
    luaL_argcheck(state, hz > 0 && hz < frequency_limit, argument,
                  lua_pushfstring(state, "expected frequency above 0 and below %d Hz", frequency_limit));
    return hz;
}

Waveform check_waveform(lua_State* state, int argument)
{
    const char* const options[] = {"sine", "square", "sawtooth", "triangle", "organ", "noise", nullptr};
    return static_cast<Waveform>(luaL_checkoption(state, argument, nullptr, options));
}

int play_tone(lua_State* state)
{
    const auto voice = check_voice(state);
    const auto hz = check_frequency(state, 2);
    const auto waveform = check_waveform(state, 3);
    const auto volume = check_volume(state, 4);
    const auto duration = luaL_checknumber(state, 5);
    luaL_argcheck(state, duration > 0 && duration <= max_tone_duration, 5,
                  "expected a positive duration in seconds within the supported range");
    lua_pushboolean(state, play_tone(voice, hz, waveform, volume, duration));
    return 1;
}

template <Action action>
int command(lua_State* state)
{
    std::size_t voice = all_voices;
    if (action != Action::Stop || !lua_isnoneornil(state, 1)) {
        voice = check_voice(state);
    }

    double value = 0;
    if constexpr (action == Action::SetVolume) {
        value = check_volume(state, 2);
    } else if constexpr (action == Action::SetFrequency) {
        value = check_frequency(state, 2);
    }

    auto waveform = Waveform::Sine;
    if constexpr (action == Action::SetWaveform) {
        waveform = check_waveform(state, 2);
    }

    lua_pushboolean(state, post(action, voice, value, waveform));
    return 1;
}

int set_master_volume(lua_State* state)
{
    lua_pushboolean(state, post(Action::SetVolume, all_voices, check_volume(state, 1)));
    return 1;
}

int push_audio_table(lua_State* state)
{
    if (luaL_newmetatable(state, sound_type)) {
        lua_pushcfunction(state, release_sound);
        lua_setfield(state, -2, "__gc");
        lua_pushstring(state, sound_type);
        lua_setfield(state, -2, "__metatable");
    }
    lua_pop(state, 1);

    const luaL_Reg functions[] = {
        {"load", load_sound},
        {"play_wav", play_wav},
        {"play_tone", play_tone},
        {"stop", command<Action::Stop>},
        {"set_frequency", command<Action::SetFrequency>},
        {"set_waveform", command<Action::SetWaveform>},
        {"set_volume", command<Action::SetVolume>},
        {"set_master_volume", set_master_volume},
        {nullptr, nullptr},
    };
    luaL_newlib(state, functions);
    return 1;
}

}

lua_vm::Module lua_module()
{
    static const lua_vm::Module::Definition definition{"audio", push_audio_table};
    return lua_vm::Module{definition};
}

}
