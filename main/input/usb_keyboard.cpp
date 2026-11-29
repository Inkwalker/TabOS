#include "usb_keyboard.hpp"
#include "usb/hid.hpp"

#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include <algorithm>

namespace tabos::input {
namespace {

KeyboardReportLayout layout;
std::array<UsbKeys, 256> report_states;
UsbKeys held;
portMUX_TYPE state_lock = portMUX_INITIALIZER_UNLOCKED;
UsbKeyboardFrame pending;

// USB events are serialized by the host. Only the pending samples cross tasks.
void publish(const UsbKeys& next, const usb::hid::Event* event = nullptr)
{
    const auto now = esp_timer_get_time();
    taskENTER_CRITICAL(&state_lock);
    if (event) {
        pending.connected = *event != usb::hid::Event::disconnected;
    }
    if (held != next) {
        held = next;
        // Preserve queued transitions while retaining the latest state under load.
        const auto slot = std::min<unsigned>(pending.count, pending.samples.size() - 1);
        pending.samples[slot] = {held, now};
        pending.count = slot + 1;
    }
    taskEXIT_CRITICAL(&state_lock);
}

void read_report(std::span<const uint8_t> data)
{
    KeyboardReport report;
    if (!layout.decode(data, report)) {
        return;
    }

    auto& previous = report_states[report.id];
    if (report.rollover) {
        // The modifier bits are still valid during an array rollover.
        auto modifiers = UsbKeys(0xff) << 0xe0;
        report.held = (previous & ~modifiers) | (report.held & modifiers);
    }
    if (report.held == previous) {
        return;
    }
    previous = report.held;
    UsbKeys next;
    for (const auto& state : report_states) {
        next |= state;
    }
    publish(next);
}

void on_event(usb::hid::Event event)
{
    report_states.fill({});
    publish({}, &event);
    if (event == usb::hid::Event::connected) {
        ESP_LOGI("usb_keyboard", "USB keyboard connected");
    }
}

}

const usb::hid::Handler usb_keyboard_handler = {
    .boot_protocol = usb::hid::BootProtocol::keyboard,
    .parse_descriptor = [](std::span<const uint8_t> data) { return layout.parse(data); },
    .use_boot_protocol = [] { layout.use_boot_protocol(); },
    .on_report = read_report,
    .on_event = on_event,
};

void poll_usb_keyboard(UsbKeyboardFrame& frame)
{
    taskENTER_CRITICAL(&state_lock);
    frame.count = pending.count;
    frame.connected = pending.connected;
    std::copy_n(pending.samples.begin(), frame.count, frame.samples.begin());
    pending.count = 0;
    taskEXIT_CRITICAL(&state_lock);
}

}
