#include "mouse_report.hpp"
#include "usb/report_descriptor.hpp"

#include <algorithm>

namespace tabos::input {
namespace {

constexpr uint32_t button_page = 0x00090000;

}

bool MouseReportLayout::parse(std::span<const uint8_t> descriptor)
{
    namespace hid = usb::hid;
    field_count_ = 0;
    bool has_x = false;
    bool has_y = false;
    const bool valid = hid::parse_descriptor(descriptor, hid::generic_desktop | 0x02, numbered_,
        [&](const hid::InputItem& item) {
            if (!(item.flags & 0x02)) { // Variable
                return true;
            }
            for (unsigned i = 0; i < item.count; ++i) {
                const auto usage = hid::usage_at(item.usages, i, true);
                const auto number = usage & ~hid::usage_page_mask;
                uint8_t mapped = 0;
                if ((usage & hid::usage_page_mask) == button_page && number >= 1 && number <= 32) {
                    mapped = number;
                } else if (item.flags & 0x04) { // Relative
                    switch (usage) {
                    case hid::generic_desktop | 0x30: mapped = x; has_x = true; break;
                    case hid::generic_desktop | 0x31: mapped = y; has_y = true; break;
                    case hid::generic_desktop | 0x38: mapped = wheel; break;
                    }
                }
                if (mapped) {
                    if (field_count_ == fields_.size()) {
                        return false;
                    }
                    fields_[field_count_++] = {uint16_t(item.offset + i * item.size),
                                               uint8_t(item.size), item.report_id,
                                               mapped, item.logical_min < 0};
                }
            }
            return true;
        });

    return valid && has_x && has_y
        && (!numbered_ || std::none_of(fields_.begin(), fields_.begin() + field_count_,
                                      [](const Field& field) { return field.report_id == 0; }));
}

void MouseReportLayout::use_boot_protocol()
{
    numbered_ = false;
    fields_[0] = {0, 1, 0, 1, false};
    fields_[1] = {1, 1, 0, 2, false};
    fields_[2] = {2, 1, 0, 3, false};
    fields_[3] = {8, 8, 0, x, true};
    fields_[4] = {16, 8, 0, y, true};
    field_count_ = 5;
}
bool MouseReportLayout::decode(std::span<const uint8_t> data, MouseReport& report) const
{
    if (data.empty()) {
        return false;
    }
    const auto id = numbered_ ? data.front() : 0;
    if (numbered_) {
        data = data.subspan(1);
    }
    report = {};
    bool matched = false;
    for (unsigned i = 0; i < field_count_; ++i) {
        const auto& field = fields_[i];
        if (field.report_id != id) {
            continue;
        }
        if (unsigned(field.offset) + field.size > data.size() * 8) {
            return false;
        }
        matched = true;
        const auto raw = usb::hid::read_bits(data, field.offset, field.size);
        const auto value = usb::hid::signed_value(raw, field.size, field.is_signed);
        switch (field.usage) {
        case x: report.dx += value; break;
        case y: report.dy += value; break;
        case wheel: report.wheel += value; break;
        default:
            const auto mask = uint32_t{1} << (field.usage - 1);
            report.button_mask |= mask;
            if (value) {
                report.buttons |= mask;
            }
            break;
        }
    }
    return matched;
}

}
