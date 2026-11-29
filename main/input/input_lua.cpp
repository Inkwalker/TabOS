#include "input.hpp"
#include "keyboard_state.hpp"
#include "usb_keyboard.hpp"
#include "usb_mouse.hpp"

#include "esp_timer.h"
#include "gfx/gfx.hpp"
#include "lua/module_definition.hpp"
#include "system/system.hpp"
#include "unit/unit_Tab5Keyboard.hpp"
#include "utility/hid_keycode.hpp"

#include <array>
#include <string_view>

extern "C" {
#include "lauxlib.h"
}

namespace tabos::input {
namespace {

namespace keys = m5::unit::tab5_keyboard;
m5::unit::UnitTab5Keyboard* keyboard = nullptr;
int64_t next_keyboard_attempt = 0;
constexpr unsigned keyboard_fifo_size = 32;
constexpr unsigned keyboard_rows = keys::KEY_COUNT / keys::KEY_COL_COUNT;

struct NamedKey {
    std::string_view name;
    KeyCode code;
};

constexpr NamedKey named_keys[] = {
    {"a", 0x04}, {"b", 0x05}, {"c", 0x06}, {"d", 0x07}, {"e", 0x08}, {"f", 0x09},
    {"g", 0x0A}, {"h", 0x0B}, {"i", 0x0C}, {"j", 0x0D}, {"k", 0x0E}, {"l", 0x0F},
    {"m", 0x10}, {"n", 0x11}, {"o", 0x12}, {"p", 0x13}, {"q", 0x14}, {"r", 0x15},
    {"s", 0x16}, {"t", 0x17}, {"u", 0x18}, {"v", 0x19}, {"w", 0x1A}, {"x", 0x1B},
    {"y", 0x1C}, {"z", 0x1D},
    {"1", 0x1E}, {"2", 0x1F}, {"3", 0x20}, {"4", 0x21}, {"5", 0x22},
    {"6", 0x23}, {"7", 0x24}, {"8", 0x25}, {"9", 0x26}, {"0", 0x27},
    {"enter", 0x28}, {"escape", 0x29}, {"backspace", 0x2A}, {"tab", 0x2B}, {"space", 0x2C},
    {"-", 0x2D}, {"=", 0x2E}, {"[", 0x2F}, {"]", 0x30}, {"\\", 0x31},
    {";", 0x33}, {"'", 0x34}, {"`", 0x35}, {",", 0x36}, {".", 0x37}, {"/", 0x38},
    {"capslock", 0x39}, {"f1", 0x3A}, {"f2", 0x3B}, {"f3", 0x3C}, {"f4", 0x3D},
    {"f5", 0x3E}, {"f6", 0x3F}, {"f7", 0x40}, {"f8", 0x41}, {"f9", 0x42},
    {"f10", 0x43}, {"f11", 0x44}, {"f12", 0x45}, {"printscreen", 0x46},
    {"scrolllock", 0x47}, {"pause", 0x48}, {"insert", 0x49}, {"home", 0x4A},
    {"pageup", 0x4B}, {"delete", 0x4C}, {"end", 0x4D}, {"pagedown", 0x4E},
    {"right", 0x4F}, {"left", 0x50}, {"down", 0x51}, {"up", 0x52},
    {"numlock", 0x53}, {"kp_divide", 0x54}, {"kp_multiply", 0x55}, {"kp_subtract", 0x56},
    {"kp_add", 0x57}, {"kp_enter", 0x58}, {"kp_1", 0x59}, {"kp_2", 0x5A},
    {"kp_3", 0x5B}, {"kp_4", 0x5C}, {"kp_5", 0x5D}, {"kp_6", 0x5E},
    {"kp_7", 0x5F}, {"kp_8", 0x60}, {"kp_9", 0x61}, {"kp_0", 0x62}, {"kp_decimal", 0x63},
    {"menu", 0x65}, {"kp_equal", 0x67},
    {"f13", 0x68}, {"f14", 0x69}, {"f15", 0x6A}, {"f16", 0x6B}, {"f17", 0x6C},
    {"f18", 0x6D}, {"f19", 0x6E}, {"f20", 0x6F}, {"f21", 0x70}, {"f22", 0x71},
    {"f23", 0x72}, {"f24", 0x73},
    {"ctrl", ctrl_key}, {"shift", shift_key}, {"alt", alt_key}, {"gui", gui_key}, {"sym", sym_key},
    {"!", dedicated_symbol | 0x1E}, {"@", dedicated_symbol | 0x1F},
    {"#", dedicated_symbol | 0x20}, {"$", dedicated_symbol | 0x21},
    {"%", dedicated_symbol | 0x22}, {"^", dedicated_symbol | 0x23},
    {"&", dedicated_symbol | 0x24}, {"*", dedicated_symbol | 0x25},
    {"(", dedicated_symbol | 0x26}, {")", dedicated_symbol | 0x27},
    {"_", dedicated_symbol | 0x2D}, {"+", dedicated_symbol | 0x2E},
};

KeyboardState keyboard_state;
KeyboardFrame keyboard_frame;
bool keyboard_available = false;
UsbKeys usb_held;
UsbKeyboardFrame usb_frame;
std::array<char, 256> pending_text;
std::size_t pending_text_size = 0;
MouseState mouse_frame;

KeyCode tab5_keycode(uint8_t row, uint8_t col)
{
    switch (keys::toKeyIndex(row, col)) {
    case keys::KIDX_SYM: return sym_key;
    case keys::KIDX_AA: return shift_key;
    case keys::KIDX_CTRL: return ctrl_key;
    case keys::KIDX_ALT: return alt_key;
    }

    const auto mapping = keys::keyMatrixToHidBase(row, col);
    return mapping.keycode | (mapping.modifier ? dedicated_symbol : 0);
}

void append_key_text(uint8_t usage, uint8_t modifiers = 0)
{
    if (keyboard_state.held(ctrl_key) || keyboard_state.held(alt_key) || keyboard_state.held(gui_key)) {
        return;
    }
    if (keyboard_state.held(shift_key)) {
        modifiers |= 0x02;
    }
    const auto character = keys::hidUsageToChar(usage, modifiers);
    if (character && pending_text_size < pending_text.size()) {
        pending_text[pending_text_size++] = character;
    }
}

void update_usb_keyboard()
{
    poll_usb_keyboard(usb_frame);
    for (unsigned i = 0; i < usb_frame.count; ++i) {
        const auto& [raw, time_us] = usb_frame.samples[i];
        const auto right_modifiers = UsbKeys(0xf0) << ctrl_key;
        const auto held = (raw & ~right_modifiers) | ((raw & right_modifiers) >> 4);
        const auto changed = held ^ usb_held;
        usb_held = held;

        // Apply modifiers before evaluating text from the same HID report.
        for (KeyCode code = ctrl_key; code <= gui_key; ++code) {
            keyboard_state.set(KeyboardState::Source::usb, code, held.test(code), time_us);
        }
        for (KeyCode code = 4; code < held.size(); ++code) {
            if (changed.test(code) && (code < ctrl_key || code > gui_key)
                && keyboard_state.set(KeyboardState::Source::usb, code, held.test(code), time_us)) {
                append_key_text(code);
            }
        }
    }
}

void update_tab5_keyboard()
{
    keyboard->update();
    const auto now = esp_timer_get_time();
    while (!keyboard->empty()) {
        const auto event = keyboard->oldest();
        keyboard->discard();
        if (event.type != keys::EventType::Key || event.repeat) {
            continue;
        }

        const auto [row, col, pressed] = event.key;
        if (row >= keyboard_rows || col >= keys::KEY_COL_COUNT) {
            continue;
        }
        if (keyboard_state.set(KeyboardState::Source::tab5, tab5_keycode(row, col), pressed, now)
            && !keys::isModifierKey(row, col)) {
            const auto mapping = keyboard_state.held(sym_key)
                ? keys::keyMatrixToHidSym(row, col)
                : keys::keyMatrixToHidBase(row, col);
            append_key_text(mapping.keycode, mapping.modifier);
        }
    }

    // Reconcile held keys if the built-in event FIFO overflowed.
    for (uint8_t row = 0; row < keyboard_rows; ++row) {
        for (uint8_t col = 0; col < keys::KEY_COL_COUNT; ++col) {
            keyboard_state.set(KeyboardState::Source::tab5, tab5_keycode(row, col),
                               keyboard->nowBits().test(keys::toKeyIndex(row, col)), now);
        }
    }
}

int update(lua_State*)
{
    M5.update();

    const auto now = esp_timer_get_time();
    if (!keyboard && now >= next_keyboard_attempt) {
        next_keyboard_attempt = now + 1000000;
        auto* device = system::attached_keyboard();
        if (device) {
            auto config = device->component_config();
            config.stored_size = keyboard_fifo_size;
            device->component_config(config);
            if (device->begin()) {
                keyboard = device;
            }
        }
    }
    update_usb_keyboard();
    if (keyboard) {
        update_tab5_keyboard();
    }
    keyboard_frame = keyboard_state.poll(esp_timer_get_time());
    keyboard_available = keyboard || usb_frame.connected
        || keyboard_frame.pressed.any() || keyboard_frame.released.any();
    mouse_frame = poll_mouse();
    return 0;
}

int mouse(lua_State* state)
{
    lua_createtable(state, 0, 7);
    lua_pushboolean(state, mouse_frame.connected);
    lua_setfield(state, -2, "connected");
    lua_pushinteger(state, mouse_frame.dx);
    lua_setfield(state, -2, "dx");
    lua_pushinteger(state, mouse_frame.dy);
    lua_setfield(state, -2, "dy");
    lua_pushinteger(state, mouse_frame.wheel);
    lua_setfield(state, -2, "wheel");
    lua_pushinteger(state, mouse_frame.buttons);
    lua_setfield(state, -2, "buttons");
    lua_pushinteger(state, mouse_frame.pressed);
    lua_setfield(state, -2, "pressed");
    lua_pushinteger(state, mouse_frame.released);
    lua_setfield(state, -2, "released");
    return 1;
}

int touches(lua_State* state)
{
    const auto count = M5.Touch.getCount();
    lua_createtable(state, count, 0);
    unsigned seen_ids = 0;
    int index = 0;
    for (int i = 0; i < count; ++i) {
        const auto& touch = M5.Touch.getDetail(i);
        const auto id_bit = 1u << touch.id;
        // getCount() can include release states as well as active contacts.
        if (!touch.isPressed() || (seen_ids & id_bit)) {
            continue;
        }
        seen_ids |= id_bit;

        lua_createtable(state, 0, 3);
        lua_pushinteger(state, touch.id);
        lua_setfield(state, -2, "id");
        // Undo the presenter's landscape rotation and scale to the Lua canvas.
        lua_pushinteger(state, (gfx::screen_width - 1 - touch.y) / gfx::scale);
        lua_setfield(state, -2, "x");
        lua_pushinteger(state, touch.x / gfx::scale);
        lua_setfield(state, -2, "y");
        lua_rawseti(state, -2, ++index);
    }
    return 1;
}

KeyCode check_keycode(lua_State* state)
{
    luaL_checktype(state, 1, LUA_TSTRING);
    std::size_t length;
    const auto* value = lua_tolstring(state, 1, &length);
    const std::string_view name{value, length};
    for (const auto& key : named_keys) {
        if (name == key.name) {
            return key.code;
        }
    }
    luaL_argerror(state, 1, "unknown key name");
    return 0;
}

template <KeyBits KeyboardFrame::*bits>
int key_state(lua_State* state)
{
    const auto code = check_keycode(state);
    if (keyboard_available) lua_pushboolean(state, (keyboard_frame.*bits).test(code));
    else lua_pushnil(state);
    return 1;
}

int key_press(lua_State* state)
{
    const auto code = check_keycode(state);
    if (!lua_isnoneornil(state, 2)) luaL_checktype(state, 2, LUA_TBOOLEAN);
    const bool include_repeat = lua_isnoneornil(state, 2) || lua_toboolean(state, 2);
    if (keyboard_available) {
        lua_pushboolean(state, keyboard_frame.pressed.test(code)
            || (include_repeat && keyboard_frame.repeated.test(code)));
    } else {
        lua_pushnil(state);
    }
    return 1;
}

void push_key_names(lua_State* state, const KeyBits& bits)
{
    lua_createtable(state, bits.count(), 0);
    int index = 0;
    for (const auto& key : named_keys) {
        if (bits.test(key.code)) {
            lua_pushlstring(state, key.name.data(), key.name.size());
            lua_rawseti(state, -2, ++index);
        }
    }
}

int key_names(lua_State* state)
{
    push_key_names(state, keyboard_frame.held);
    push_key_names(state, keyboard_frame.pressed);
    return 2;
}

int read_text(lua_State* state)
{
    lua_pushlstring(state, pending_text.data(), pending_text_size);
    pending_text_size = 0;
    return 1;
}

template <bool (m5::IMU_Class::*read)(float*, float*, float*)>
int read_imu(lua_State* state)
{
    float x, y, z;
    if (!M5.Imu.isEnabled() || !(M5.Imu.*read)(&x, &y, &z)) {
        lua_pushnil(state);
        return 1;
    }

    lua_pushnumber(state, x);
    lua_pushnumber(state, y);
    lua_pushnumber(state, z);
    return 3;
}

int push_input_table(lua_State* state)
{
    const luaL_Reg functions[] = {
        {"update", update},
        {"touch", touches},
        {"mouse", mouse},
        {"key", key_state<&KeyboardFrame::held>},
        {"keyp", key_press},
        {"keyr", key_state<&KeyboardFrame::released>},
        {"keys", key_names},
        {"txt", read_text},
        {"accel", read_imu<&m5::IMU_Class::getAccel>},
        {"gyro", read_imu<&m5::IMU_Class::getGyro>},
        {nullptr, nullptr},
    };
    luaL_newlib(state, functions);
    return 1;
}

}

lua_vm::Module lua_module()
{
    static const lua_vm::Module::Definition definition{"input", push_input_table};
    return lua_vm::Module{definition};
}

}
