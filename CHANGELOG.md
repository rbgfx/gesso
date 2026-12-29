# Changelog

## [0.10.1] - 2026-12-30

- Print errors of the command also with `RUBYOPT=-W0`, which turns warnings off.
- Take one number as a gray also in `color_mode :hsb`. `background 100` was green there, because the number was the hue and the saturation too.
- Leave the gaps of a dashed line empty where a corner of the shape is there twice. A dot stood there.
- Accept the name of a backend as a string in `Gesso::Runner::Window.run`. `"file"` got a frame count for a file and then an error.

## [0.10.0] - 2026-12-28

- Move dashes along their path with `stroke_dash 8, 4, offset: frame_count`, for dashes that walk around a shape or lines that draw themselves.
- Stop an `arc` after one turn. An angle that grows with the time, such as `frame_count * 0.1`, made each frame slower than the one before, and left a gap in the circle.
- Print the version with `gesso -v`, and the help with `gesso help`, as the other commands of rbgfx do.
- Draw objects with a `to_image` method, such as charts of Inkplot and pipelines of Retouch, with `image` and `background`. `Sketch#to_image` lets other gems, such as Lookalike and Retouch, take a sketch.
- Explain `vertex` without `begin_shape`, the name of a file in place of a picture in `image`, missing values of a `filter`, and `save` with a GIF.
- Get the outlines of letters with `text_contours`, to bend them or to draw along them. It needs Glyphic 0.8.0.
- Write SVG files, which stay sharp in any size, with `record_svg` and `save "sketch.svg"`, or with `gesso render sketch.rb -o sketch.svg`.
- Keep the marks of high letters, such as the ring of `Å`, in text that is centered, wrapped, or outlined.
- Draw Japanese and Chinese text in columns with `text "...", x, y, vertical: true`. It needs Glyphic 0.8.0.
- Write an APNG with `gesso render … -o sketch.apng` in several processes, which takes about a quarter less time. It needs Flipbook 0.11.0.
- Draw text of loaded fonts in its real size. Fonts whose lines are taller than their letters, such as Menlo or Noto Sans, came out smaller than `size:` and with missing strokes, and `text_size` stretched the pixels. Such text gets wider than before.
- Take several fonts in `text_font`, for example to draw color emoji. It needs Glyphic 0.8.0.
- Name the command that lists fonts for the missing characters in the warning about them. It needs Glyphic 0.8.0.
- Explain an output that cannot be written without a list of the methods that were running.
- Draw lines, curves, and images that go on far outside of the canvas without a wait. A line to a point ten million pixels away took more than a second, and an image stretched to 20,000 by 20,000 pixels needed 12 GB of memory.
- Draw dashed and dotted lines with `stroke_dash 8, 4`. The dashes go on around corners and along curves.
- Draw a part of an image, such as one picture of a sprite sheet, with `image sheet, x, y, 32, 32, 16, 0, 16, 16`.
- Round single corners of a rectangle with `rect x, y, 80, 30, 12, 12, 0, 0`, for example for tabs.
- Stretch an image over the canvas with `background photo`, and name colors with symbols, as in `fill :red`. Both raised an error about Float.
- Run a sketch in the terminal with `gesso run sketch.rb --backend terminal`, for example over SSH. It needs RBGL 1.5.0 or newer.
- Write a PNG to the standard output with `gesso render … -o -`, for example for `| termvas view -`, which shows it in the terminal.
- Point to `-o` in `gesso render sketch.rb sketch.gif`. The name was ignored.
- Draw an edge around letters with `text "SCORE", 10, 10, outline: "#000"`, which keeps them readable on any background.
- Draw sketches that a file describes with `Gesso.run` in `gesso render` and `gesso run`. The command wrote empty pictures of 640x480 pixels without an error.
- Call `sin`, `cos`, `atan2`, `sqrt`, and the other functions of `Math` without `Math.` in a sketch.
- Let `push` take a block, and go back to the old transform after it. The block was ignored, and nothing in it appeared. `create_graphics` passes its layer to a block, too.
- Set the distance between the lines of a text with `text_leading`. Gesso now needs Glyphic 0.7.0 or newer.
- Describe the whole public API in the RBS signatures. `Gesso.run`, `circle`, `fill`, and others were missing.

