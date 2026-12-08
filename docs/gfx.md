# gfx

Drawing starts with a 320 × 180 landscape canvas with origin `(0, 0)` at the top left. Coordinates are integers from −32768 to 32767. Colors are RGB565 integers from 0 to 65535. An optional drawing color defaults to the current color when omitted or `nil`. The initial drawing color is white.

The Lua shell calls `gfx.flip()` at the end of each update, after app and shell drawing. Apps do not need to present frames themselves. Explicit calls remain available, including `gfx.flip(sprite)` for saving canvas pixels.

Renderer state can change between calls to an app's `update(dt)`. The shell shares the renderer, and `gfx.flip()` resets clipping. Set the font, drawing color, fill pattern, and clip rectangle your app needs before drawing in each update.

| API | Behavior |
| --- | --- |
| `gfx.width`, `gfx.height` | Active canvas dimensions in pixels. |
| `gfx.target(width, height)` | Wait for preceding commands, discard the previous canvas, and select a fresh black canvas. Reset clipping and the text cursor. Dimensions must be in 1–32767 and `width * height` must be at most 65536. |
| `gfx.target()` | Select a fresh black 320 × 180 canvas, discarding the previous canvas. |
| `gfx.cls([color])` | Fill the canvas. Defaults to black. |
| `gfx.flip()` | Wait for queued drawing, then copy the active canvas into a 320 × 180 PSRAM mailbox for asynchronous display, replacing any pending frame. Place pixels at the top-left corner, clip excess pixels, and fill unused pixels with black. Leave canvas pixels intact and reset clipping on success. Raise an error on failure. |
| `gfx.flip(sprite)` | Wait for queued drawing, then save all canvas pixels to an equally sized sprite. Leave canvas pixels intact and reset clipping. Raise an error for a closed or differently sized sprite. |
| `gfx.clip(x, y, w, h)` | Replace the active canvas clip rectangle. Restrict drawing, including `cls`, to its intersection with canvas bounds. Dimensions must be in 1–32767. |
| `gfx.clip()` | Reset the clip rectangle to the active canvas size. |
| `gfx.presenter_fps()` | Return the last sampled display presentation rate, or `0` before the first sample. |
| `gfx.color(color)` | Set the current drawing color. |
| `gfx.fill_pattern([mask])` | Set the repeating 4×4 fill mask for `rectfill`, `circfill`, and `tri`. With no arguments, restore solid fills. |
| `gfx.rgb(r, g, b)` | Pack three integer channels in 0–255 into an RGB565 integer. |
| `gfx.rgb(color)` | Unpack RGB565 into three 8-bit channel values `r, g, b`. |
| `gfx.pset(x, y [, color])` | Draw a pixel. |
| `gfx.pget(x, y)` | Wait for queued drawing to finish, then read a pixel from the drawing canvas as RGB565. |
| `gfx.circ(x, y, radius [, color])` | Draw a circle outline centered at `(x, y)`. |
| `gfx.circfill(x, y, radius [, color])` | Draw a filled circle. |
| `gfx.oval(x, y, rx, ry [, color])` | Draw an ellipse outline centered at `(x, y)`. |
| `gfx.ovalfill(x, y, rx, ry [, color])` | Draw a filled ellipse. |
| `gfx.rect(x, y, width, height [, color])` | Draw a rectangle outline from the top-left corner. |
| `gfx.rectfill(x, y, width, height [, color])` | Draw a filled rectangle from the top-left corner. |
| `gfx.line(x1, y1, x2, y2 [, color])` | Draw a line including both endpoints. |
| `gfx.tri(x1, y1, x2, y2, x3, y3 [, color])` | **Experimental.** Draw a filled triangle. Vertices can be in either winding order. Collinear or coincident vertices draw nothing. |
| `gfx.tline(spr, x0, y0, x1, y1, sx, sy, sdx, sdy)` | Draw a textured line including both endpoints, starting with sprite position `(sx, sy)` and advancing it by `(sdx, sdy)` per line pixel. |
| `gfx.ttri(spr, x1, y1, x2, y2, x3, y3, u1, v1, u2, v2, u3, v3)` | **Experimental.** Draw a textured triangle. Each `(u, v)` pair maps to the corresponding `(x, y)` vertex. |
| `gfx.print(x, y, text [, color])` | Draw a string in the active font starting at `(x, y)` with automatic wrapping disabled. |
| `gfx.create_font(data)` | Create a proportional 1-bit font from a font table. Return font userdata, or `nil, error` if the data is invalid or allocation fails. |
| `gfx.set_font([font])` | Select a font for subsequent text commands. Return the previous font, or `nil` if the default system font was selected. Omit the argument or pass `nil` to select the default. |
| `gfx.load_sprite(path)` | Load a PNG at its native dimensions. Return a sprite object, or `nil, error` on failure. |
| `gfx.create_sprite(width, height)` | Allocate a black RGB565 sprite in PSRAM. Dimensions must be in 1–32767. Return a sprite object, or `nil, error` on allocation failure. |
| `gfx.spr(sprite, x, y [, transparent [, flip_x [, flip_y]]])` | Draw a sprite with its top-left at `(x, y)`. Optional `transparent` skips an RGB565 color. Mirror flags default to `false`. |
| `sprite.width`, `sprite.height` | Read-only sprite dimensions in pixels. |
| `gfx.sspr(sprite, sx, sy, sw, sh, dx, dy [, dw [, dh [, key [, flip_x [, flip_y]]]]])` | Draw a source rectangle at `(dx, dy)` with nearest-neighbor scaling. `dw` and `dh` default to `sw` and `sh`. Color key and mirror flags work as in `spr`. |
| `sprite:pget(x, y)` | Read a sprite pixel as RGB565, relative to its top-left corner `(0, 0)`. |
| `sprite:save(path)` | Write the whole sprite as an opaque PNG, overwriting an existing file. Return `true`, or `nil, error` on encoding or file failure. Parent directories must already exist. |
| `sprite:close()` | Release sprite memory. Closing more than once is safe. |

