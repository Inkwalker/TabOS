#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <numbers>

#include "audio.hpp"

namespace tabos::audio::detail {

class Instrument {
public:
    virtual ~Instrument() = default;

    int sample()
    {
        const auto current_phase = phase;
        phase += phase_step;
        return render(current_phase);
    }

    void reset_phase()
    {
        set_phase(0);
    }

    // Keep phase and frequency continuous when a voice switches instruments.
    void continue_from(const Instrument& previous)
    {
        set_phase(previous.phase);
        phase_step = previous.phase_step;
    }

    void set_frequency(double frequency)
    {
        constexpr double phase_per_hz = 4294967296.0 / sample_rate;
        phase_step = std::max(uint32_t{1}, static_cast<uint32_t>(frequency * phase_per_hz));
    }

    virtual void match_phase(int) {}

protected:
    static constexpr int voice_peak = INT8_MAX;

    virtual void set_phase(uint32_t next)
    {
        phase = next;
    }

    uint32_t phase_step = 0;

private:
    virtual int render(uint32_t current_phase) = 0;

    uint32_t phase = 0;
};

class ToneInstrument : public Instrument {
public:
    // Accepts a wavetable waveform from Sine through Organ.
    explicit ToneInstrument(Waveform waveform)
        : table(wavetables[static_cast<std::size_t>(waveform)]) {}

    // The mixer initializes the shared bank before any instrument renders.
    static void initialize_wavetables()
    {
        auto& [sine, square, sawtooth, triangle, organ] = wavetables;
        for (int i = 0; i < table_size; ++i) {
            sine[i] = std::lround(voice_peak * std::sin(2 * std::numbers::pi * i / table_size));
            square[i] = i < table_size / 2 ? voice_peak : -voice_peak;
            sawtooth[i] = std::lround(voice_peak * (2.0 * i / (table_size - 1) - 1));
            triangle[i] = std::lround(voice_peak * (1 - 4 * std::abs(1.0 * i / table_size - 0.5)));
            // Two triangular lobes sharing a trough, with the second two-thirds as tall.
            const double lobe = 1 - std::abs(4.0 * (i % (table_size / 2)) / table_size - 1);
            const double rise = i < table_size / 2 ? 2.0 : 4.0 / 3;
            const double centered = rise * lobe - 5.0 / 6;
            organ[i] = std::lround(voice_peak * centered / (7.0 / 6));
        }
    }

    void match_phase(int amplitude) override
    {
        set_phase(matching_phase(table, amplitude));
    }

protected:
    int render(uint32_t current_phase) override
    {
        return table[current_phase >> phase_fraction_bits];
    }

private:
    static constexpr unsigned table_bits = 10;
    static constexpr unsigned phase_fraction_bits = 32 - table_bits;
    static constexpr int table_size = 1u << table_bits;

    using Wavetable = std::array<int8_t, table_size>;
    using Wavetables = std::array<Wavetable, static_cast<std::size_t>(Waveform::Noise)>;
    inline static Wavetables wavetables;

    const Wavetable& table;

    static constexpr uint32_t matching_phase(const Wavetable& table, int amplitude)
    {
        std::size_t closest = 0;
        int closest_difference = 2 * voice_peak + 1;
        for (std::size_t i = 0; i < table.size(); ++i) {
            const int difference = std::abs(static_cast<int>(table[i]) - amplitude);
            // Relative amplitude tolerance; zero requires an exact match.
            if (difference * 100 <= std::abs(amplitude) * 15) {
                return static_cast<uint32_t>(i) << phase_fraction_bits;
            }
            if (difference < closest_difference) {
                closest = i;
                closest_difference = difference;
            }
        }
        return static_cast<uint32_t>(closest) << phase_fraction_bits;
    }
};

class PhaserInstrument final : public ToneInstrument {
public:
    explicit PhaserInstrument(Waveform waveform) : ToneInstrument(waveform) {}

private:
    void set_phase(uint32_t next) override
    {
        ToneInstrument::set_phase(next);
        detuned_phase = static_cast<uint64_t>(next) << detune_bits;
    }

    int render(uint32_t current_phase) override
    {
        const int main_sample = ToneInstrument::render(current_phase);
        const int detuned_sample = ToneInstrument::render(static_cast<uint32_t>(detuned_phase >> detune_bits));
        // Detune downward by 1/128 of the main frequency.
        detuned_phase += (static_cast<uint64_t>(phase_step) << detune_bits) - phase_step;
        return (main_sample + detuned_sample) / 2;
    }

    static constexpr unsigned detune_bits = 7;
    uint64_t detuned_phase = 0;
};

class NoiseInstrument final : public Instrument {
public:
    void seed(uint32_t seed)
    {
        noise_state = seed == 0 ? 1 : seed;
    }

private:
    int render(uint32_t) override
    {
        // xorshift32 keeps the per-sample work in the mixer to integer operations.
        noise_state ^= noise_state << 13;
        noise_state ^= noise_state >> 17;
        noise_state ^= noise_state << 5;
        return static_cast<int>(noise_state % (2 * voice_peak + 1)) - voice_peak;
    }

    uint32_t noise_state = 1;
};

}
