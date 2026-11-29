#include "keyboard_report.hpp"

#include <algorithm>

namespace tabos::input {
namespace {

namespace hid = usb::hid;
constexpr uint32_t keyboard_page = 0x00070000;
constexpr auto keyboard_application = hid::generic_desktop | 0x06;

bool is_keyboard_usage(uint32_t usage)
{
    return (usage & hid::usage_page_mask) == keyboard_page;
}

}

bool KeyboardReportLayout::parse(std::span<const uint8_t> descriptor)
{
    field_count_ = usage_count_ = 0;
    const bool valid = hid::parse_descriptor(descriptor, keyboard_application, numbered_,
        [&](const hid::InputItem& item) {
            if ((item.flags & 4) || !item.count
                || std::none_of(item.usages.begin(), item.usages.end(),
                                [](const auto& range) { return is_keyboard_usage(range.first); })) {
                return true;
            }
            if (field_count_ == fields_.size() || usage_count_ + item.usages.size() > usages_.size()) {
                return false;
            }
            fields_[field_count_++] = {uint16_t(item.offset), uint16_t(item.count), uint8_t(item.size),
                                     item.report_id, uint8_t(usage_count_), uint8_t(item.usages.size()),
                                     item.logical_min, bool(item.flags & 2)};
            std::copy(item.usages.begin(), item.usages.end(), usages_.begin() + usage_count_);
            usage_count_ += item.usages.size();
            return true;
        });
    return valid && field_count_
        && (!numbered_ || std::none_of(fields_.begin(), fields_.begin() + field_count_,
                                      [](const auto& field) { return field.report_id == 0; }));
}

void KeyboardReportLayout::use_boot_protocol()
{
    numbered_ = false;
    usages_[0] = {keyboard_page | 0xe0, keyboard_page | 0xe7};
    usages_[1] = {keyboard_page, keyboard_page | 0xff};
    fields_[0] = {0, 8, 1, 0, 0, 1, 0, true};
    fields_[1] = {16, 6, 8, 0, 1, 1, 0, false};
    field_count_ = 2;
}

bool KeyboardReportLayout::decode(std::span<const uint8_t> data, KeyboardReport& report) const
{
    if (data.empty()) {
        return false;
    }
    report = {};
    if (numbered_) {
        report.id = data.front();
        data = data.subspan(1);
    }
    bool matched = false;
    for (unsigned f = 0; f < field_count_; ++f) {
        const auto& field = fields_[f];
        if (field.report_id != report.id) {
            continue;
        }
        if (field.offset + unsigned(field.size) * field.count > data.size() * 8) {
            return false;
        }
        matched = true;
        const std::span<const hid::UsageRange> usages{usages_.data() + field.usage_begin, field.usage_count};
        for (unsigned i = 0; i < field.count; ++i) {
            const auto raw = hid::read_bits(data, field.offset + i * field.size, field.size);
            if (field.variable && !raw) {
                continue;
            }
            const auto index = field.variable ? int64_t(i)
                : hid::signed_value(raw, field.size, field.logical_min < 0) - field.logical_min;
            if (index < 0 || index > UINT32_MAX) {
                continue;
            }
            const auto usage = hid::usage_at(usages, index, field.variable);
            if (!is_keyboard_usage(usage)) {
                continue;
            }
            const auto code = usage & 0xffff;
            if (code >= 4 && code < report.held.size()) {
                report.held.set(code);
            } else if (code >= 1 && code <= 3) {
                report.rollover = true;
            }
        }
    }
    return matched;
}

}