Circle radii are integers in 0–32767, ellipse radii in 0–512, and rectangle dimensions in 1–32767. Drawing and setter calls return no values.

The fill mask is an integer from `0x0000` to `0xFFFF`. Bit `4 * (y % 4) + (x % 4)` selects whether to write the fill color at canvas pixel `(x, y)`. A zero bit preserves the existing pixel. `0xA5A5` gives a checkerboard, and `0xFFFF` restores the initial solid fill. Pattern changes take effect in queue order and persist across `flip()` and `target()`. `cls()` always fills its clipped region with a solid color.

Sprite and `sspr` dimensions must be in 1–32767. PNG transparency is flattened against black; sprites do not retain alpha.

Sprite drawing respects canvas bounds and the active clip rectangle without changing the source. In `sspr`, samples outside the sprite leave destination pixels unchanged. Use `nil` to skip optional arguments before later ones.

In `tline`, source positions and steps are required finite numbers and may be fractional. Source positions wrap independently at the sprite width and height, including negative positions and steps. Sampling uses single-precision arithmetic and takes the `floor` of each wrapped position. Sampling starts at `(x0, y0)` and advances toward `(x1, y1)`, even across clipped pixels. A zero-length line draws one sample. All sampled colors are drawn.

In `ttri`, UVs are finite numbers in sprite pixels measured from the top-left corner. UVs are interpolated affinely across the triangle, wrapped independently at the sprite width and height (including negative values), and rounded down to select a sprite pixel. All sampled RGB565 colors are drawn. The active clip rectangle limits drawing without changing UV interpolation. Collinear or coincident vertices draw nothing.

`tri` and `ttri` use single-precision interpolation. Rounding can affect pixels near triangle edges and, in `ttri`, near texel boundaries.

Sprites are released by garbage collection, VM shutdown, `sprite:close()`, or a Lua `<close>` local. Using a closed sprite raises an error, except for repeated `close()` calls.

Save a font as a data-only `.font` file and pass the result of `fs.read_table()` to `gfx.create_font()`. Use one UTF-8 character in the Basic Multilingual Plane as each glyph key. Characters can be listed in any order, with gaps between code points.

`line_height` is the newline advance in pixels (1–255). Each glyph has an `advance` from 0 to 255 and a `rows` array with at most 255 entries, ordered top to bottom. Set `width` to 1–31 for a visible glyph. Each row is a nonnegative integer, in decimal or hex, whose low `width` bits represent that row. Within those bits, the highest bit is the leftmost pixel. The width preserves leading zero pixels. A space can use `rows = {}` and omit `width`.

`x_offset` and `y_offset` place the bitmap relative to the cursor's x position and the baseline. Both are integers from −128 to 127. `x_offset` defaults to zero and `y_offset` defaults to minus the row count. For example, save this as `tiny.font`.

```lua
{
    line_height = 4,
    glyphs = {
        ["A"] = { width = 3, advance = 4, rows = { 0x2, 0x5, 0x7 } },
        ["Ą"] = { width = 3, advance = 4, y_offset = -3, rows = { 0x2, 0x5, 0x7, 0x1 } },
        [" "] = { advance = 2, rows = {} },
    },
}
```

```lua
local data = assert(fs.read_table("/sd/tiny.font"))
local font = assert(gfx.create_font(data))
gfx.set_font(font)
gfx.print(10, 10, "A Ą")
gfx.set_font()
```

Font selection follows command order and persists across `flip()` and `target()`. The selected font stays alive until replaced or reset. Lua collects unused font userdata after queued draws finish.

All temporary canvases reuse one dedicated 128 KiB SRAM pixel buffer. Selecting a target always clears its pixels, even when its dimensions match the previous target. Drawing color remains global. Sprites and the two fixed 320 × 180 presentation mailboxes live in PSRAM. Each flip copies the visible canvas pixels and fills the remaining mailbox pixels with black. All canvas sizes use the existing 4× DMA presentation path, with CPU fallback if DMA is unavailable. Saving to a sprite leaves the displayed image unchanged.

Drawing and clip changes are copied into a bounded FIFO command buffer and executed on core 0. Calls return after enqueueing; a full buffer waits for space. `gfx.target()`, `gfx.pget()` and both forms of `gfx.flip()` block until all preceding commands and their own operation have completed. Display scanout remains asynchronous. Colors are captured when a draw is enqueued. Text is copied into the buffer. Sprite loading stays on core 1; closing or collecting a sprite waits for queued drawing before releasing its pixels.
