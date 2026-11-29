#pragma once

#include "keyboard_report.hpp"

namespace tabos::usb::hid {
struct Handler;
}

namespace tabos::input {

struct UsbKeyboardSample {
    UsbKeys held;
    int64_t time_us;
};

struct UsbKeyboardFrame {
    std::array<UsbKeyboardSample, 32> samples;
    unsigned count = 0;
    bool connected = false;
};

extern const usb::hid::Handler usb_keyboard_handler;
void poll_usb_keyboard(UsbKeyboardFrame& frame);

}