## [0.9.0] - 2026-12-26

- Choose an installed font by its name, as in `text_font "Hiragino Sans"`, with Glyphic 0.7.0 or newer, and warn once about characters that the font does not have. Japanese text without a font became `???` silently.
- Fill shapes, lines, and the background with `linear_gradient` and `radial_gradient`, for example for a sky or a glow.
- Write an animation with `gesso render sketch.rb --frames 60 -o sketch.gif` or `.apng`, and the last frame with `-o sketch.png`. Until now, these made folders with such names.
- Move things along a curve with `bezier_point` and `bezier_angle`, which return a position on the curve and the direction there.
- Add `text_ascent` and `text_descent`, the height of text above and below its baseline, for example to draw a box around it.
- Draw `shader_background` with a simple shader in about half the time.
- Keep scaled and tinted images between draws. A frame that draws one tinted sprite 60 times takes about an eighth of the time with YJIT.
- Draw turned, flipped, and enlarged images in 10 to 40% less time.
- Enlarge the pixels of an image evenly after `rotate` by a quarter turn. With `scale 1.5`, some rows were too wide.
- Draw large translucent shapes faster. Over a photo, they take less than half the time. With a `blend_mode` such as `:add`, they take a fifth to a third of it.
- Add `noise_detail`, which adds finer noise for terrain and clouds, `quadratic_vertex` for curved sides with one control point, and `apply_matrix`.
- Draw a part for every few vertices with `begin_shape :triangle_strip` and six other kinds. Each part can have its own color.
- Make parts of a layer transparent again with `blend_mode :remove`.
- Name the valid values when an option has an unknown one.
- Require rbgl 1.0.1 or newer. Windows did not open with 1.0.0.
- Require tessel 0.3.0 or newer.
- Draw shapes in the `smooth` mode in 10 to 25% less time. The result is the same.
- End without a list of running methods when Ctrl-C stops the command.

## [0.8.0] - 2026-12-26

- Add `filter`, which blurs, tints, or otherwise changes what is drawn so far, with the optional Retouch gem.
- Run `gesso render` and `gesso run` with YJIT on Ruby 3.3 or newer. Rendering 30 frames of `examples/bubbles.rb` takes about 40% less time.

## [0.7.0] - 2026-12-25

- Turn photos upright in `load_image`, as browsers do. Photos from a phone lay on their side. Reading JPEG files needs Tessel 0.5 or newer.

## [0.6.0] - 2026-12-25

- Show what a block draws only inside of a rectangle with `clip(x, y, width, height) { ... }`, for example for a split screen.

## [0.5.0] - 2026-12-25

- Add `smooth`, which gives shapes and lines soft edges instead of steps, and `no_smooth`. Fonts that `text_font` loads after `smooth` get soft edges too. Sketches without `smooth` look the same.
- Break long text into lines with an optional width, as in `text story, 40, 20, 240`.
- Pick a value from an array or a range with `random`, as in `random(%w[#f07850 #50a0f0])` and `random(1..6)`. Both raised an error.
- Align every line of a text with line breaks after `text_align :center` or `:right`. Only the longest line was in the right place, so sketches with such text look different.
- Show the line of the sketch that failed first when `gesso run` or `gesso render` stops with an error.
- Suggest the right name after a typo in a top-level sketch, also for names from p5.js such as `noStroke` and `mouseX`.
- Draw opaque rectangles that are not rotated about five times faster, so grids such as a game of life or an image mosaic run smoothly. Outlines count as long as the stroke weight is 1.
- Print the version with `gesso --version`.
- Add `image_mode :center`, which turns an image around its own center, `random_gaussian`, `shear_x`, and `shear_y`.

## [0.4.0] - 2026-12-25

