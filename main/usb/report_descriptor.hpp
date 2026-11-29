#pragma once

#include <array>
#include <cstdint>
#include <span>

namespace tabos::usb::hid {

constexpr uint32_t generic_desktop = 0x00010000;
constexpr uint32_t usage_page_mask = 0xffff0000;
constexpr unsigned max_report_bytes = 1024;

struct UsageRange {
    uint32_t first;
    uint32_t last;
};

inline uint32_t usage_at(std::span<const UsageRange> ranges, unsigned index, bool repeat_last)
{
    for (const auto [first, last] : ranges) {
        if (index <= last - first) {
            return first + index;
        }
        index -= last - first + 1;
    }
    return repeat_last && !ranges.empty() ? ranges.back().last : 0;
}

struct InputItem {
    std::span<const UsageRange> usages;
    unsigned offset;
    unsigned size;
    unsigned count;
    int32_t logical_min;
    uint8_t report_id;
    uint32_t flags;
};

template<class ReadInput>
bool parse_descriptor(std::span<const uint8_t> descriptor, uint32_t application,
                      bool& numbered, ReadInput read_input)
{
    struct Globals {
        uint32_t usage_page = 0;
        uint32_t size = 0;
        uint32_t count = 0;
        int32_t logical_min = 0;
        uint8_t report_id = 0;
    };

    numbered = false;
    Globals global;
    std::array<Globals, 8> global_stack;
    unsigned stack_depth = 0;
    std::array<UsageRange, 32> usages;
    unsigned usage_count = 0;
    uint32_t minimum = 0;
    std::array<uint16_t, 256> offsets{};
    unsigned depth = 0;
    unsigned application_depth = 0;
    constexpr auto max_bits = max_report_bytes * 8;

    while (!descriptor.empty()) {
        const auto header = descriptor.front();
        descriptor = descriptor.subspan(1);
        if (header == 0xfe) {
            if (descriptor.size() < 2 || descriptor.size() < 2u + descriptor.front()) {
                return false;
            }
            descriptor = descriptor.subspan(2u + descriptor.front());
            continue;
        }

        const unsigned size_code = header & 3;
        const unsigned size = size_code == 3 ? 4 : size_code;
        if (descriptor.size() < size) {
            return false;
        }
        uint32_t value = 0;
        for (unsigned i = 0; i < size; ++i) {
            value |= uint32_t(descriptor[i]) << (8 * i);
        }
        const bool negative = size && (descriptor[size - 1] & 0x80);
        descriptor = descriptor.subspan(size);
        const uint32_t usage = size == 4 ? value : global.usage_page | value;
        const std::span<const UsageRange> local{usages.data(), usage_count};

        switch (header & 0xfc) {
        case 0x04: global.usage_page = (value & 0xffff) << 16; break;
        case 0x14:
            global.logical_min = negative ? int64_t(value) - (int64_t{1} << (8 * size)) : value;
            break;
        case 0x74: global.size = value; break;
        case 0x84:
            if (!value || value > 255) {
                return false;
            }
            global.report_id = value;
            numbered = true;
            break;
        case 0x94: global.count = value; break;
        case 0xa4:
            if (stack_depth == global_stack.size()) {
                return false;
            }
            global_stack[stack_depth++] = global;
            break;
        case 0xb4:
            if (!stack_depth) {
                return false;
            }
            global = global_stack[--stack_depth];
            break;
        case 0x18: minimum = usage; break;
        case 0x08: // Usage
        case 0x28: { // Usage Maximum
            const auto first = (header & 0xfc) == 0x08 ? usage : minimum;
            if (usage_count < usages.size() && first <= usage) {
                usages[usage_count++] = {first, usage};
            }
            break;
        }
        case 0xa0: // Collection
            ++depth;
            if (!application_depth && value == 1 && usage_at(local, 0, false) == application) {
                application_depth = depth;
            }
            break;
        case 0xc0: // End Collection
            if (!depth) {
                return false;
            }
            if (depth-- == application_depth) {
                application_depth = 0;
            }
            break;
        case 0x80: { // Input
            auto& offset = offsets[global.report_id];
            const auto bits = uint64_t(global.size) * global.count;
            if (offset > max_bits || bits > max_bits - offset) {
                offset = max_bits + 1;
                if (application_depth) {
                    return false;
                }
                break;
            }
            if (application_depth && !(value & 1) && global.size && global.size <= 32
                && !read_input(InputItem{local, offset, global.size, global.count, global.logical_min,
                                         global.report_id, value})) {
                return false;
            }
            offset += bits;
            break;
        }
        }

        if ((header & 0x0c) == 0) { // Main items consume local items.
            usage_count = 0;
            minimum = 0;
        }
    }

    return depth == 0 && stack_depth == 0;
}

inline uint32_t read_bits(std::span<const uint8_t> data, unsigned offset, unsigned size)
{
    uint32_t value = 0;
    for (unsigned bit = 0; bit < size; ++bit, ++offset) {
        value |= uint32_t((data[offset / 8] >> (offset % 8)) & 1) << bit;
    }
    return value;
}

inline int64_t signed_value(uint32_t raw, unsigned size, bool is_signed)
{
    return is_signed && (raw & (uint32_t{1} << (size - 1))) ? raw - (int64_t{1} << size) : raw;
}

}
