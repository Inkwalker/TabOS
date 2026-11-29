#pragma once

#include <array>
#include <bitset>
#include <cstdint>
#include <span>

#include "usb/report_descriptor.hpp"

namespace tabos::input {

using UsbKeys = std::bitset<256>;

struct KeyboardReport {
    UsbKeys held;
    uint8_t id = 0;
    bool rollover = false;
};

class KeyboardReportLayout {
public:
    bool parse(std::span<const uint8_t> descriptor);
    void use_boot_protocol();
    bool decode(std::span<const uint8_t> data, KeyboardReport& report) const;

private:
    struct Field {
        uint16_t offset;
        uint16_t count;
        uint8_t size;
        uint8_t report_id;
        uint8_t usage_begin;
        uint8_t usage_count;
        int32_t logical_min;
        bool variable;
    };

    std::array<Field, 32> fields_{};
    std::array<usb::hid::UsageRange, 64> usages_{};
    unsigned field_count_ = 0;
    unsigned usage_count_ = 0;
    bool numbered_ = false;
};

}
