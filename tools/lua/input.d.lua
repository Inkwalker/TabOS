---@meta

---@class input.Touch
---@field id integer Contact identifier.
---@field x integer Horizontal position in canvas pixels.
---@field y integer Vertical position in canvas pixels.

---@class input.Mouse
---@field connected boolean Whether a supported USB mouse interface is active.
---@field dx integer Horizontal movement in device counts since the previous poll.
---@field dy integer Vertical movement in device counts since the previous poll.
---@field wheel integer Vertical wheel delta in device counts since the previous poll.
---@field buttons integer Bit mask of held buttons (left = 1, right = 2, middle = 4).
---@field pressed integer Bit mask of buttons pressed since the previous poll.
---@field released integer Bit mask of buttons released since the previous poll.

---TabOS touch, USB mouse, combined Tab5 and USB keyboard, and IMU input.
---Poll with input.update() before reading each frame. The shell does this for managed apps.
input = {}

---Snapshot keyboard and mouse input and buffer keyboard text.
function input.update() end

---Return active contacts, using the drawing canvas orientation and scale.
---@return input.Touch[] touches
function input.touch() end

---Return the USB-A mouse state from the latest poll.
---@return input.Mouse mouse
function input.mouse() end

---Return whether a key is held, or nil if the keyboard is unavailable.
---@param name string Key name such as "a", "1", "enter", or "ctrl".
---@return boolean? held
function input.key(name) end

---Return whether a key was pressed or repeated in the latest poll, or nil if unavailable.
---@param name string Key name.
---@param include_repeat? boolean Pass false for the initial press only. Defaults to true.
---@return boolean? pressed
function input.keyp(name, include_repeat) end

---Suppress repeats from currently held keys until they are released. Available in managed apps.
function input.reset_repeats() end

---Return whether a key was released in the latest poll, or nil if unavailable.
---@param name string Key name.
---@return boolean? released
function input.keyr(name) end

---Return the held keys and the keys pressed in the latest poll.
---@return string[] held
---@return string[] pressed
function input.keys() end

---Return and clear buffered keyboard text; returns "" when empty.
---The buffer holds up to 256 bytes and skips Ctrl, Alt, and GUI combinations.
---@return string text
function input.txt() end

---Return accelerometer readings in g, or nil if unavailable.
---@return number? x
---@return number? y
---@return number? z
function input.accel() end

---Return gyroscope readings in degrees per second, or nil if unavailable.
---@return number? x
---@return number? y
---@return number? z
function input.gyro() end
