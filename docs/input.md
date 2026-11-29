# input

Call `input.update()` before reading input each frame. The shell already polls input for apps it runs.

| API | Behavior |
| --- | --- |
| `input.update()` | Poll device input, buffer keyboard text, and snapshot mouse input. Returns no values. |
| `input.touch()` | Return an array of active contacts. Each entry has integer fields `id`, `x`, and `y`. Coordinates use the drawing canvas orientation and scale. |
| `input.mouse()` | Return the USB-A mouse state from the latest poll. |
| `input.key(name)` | Return whether a key is held. |
| `input.keyp(name [, include_repeat])` | Return whether a key was pressed or repeated in the latest poll. Pass `false` for the initial press only. |
| `input.keyr(name)` | Return whether a key was released in the latest poll. |
| `input.keys()` | Return two arrays of key names, the keys currently held and the keys pressed in the latest poll. |
| `input.txt()` | Return and clear buffered keyboard text. Returns `""` when empty. The buffer holds up to 256 bytes and skips Ctrl and Alt combinations. |
| `input.accel()` | Return accelerometer readings `x, y, z` in g, or `nil` if unavailable. |
| `input.gyro()` | Return gyroscope readings `x, y, z` in degrees per second, or `nil` if unavailable. |

Key names are case-sensitive. Use lowercase letters `a`–`z`, digits as strings (`"1"`, `"0"`), and names such as `escape`, `tab`, `enter`, `backspace`, `delete`, `space`, `left`, `right`, `up`, `down`, `ctrl`, `alt`, `shift`, and `sym`. The Tab5 keyboard's `Aa` key is `shift`. Punctuation keys use their primary printed symbol, including dedicated keys such as `"!"`, `"@"`, `"_"`, and `"+"`. For example, the dedicated `"!"` key and the `"1"` key have independent state.

A key's name stays the same while modifiers are held. Use `input.txt()` for the characters produced by those combinations. The single-key queries return `nil` when the keyboard is unavailable and raise an argument error for unknown names. `input.keys()` returns two empty arrays when the keyboard is unavailable.

Use `input.keyp("left")` for repeating navigation and `input.keyp("escape", false)` for a one-shot action. The first repeat is due after 400 ms, with further repeats at least 50 ms apart and at most one per key per poll. Modifier keys produce press and release events only. Managed apps can call `input.reset_repeats()` when changing views to suppress repeats from held keys until they are released.

## USB-A mouse

`input.mouse()` returns a table even when no mouse is connected:

| Field | Meaning |
| --- | --- |
| `connected` | Whether a supported mouse interface is active. |
| `dx`, `dy` | Relative movement in device counts since the previous poll. Positive values move right and down. |
| `wheel` | Vertical wheel delta in device counts since the previous poll. |
| `buttons` | Bit mask of currently held buttons. |
| `pressed`, `released` | Bit masks of button transitions since the previous poll. A quick click can set the same bit in both. |

Button bits follow HID usage order. Left is `1`, right is `2`, middle is `4`, and additional buttons use the subsequent bits. Test a button with an expression such as `(input.mouse().pressed & 1) ~= 0`.

Input accumulates between polls. Repeated reads in the same frame return the same values. Unplugging releases held buttons in the next poll. Report Protocol supplies the wheel and additional buttons when the descriptor exposes them. Boot Protocol supplies relative movement and three buttons.

TabOS reads one mouse interface on the built-in USB-A port. Apps can use these reports to implement a pointer or their own controls.
