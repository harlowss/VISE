#pragma once

#include <utility>

namespace vise_menu {

// Flight keys are chosen by where they sit on the keyboard, not by the letter printed on them, so
// that W/A/S/D on QWERTY is Z/Q/S/D on AZERTY and the same hand position on every other layout.

// Set 1 scan code of a key named by its US (QWERTY) letter, or 0 for a key that is not remapped.
[[nodiscard]] constexpr unsigned us_letter_scan_code(int us_vk) noexcept {
    switch (us_vk) {
        case 'Q': return 0x10u;
        case 'W': return 0x11u;
        case 'E': return 0x12u;
        case 'A': return 0x1Eu;
        case 'S': return 0x1Fu;
        case 'D': return 0x20u;
        case 'Z': return 0x2Cu;
        case 'X': return 0x2Du;
        default: return 0u;
    }
}

// Virtual key that the current layout gives to the key at the US position of `us_vk`.
// `scan_to_vk(scan)` is MapVirtualKeyEx(scan, MAPVK_VSC_TO_VK, layout) in the game. Falls back to
// `us_vk` when the key is not remapped or the layout has no answer.
template <typename ScanToVk>
[[nodiscard]] int layout_vk(int us_vk, ScanToVk&& scan_to_vk) noexcept {
    const unsigned scan = us_letter_scan_code(us_vk);
    if (scan == 0u) {
        return us_vk;
    }
    const unsigned vk = static_cast<unsigned>(std::forward<ScanToVk>(scan_to_vk)(scan));
    return (vk > 0u && vk <= 255u) ? static_cast<int>(vk) : us_vk;
}

// "Flight Keys" menu choice, shared by noclip, freecam and animal flight.
enum class FlightKeys : int { Auto = 0, Qwerty = 1, Azerty = 2, Qwertz = 3, Count = 4 };

[[nodiscard]] constexpr FlightKeys sanitize_flight_keys(int raw) noexcept {
    return (raw >= 0 && raw < static_cast<int>(FlightKeys::Count)) ? static_cast<FlightKeys>(raw)
                                                                   : FlightKeys::Auto;
}

[[nodiscard]] constexpr const char* flight_keys_label(FlightKeys keys) noexcept {
    switch (keys) {
        case FlightKeys::Qwerty: return "WASD (QWERTY)";
        case FlightKeys::Azerty: return "ZQSD (AZERTY)";
        case FlightKeys::Qwertz: return "WASD (QWERTZ)";
        default: return "Auto";
    }
}

// Virtual key for `us_vk` under the player's choice; Auto asks the current layout.
template <typename ScanToVk>
[[nodiscard]] int flight_keys_vk(FlightKeys keys, int us_vk, ScanToVk&& scan_to_vk) noexcept {
    switch (keys) {
        case FlightKeys::Qwerty: return us_vk;
        case FlightKeys::Azerty:
            switch (us_vk) {
                case 'W': return 'Z';
                case 'A': return 'Q';
                case 'Q': return 'A';
                case 'Z': return 'W';
                default: return us_vk;
            }
        case FlightKeys::Qwertz: return us_vk == 'Z' ? 'Y' : us_vk;
        default: return layout_vk(us_vk, std::forward<ScanToVk>(scan_to_vk));
    }
}

} // namespace vise_menu
