#pragma once

#include <array>
#include <bitset>
#include <cstdint>

namespace tabos::input {

using KeyCode = uint16_t;
constexpr KeyCode ctrl_key = 0xe0;
constexpr KeyCode shift_key = 0xe1;
constexpr KeyCode alt_key = 0xe2;
constexpr KeyCode gui_key = 0xe3;
// A dedicated symbol has its own state, distinct from the USB key that types it with Shift.
constexpr KeyCode dedicated_symbol = 0x100;
constexpr KeyCode sym_key = 0x200;

using KeyBits = std::bitset<sym_key + 1>;
struct KeyboardFrame {
    KeyBits held;
    KeyBits pressed;
    KeyBits released;
    KeyBits repeated;
};

class KeyboardState {
public:
    enum class Source { tab5, usb };

    // Returns whether this change produced a new logical press.
    bool set(Source source, KeyCode code, bool down, int64_t now)
    {
        auto& keys = source == Source::tab5 ? tab5_ : usb_;
        const auto& other = source == Source::tab5 ? usb_ : tab5_;
        if (keys.test(code) == down) {
            return false;
        }
        keys.set(code, down);
        if (other.test(code)) {
            return false;
        }
        frame_.held.set(code, down);
        if (down) {
            frame_.pressed.set(code);
            if (repeatable(code)) {
                next_repeat_[code] = now + 400000;
            }
        } else {
            frame_.released.set(code);
        }
        return down;
    }

    bool held(KeyCode code) const { return frame_.held.test(code); }

    KeyboardFrame poll(int64_t now)
    {
        auto result = frame_;
        for (unsigned code = 0; code < result.held.size(); ++code) {
            if (result.held.test(code) && repeatable(code) && !result.pressed.test(code)
                && now >= next_repeat_[code]) {
                result.repeated.set(code);
                next_repeat_[code] = now + 50000;
            }
        }
        frame_.pressed.reset();
        frame_.released.reset();
        return result;
    }

private:
    static bool repeatable(KeyCode code)
    {
        return !(code >= ctrl_key && code <= 0xe7) && code != sym_key
            && code != 0x39 && code != 0x47 && code != 0x53; // Lock keys
    }

    KeyBits tab5_;
    KeyBits usb_;
    KeyboardFrame frame_;
    std::array<int64_t, KeyBits{}.size()> next_repeat_{};
};

}