- Add `blend_mode` to mix shapes, images, layers, and text with the canvas: `:add` for glowing light, and `:subtract`, `:multiply`, `:screen`, `:lightest`, `:darkest`, and `:difference`.
- Add `begin_contour` and `end_contour` to cut holes into shapes.
- Vary `noise` in sketches without a seed. It returned the same number for every position unless the sketch called `noise_seed` or passed a small `seed`. Pictures of seeds from 4,294,967,296 on change.
- Fill shapes that share an edge without gaps or doubled pixels in every direction of the edge, as in the slices of a pie.

## [0.3.0] - 2026-12-24

- Add `full_screen`, `cursor`, and `no_cursor`.
- Stop clicks, drags, wheel steps, and typing on a `gui` panel from also reaching the sketch.
- Add `load_pixels`, `pixels`, and `update_pixels` to read and change every pixel, as in p5.js.
- Add `create_graphics` to draw on an offscreen layer that `image` accepts.
- Add `tint` and `no_tint` to color and fade images.
- Add `title` to name the window.
- Add `no_loop` and `redraw` for sketches that draw a still picture. `no_loop false` continues the animation. While nothing changes, the window sleeps until the next event instead of using the CPU.
- Accept keyword arguments in top-level sketches, as in `end_shape close: false` and `save_gif "a.gif", frames: 30`.
- Finish `save_gif` recordings in `gesso render`, add `gesso --help`, and explain wrong arguments in one line.
- Add `bezier`, `bezier_vertex`, and `curve_vertex`.
- Round the corners of `rect` and `square` with an optional last argument.
- Fill translucent shapes about four times faster on areas of few colors, including a `rect` that fades the whole canvas.
- Fill polygons, rounded rectangles, and transformed shapes faster.
- Add `color` and `lerp_color` to build colors that `fill`, `stroke`, `background`, and `set` accept in any color mode.
- Add the `:open`, `:chord`, and `:pie` arc modes, and draw arcs whose angles are integers.
- Copy and paste between the text fields of a `gui` panel and other programs, with a twiddle version newer than 0.2.0 and an rbgl version newer than 1.0.2 on macOS.
- Add `mouse_button`, which is `:left`, `:middle`, or `:right` with an rbgl version newer than 1.0.2.
- Add `key_pressed?` to check whether a key is held while drawing.
- Add the `mouse_wheel` handler, and stop wheel steps on X11 from counting as mouse presses.
- Draw thick strokes, `noise`, and `shader_background` several times faster.
- Draw outlines in about a third less time, and text with a `text_size` or `text_align` that repeats between frames in about 60% less time.
- Reset the transform at the start of every frame, as Processing does. Move `translate`, `rotate`, and `scale` calls from `setup` to `draw`, and keep movement in a variable instead of adding it up with `translate`.
- Apply the current transform to `image` and `text`. Remove offsets that you added to their positions to follow the transform.
- Report the mouse position of the previous frame from `pmouse_x` and `pmouse_y` while drawing, and update the position on presses and releases.
- Fill polygons without gaps along shared edges and slanted sides.
- Keep the outline of large ellipses on the edge of the fill.
- Keep running after the window is resized by scaling the frame to fit the window.
- Accept colors whose red channel is 35, which previously raised an error.
- Stop `fill`, `stroke`, and `background` from removing the alpha value from a color array passed by the caller.
- Accept an alpha value after a hexadecimal color, as in `fill "#ff0000", 128`.
- Return the lower bound from `random` when the range is empty instead of raising.
- Blend translucent strokes with the canvas once per pixel instead of replacing pixels or stacking up along the line.

## [0.2.2] - 2026-09-26

- Preserve existing GIF recordings when a sketch fails.
- Reject non-finite frame rates and color ranges.

## [0.2.1] - 2026-09-25

- Prevent Bundler from selecting unsupported major versions of runtime dependencies.

## [0.2.0] - 2026-09-25

- Run sketches in the browser with Webvas.
- Record headless and window sketch frames as GIF with the optional Flipbook gem.

## [0.1.0] - 2026-09-23

- Initial release.
