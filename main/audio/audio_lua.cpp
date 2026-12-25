#include "audio.hpp"
#include "sound.hpp"

#include <array>
#include <cstring>
#include <limits>
#include <string_view>

#include "lua/module_definition.hpp"

extern "C" {
#include "lauxlib.h"
}

namespace tabos::audio {
namespace {

constexpr const char* sound_type = "audio.Sound";
constexpr const char* const waveform_names[] = {"sine", "square", "sawtooth", "triangle", "organ", "noise", "phaser", nullptr};
static_assert(std::size(waveform_names) == static_cast<std::size_t>(Waveform::Count) + 1);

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
    return static_cast<Waveform>(luaL_checkoption(state, argument, nullptr, waveform_names));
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

std::string_view raw_string(lua_State* state, int index)
{
    if (lua_type(state, index) != LUA_TSTRING) {
        return {};
    }
    std::size_t length;
    const auto* value = lua_tolstring(state, index, &length);
    return {value, length};
}

double note_number(lua_State* state, int table, const char* field)
{
    lua_pushstring(state, field);
    const auto type = lua_rawget(state, table);
    const auto value = type == LUA_TNUMBER ? lua_tonumber(state, -1) : std::numeric_limits<double>::quiet_NaN();
    lua_pop(state, 1);
    return value;
}

const char* read_note(lua_State* state, int table, Note& note, lua_Integer index, lua_Integer count)
{
    note.hz = note_number(state, table, "hz");
    if (!(note.hz > 0 && note.hz < sample_rate / 2)) {
        return ".hz must be a number above 0 and below 11025";
    }
    note.volume = note_number(state, table, "volume");
    if (!(note.volume >= 0 && note.volume <= 1)) {
        return ".volume must be a number from 0 to 1";
    }
    note.duration = note_number(state, table, "duration");
    if (!(note.duration > 0 && note.duration <= max_tone_duration)) {
        return ".duration must be a positive number of seconds within the supported range";
    }

    lua_pushliteral(state, "waveform");
    lua_rawget(state, table);
    const auto waveform = raw_string(state, -1);
    std::size_t waveform_index = 0;
    while (waveform_names[waveform_index] && waveform != waveform_names[waveform_index]) {
        ++waveform_index;
    }
    lua_pop(state, 1);
    if (!waveform_names[waveform_index]) {
        return ".waveform must be sine, square, sawtooth, triangle, organ, noise, or phaser";
    }
    note.waveform = static_cast<Waveform>(waveform_index);

    lua_pushliteral(state, "loop_offset");
    const auto offset_type = lua_rawget(state, table);
    int is_integer;
    const auto offset = lua_tointegerx(state, -1, &is_integer);
    lua_pop(state, 1);
    if (offset_type != LUA_TNIL) {
        if (offset_type != LUA_TNUMBER || !is_integer || offset < 1 - index || offset > count - index) {
            return ".loop_offset must be an integer pointing to a note in the effect, or zero";
        }
        note.loop_offset = static_cast<int>(offset);
    }

    lua_pushnil(state);
    while (lua_next(state, table) != 0) {
        const auto key = raw_string(state, -2);
        if (key != "hz" && key != "waveform" && key != "volume" && key != "duration" && key != "loop_offset") {
            lua_pop(state, 2);
            return " contains an unknown field";
        }
        lua_pop(state, 1);
    }
    return nullptr;
}

int sfx_error(lua_State* state, const char* message, int note = 0)
{
    lua_pushboolean(state, false);
    if (note != 0) {
        lua_pushfstring(state, "sound[%d]%s", note, message);
    } else {
        lua_pushstring(state, message);
    }
    return 2;
}

int sfx(lua_State* state)
{
    if (!lua_istable(state, 1)) {
        return sfx_error(state, "sound must be an array of notes");
    }
    std::size_t voice = all_voices;
    if (!lua_isnoneornil(state, 2)) {
        const auto value = lua_tointeger(state, 2);
        if (lua_type(state, 2) != LUA_TNUMBER || value < 1 || value > static_cast<lua_Integer>(voice_count)) {
            return sfx_error(state, "voice must be an integer from 1 to 6");
        }
        voice = static_cast<std::size_t>(value - 1);
    }

    // Lua's length operator can return any border of a sparse array.
    lua_Integer last = 0;
    lua_pushnil(state);
    while (lua_next(state, 1) != 0) {
        const auto index = lua_tointeger(state, -2);
        if (!lua_isinteger(state, -2) || index < 1 || index > static_cast<lua_Integer>(max_sfx_notes)) {
            return sfx_error(state, "sound must use consecutive integer keys from 1 to at most 32");
        }
        if (index > last) {
            last = index;
        }
        lua_pop(state, 1);
    }
    if (last == 0) {
        return sfx_error(state, "sound must contain at least one note");
    }

    std::array<Note, max_sfx_notes> notes;
    for (lua_Integer i = 1; i <= last; ++i) {
        if (lua_rawgeti(state, 1, i) != LUA_TTABLE) {
            return sfx_error(state, " must be a note table", static_cast<int>(i));
        }
        if (const auto* error = read_note(state, lua_gettop(state), notes[i - 1], i, last)) {
            return sfx_error(state, error, static_cast<int>(i));
        }
        lua_pop(state, 1);
    }
    if (const auto* error = play_sfx(voice, {notes.data(), static_cast<std::size_t>(last)})) {
        return sfx_error(state, error);
    }
    lua_pushboolean(state, true);
    return 1;
}

int stop(lua_State* state)
{
    const auto voice = lua_isnoneornil(state, 1) ? all_voices : check_voice(state);
    if (!lua_isnoneornil(state, 2)) {
        luaL_checktype(state, 2, LUA_TBOOLEAN);
    }
    lua_pushboolean(state, post(Action::Stop, voice, 0, Waveform::Sine, lua_toboolean(state, 2)));
    return 1;
}

template <Action action>
int command(lua_State* state)
{
    const auto voice = check_voice(state);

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

int idle(lua_State* state)
{
    const auto voice = lua_isnoneornil(state, 1) ? all_voices : check_voice(state);
    lua_pushboolean(state, is_idle(voice));
    return 1;
}

int headphones(lua_State* state)
{
    const auto jack = headphone_state();
    if (jack == JackState::Unknown) {
        lua_pushnil(state);
    } else {
        lua_pushboolean(state, jack == JackState::Connected);
    }
    return 1;
}

int get_position(lua_State* state)
{
    lua_pushinteger(state, position(check_voice(state)));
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
        {"sfx", sfx},
        {"stop", stop},
        {"idle", idle},
        {"headphones", headphones},
        {"position", get_position},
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
