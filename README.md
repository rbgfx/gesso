<h1 align="center">Gesso</h1>

<p align="center">Processing-style 2D drawing for Ruby, backed by Tessel and RBGL.</p>

<p align="center">
  <a href="https://rubygems.org/gems/gesso"><img src="https://badge.fury.io/rb/gesso.svg" alt="Gem Version"></a>
  <a href="https://rubygems.org/gems/gesso"><img src="https://img.shields.io/gem/dt/gesso?label=downloads" alt="Downloads"></a>
  <a href="https://www.ruby-lang.org/"><img src="https://img.shields.io/badge/ruby-%3E%3D3.1-CC342D?logo=ruby&amp;logoColor=white" alt="Ruby Version"></a>
  <a href="LICENSE.txt"><img src="https://img.shields.io/badge/license-MIT-750014.svg" alt="License"></a>
</p>

[Features](#features) · [Installation](#installation) · [Quick Start](#quick-start) · [Methods](#methods) · [Browser](#browser) · [CLI](#cli)

***

Gesso is a small creative-coding DSL for sketches that run in an RBGL window or render deterministic PNG frames without a window.

## Features

- Immediate-mode setup and draw callbacks.
- Lines, shapes, images, transforms, text, configurable stroke styles, and blend modes.
- RGB and HSB color modes with corner, center, and radius shape modes.
- Seeded random values and deterministic smooth noise.
- Optional rlsl shader backgrounds and Twiddle control panels.
- Interactive windows and headless frame rendering.

## Installation

Add Gesso to your Gemfile:

~~~ruby
gem "gesso"
~~~

Then run:

~~~sh
bundle install
~~~

Or install the released gem:

~~~sh
gem install gesso
~~~

### Requirements

- Ruby 3.1 or newer.
- A C toolchain is needed when Bundler builds Larb's native extension.

## Quick Start

~~~ruby
require "gesso"

sketch = Gesso.run(width: 320, height: 200) do
  setup { background 16, 24, 39 }

  draw do
    fill 240, 120, 80
    circle width / 2, height / 2, 30
  end
end

sketch.canvas.write("shot.png")
~~~

`color` converts channels in the current color mode to a value that `fill`, `stroke`, `background`, and `set` accept in any mode, and `lerp_color` mixes two of them. `arc` takes `:open`, `:chord` (default), or `:pie` as its last argument. `rect` and `square` take a corner radius as an optional last argument:

~~~ruby
Gesso.run(width: 320, height: 200) do
  zoom = 1.0
  mouse_wheel { |amount| zoom = constrain(zoom + amount * 0.1, 0.5, 2.0) }

  draw do
    background 16, 24, 39
    fill lerp_color("#f07850", "#50a0f0", frame_count % 60 / 60.0)
    arc width / 2, height / 2, 120 * zoom, 120 * zoom, 0, radians(270), :pie
    rect 10, 160, 80, 30, 8
  end
end
~~~

`linear_gradient` and `radial_gradient` return colors that change over the canvas, for `fill`, `stroke`, and `background`. A linear one goes from one point to another, and a radial one from a center to a radius. Both take two or more colors, which can be transparent:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background linear_gradient(0, 0, 0, 200, "#101840", "#a04070", "#ffb060")
    no_stroke
    fill radial_gradient(240, 60, 50, "#ffffff", "#fff0a080", "#ffd08000")
    circle 240, 60, 50
  end
end
~~~

The points move with `translate`, `rotate`, and `scale`, except in `background`. Text takes the first color. A background that stays the same is calculated once, and a new one for 640x480 pixels takes about 40 ms with YJIT.

Shapes have hard, stepped edges at first. Call `smooth` in `setup` for soft edges, and before `text_font` for soft letters. Drawing then takes several times as long, so a sketch with hundreds of shapes may need a smaller canvas or `no_smooth` for some of them:

~~~ruby
Gesso.run(width: 320, height: 200) do
  setup { smooth }

  draw do
    background "#101827"
    stroke_weight 3
    circle width / 2, height / 2, 60
    line 20, 180, 300, 150
  end
end
~~~

`stroke_dash 8, 4` draws dashes that are 8 pixels long with gaps of 4 pixels, and `stroke_dash` makes lines solid again. `rect` takes one radius for all corners, or four, from the top left clockwise:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background "#101827"
    no_fill
    stroke "#38bdf8"
    stroke_weight 2
    stroke_dash 8, 4
    rect 40, 60, 240, 100, 12
    stroke_dash
    rect 60, 36, 90, 24, 8, 8, 0, 0
  end
end
~~~

`offset:` moves the dashes along their path. `stroke_dash 8, 4, offset: -frame_count` lets them walk around a shape. With one dash and one gap that are as long as the path, a shape draws itself:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background "#101827"
    no_fill
    stroke "#38bdf8"
    stroke_weight 4
    around = 160 * Math::PI
    stroke_dash around, around, offset: around * (1 - frame_count % 120 / 119.0)
    circle 160, 100, 80
  end
end
~~~

`key_pressed?` tells whether a key is held, so a figure can move for as long as the key is down. Keys are symbols such as `:left`, `:space`, `:a`, and `:one`. `mouse_pressed?` does the same for the mouse, and `key` is the last key that was pressed or released:

~~~ruby
Gesso.run(width: 320, height: 200, runner: :window) do
  x = 160

  draw do
    background 16, 24, 39
    x -= 3 if key_pressed?(:left)
    x += 3 if key_pressed?(:right)
    circle x, 100, 20
  end
end
~~~

`bezier` draws a curve between two points. Inside `begin_shape` and `end_shape`, `bezier_vertex`, `quadratic_vertex`, and `curve_vertex` add curved sides:

~~~ruby
no_fill
stroke 255
bezier 40, 160, 100, 20, 220, 180, 280, 40

begin_shape
[[40, 40], [40, 40], [120, 120], [200, 60], [280, 160], [280, 160]].each { |x, y| curve_vertex x, y }
end_shape close: false
~~~

`bezier_point` returns the position on such a curve, from 0 at its start to 1 at its end, and `bezier_angle` the direction there. Move something along a path with them:

~~~ruby
path = [40, 160, 100, 20, 220, 180, 280, 40]

draw do
  background 24
  amount = frame_count % 120 / 120.0
  push
  translate(*bezier_point(*path, amount))
  rotate bezier_angle(*path, amount)
  triangle 10, 0, -6, -5, -6, 5
  pop
end
~~~

Vertices between `begin_contour` and `end_contour` surround a hole. A shape can have several holes, also with curved sides:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background 16, 24, 39
    fill "#f07850"
    begin_shape
    [[80, 30], [240, 30], [240, 170], [80, 170]].each { |x, y| vertex x, y }
    begin_contour
    [[100, 50], [150, 50], [150, 150], [100, 150]].each { |x, y| vertex x, y }
    end_contour
    begin_contour
    vertex 170, 100
    bezier_vertex 170, 40, 220, 40, 220, 100
    bezier_vertex 220, 160, 170, 160, 170, 100
    end_contour
    end_shape
  end
end
~~~

`create_graphics` returns a transparent layer with the same drawing methods as the sketch, and passes it to its block if there is one. Its pixels stay until you draw over them, so it suits drawings that are slow to build and trails that must not be cleared. `image` draws a layer, a picture from `load_image`, or an object with a `to_image` method, such as a chart of [Inkplot](https://github.com/rbgfx/inkplot). `image_mode :center` places the middle of an image at the position, so that it turns around its own center after `translate` and `rotate`. `tint` multiplies the colors of images, and a second value sets their opacity:

~~~ruby
Gesso.run(width: 320, height: 200) do
  badge = create_graphics(80, 80)
  badge.no_stroke
  badge.fill "#ffffff"
  badge.circle 40, 40, 36

  draw do
    background 16, 24, 39
    tint "#f07850"
    image badge, 40, 60
    tint 255, 128
    image badge, 200, 60
    no_tint
  end
end
~~~

A layer starts with default styles, and `background 0, 0` makes it transparent again. Its transform is not reset between frames. Call `reset_matrix` on the layer to reset it.

Four more numbers draw a part of a picture, such as one step of an animation from a sprite sheet. They are its left, top, width, and height in the picture:

~~~ruby
Gesso.run(width: 320, height: 200) do
  sheet = load_image("walk.png")

  draw do
    background 16, 24, 39
    step = frame_count / 8 % 4
    image sheet, 100, 60, 64, 64, step * 16, 0, 16, 16
  end
end
~~~

`clip` shows what its block draws only inside of a rectangle, for example for a split screen or a list that scrolls. It limits shapes, images, text, and `background`. Blocks inside each other show only the area that they share:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background 16, 24, 39
    clip 20, 20, 130, 160 do
      background "#f07850"
      circle 150, 100, 60
    end
    clip 170, 20, 130, 160 do
      background "#50a0f0"
      circle 170, 100, 60
    end
  end
end
~~~

The rectangle follows `translate` and `scale`. In a canvas that is turned by other than quarter turns, `clip` raises an `ArgumentError`.

The built-in font has the letters of European languages. `text_font` takes the path of a font file, or the name of an installed font, for example for Japanese text:

~~~ruby
setup do
  smooth
  text_font "Hiragino Sans", size: 24
end
~~~

With Glyphic 0.8.0 or newer, `text_font` takes several fonts, and each character comes from the first one that has it. `text_font ["Hiragino Sans", "Apple Color Emoji"], size: 24` draws Japanese text with color emoji.

`outline:` draws an edge around the letters, for example to keep a score readable on any background. It gets wider with the size of the text, unless you pass `outline_width:`:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background "#7ec850"
    text_size 32
    text "SCORE #{frame_count}", 10, 10, outline: "#1b3a0f"
  end
end
~~~

`text` takes a width as an optional last argument. It breaks the text into lines between the words, and `text_align` then aligns the lines inside this width, which starts at `x`:

~~~ruby
Gesso.run(width: 320, height: 200) do
  story = "Once upon a time, a small circle lived in the middle of a very large canvas."

  draw do
    background 16, 24, 39
    text_size 16
    text_align :center
    text story, 40, 20, 240
  end
end
~~~

With Glyphic 0.8.0 or newer, `vertical: true` writes Japanese and Chinese text in columns from top to bottom, which follow each other from right to left. The last argument is then the height of the columns:

~~~ruby
Gesso.run(width: 200, height: 360) do
  setup do
    smooth
    text_font "Hiragino Mincho ProN", size: 28
  end

  draw do
    background 250
    fill 30
    text_align :right
    text "古池や蛙飛びこむ水の音", 180, 20, 320, vertical: true
  end
end
~~~

`begin_shape` with a kind draws a part for every few vertices. The kinds are `:points`, `:lines`, `:triangles`, `:triangle_strip`, `:triangle_fan`, `:quads`, and `:quad_strip`. Each part takes the colors that are set at its last vertex:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background 16, 24, 39
    begin_shape :triangle_strip
    15.times do |index|
      fill 240, 120 + index * 9, 80
      vertex 20 + index * 20, index.even? ? 140 : 60
    end
    end_shape
  end
end
~~~

`random` takes one or two limits. It also takes an array, from which it picks a value, or a range, as in `random(1..6)`. `random_gaussian(mean, deviation)` returns numbers that are mostly close to the mean, for a natural spread such as a crowd or a spray of paint. `random_seed` repeats the same choices.

`blend_mode` chooses how shapes, images, layers, and text mix with what is below them. `:add` adds up the light, so overlapping translucent shapes glow. The other modes are `:subtract`, `:multiply`, `:screen`, `:lightest`, `:darkest`, `:difference`, and the normal `:blend`. `:remove` makes the pixels below transparent instead, for example to cut a view into a layer of fog. The mode stays until you change it, and `background` ignores it:

~~~ruby
Gesso.run(width: 320, height: 200) do
  no_stroke

  draw do
    background 16, 24, 39
    blend_mode :add
    40.times do |index|
      angle = index * 0.4 + frame_count / 20.0
      fill 255, 110, 40, 30
      circle width / 2 + Math.cos(angle) * index * 2, height / 2 + Math.sin(angle) * index * 2, 16
    end
    blend_mode :blend
    fill 255
    text "GLOW", 10, 10
  end
end
~~~

On the transparent parts of a layer every mode draws the color unchanged.

`pixels` holds the whole canvas as numbers from 0 to 255: red, green, blue, and alpha of the first pixel, then of the next one in the row, as in p5.js. `load_pixels` reads the canvas, and `update_pixels` writes the numbers back. This is faster than calling `get` or `set` for every pixel. Layers have these methods too:

~~~ruby
Gesso.run(width: 160, height: 120) do
  draw do
    load_pixels
    index = 0
    height.times do |y|
      width.times do |x|
        level = noise(x / 20.0, y / 20.0, frame_count / 30.0) * 255
        pixels[index] = level
        pixels[index + 1] = level / 2
        pixels[index + 2] = 80
        pixels[index + 3] = 255
        index += 4
      end
    end
    update_pixels
  end
end
~~~

`full_screen` covers the screen with the window, and `full_screen false` restores it. The sketch keeps its size and proportions: it is scaled to fit and centered on black. `no_cursor` hides the mouse cursor over the window, and `cursor` shows it again. `gesso render` and the browser ignore these settings. They need an rbgl version newer than 1.0.2, and on macOS a metaco version newer than 0.3.0:

~~~ruby
Gesso.run(width: 320, height: 200, runner: :window) do
  full = true
  full_screen
  no_cursor
  key_pressed { full_screen(full = !full) if key == :f }

  draw do
    background 16, 24, 39
    circle mouse_x, mouse_y, 12
  end
end
~~~

`gui` draws a panel with the optional [Twiddle](https://github.com/rbgfx/twiddle) gem. Clicks, drags, and wheel steps on the panel do not reach the mouse handlers and `mouse_pressed?` of the sketch, and neither do keys while a text field of the panel has the focus:

~~~ruby
Gesso.run(width: 480, height: 320, runner: :window) do
  radius = 20
  dots = []
  mouse_pressed { dots << [mouse_x, mouse_y] }
  gui { |ui| ui.window("Brush") { radius = ui.slider("radius", radius, 5..60) } }

  draw do
    background 16, 24, 39
    dots.each { |x, y| circle x, y, radius }
  end
end
~~~

With a twiddle version newer than 0.2.0, Command or Control with C, X, V, and A works in the text fields of the panel. On macOS, an rbgl version newer than 1.0.2 and a metaco version newer than 0.4.0 share the text with other programs. Otherwise it stays inside the panel.

`mouse_button` is the button of the last press or release on the sketch: `:left`, `:middle`, or `:right`. Here the right button removes dots:

~~~ruby
Gesso.run(width: 320, height: 200, runner: :window) do
  dots = []
  mouse_pressed do
    if mouse_button == :right
      dots.reject! { |x, y| dist(x, y, mouse_x, mouse_y) < 12 }
    else
      dots << [mouse_x, mouse_y]
    end
  end

  draw do
    background 16, 24, 39
    dots.each { |x, y| circle x, y, 12 }
  end
end
~~~

With rbgl 1.0.2 and older, `mouse_button` is the number that the system uses for the button.

Call `no_loop` when a sketch draws a still picture. The window stays open, and `redraw` draws one more frame, for example from a `mouse_pressed` handler. `no_loop false` continues the animation. While nothing changes, the window sleeps until the next event, if the rbgl version is newer than 1.0.2 and, on macOS, the metaco version is newer than 0.3.0. This game pauses with P and shows its name in the title bar:

~~~ruby
Gesso.run(width: 320, height: 200, runner: :window) do
  paused = false
  title "Bouncer"
  key_pressed { no_loop(paused = !paused) if key == :p }

  draw do
    background 16, 24, 39
    circle width / 2 + Math.sin(millis / 200.0) * 100, height / 2, 20
    text_size 16
    text_align :right
    text "FRAME #{frame_count}", width - 10, 10
  end
end
~~~

As in Processing, the transform is reset at the start of every frame, so call `translate`, `rotate`, and `scale` in `draw`. Fill, stroke, and mode settings are kept.

`filter` changes everything that is drawn so far. It needs the optional [Retouch](https://github.com/rbgfx/retouch) gem and takes the operations of Retouch that keep the size, such as `:blur`, `:grayscale`, `:invert`, `:pixelate`, and `:tint`. Inside of `clip`, it changes only that rectangle. This sketch draws a glow behind sharp circles:

~~~ruby
Gesso.run(width: 320, height: 200) do
  draw do
    background 16, 24, 39
    no_stroke
    fill 240, 120, 80
    5.times { |i| circle 40 + i * 60, 100, 18 }
    filter :blur, 8
    5.times { |i| circle 40 + i * 60, 100, 12 }
  end
end
~~~

Install the optional [Flipbook](https://github.com/rbgfx/flipbook) gem to record the next frames as an animated GIF:

~~~ruby
Gesso.run(width: 320, height: 200) do
  save_gif("sketch.gif", frames: 120, fps: 30)
  draw do
    background 16, 24, 39
    fill 240, 120, 80
    circle width / 2 + Math.sin(millis / 200.0) * 40, height / 2, 30
  end
end
~~~

`save_gif` also works while a sketch runs, for example from a `key_pressed` handler. It raises an error while a recording is active, so check that `gif_frames_remaining` is `nil` first: a key that is held down can call the handler repeatedly.

For a top-level sketch file, load the automatic DSL:

~~~ruby
require "gesso/auto"

size 320, 200
draw do
  background "#101827"
  fill "#f07850"
  circle 160, 100, 30
end
~~~

Such a file only describes the sketch. Start it with `gesso run sketch.rb`, not with `ruby sketch.rb`.

The drawing methods belong to the top level of the file. Include `Gesso::Auto` to call them in your own classes, and use the constants of Ruby's `Math`. Its functions, such as `sin` and `cos`, need no `Math.` in a sketch:

~~~ruby
require "gesso/auto"

class Star
  include Gesso::Auto

  def show(x, y)
    begin_shape
    10.times do |index|
      angle = index * Math::PI / 5
      radius = index.even? ? 60 : 25
      vertex x + cos(angle) * radius, y + sin(angle) * radius
    end
    end_shape
  end
end

size 320, 200
star = Star.new
draw do
  background 16, 24, 39
  star.show width / 2, height / 2
end
~~~

### Letters as shapes

`text_contours` returns the outlines of the letters in place of drawing them, so a sketch can bend them or put
something along them. With `spacing:`, the points are about that many pixels apart:

~~~ruby
require "gesso"

Gesso.run(width: 420, height: 160) do
  text_font "Georgia", size: 110
  letters = text_contours("Ruby", 30, 20, spacing: 4)

  draw do
    background "#0f172a"
    no_stroke
    fill "#f472b6"
    begin_shape
    letters.each do |points|
      begin_contour
      points.each { |x, y| vertex x, y + sin(x / 25.0 + frame_count / 10.0) * 10 }
      end_contour
    end
    end_shape
  end
end
~~~

It needs [Glyphic](https://github.com/rbgfx/glyphic) 0.8.0. Color emoji have no outlines.

### SVG files

An SVG file stays sharp in any size, for example for a print or a pen plotter. `record_svg`
notes the shapes that follow, and `save` writes them:

~~~ruby
require "gesso"

sketch = Gesso::Sketch.new(width: 400, height: 400, seed: 7)
sketch.instance_eval do
  record_svg
  background "#fffbeb"
  no_fill
  40.times { |index| rect 40 + index * 4, 40 + index * 4, 160, 160, random(80) }
  save "squares.svg"
end
~~~

`gesso render sketch.rb -o sketch.svg` does this for a sketch without `record_svg`. Letters become
outlines, so the file needs no font. This needs [Glyphic](https://github.com/rbgfx/glyphic) 0.8.0, and texts with
color emoji are pictures. `filter`, `set`, `update_pixels`,
`shader_background`, and the blend modes `:add`, `:subtract`, and `:remove` change pixels, so everything
drawn up to there becomes one picture. The panel of `gui` is left out.

## Methods

| Purpose | Methods |
| --- | --- |
| Sketch | `size`, `title`, `setup`, `draw`, `gui`, `frame_rate`, `frame_count`, `millis`, `no_loop`, `redraw`, `full_screen`, `cursor`, `no_cursor`, `width`, `height` |
| Input | `mouse_x`, `mouse_y`, `pmouse_x`, `pmouse_y`, `mouse_pressed?`, `mouse_button`, `key`, `key_pressed?`, and the handlers `mouse_pressed`, `mouse_released`, `mouse_moved`, `mouse_dragged`, `mouse_wheel`, `key_pressed`, `key_released` |
| Shapes | `point`, `line`, `rect`, `square`, `circle`, `ellipse`, `triangle`, `quad`, `arc`, `bezier`, `bezier_point`, `bezier_angle`, `begin_shape`, `vertex`, `bezier_vertex`, `quadratic_vertex`, `curve_vertex`, `begin_contour`, `end_contour`, `end_shape` |
| Style | `background`, `fill`, `no_fill`, `stroke`, `no_stroke`, `stroke_weight`, `stroke_cap`, `stroke_join`, `stroke_dash`, `rect_mode`, `ellipse_mode`, `color_mode`, `color`, `lerp_color`, `linear_gradient`, `radial_gradient`, `blend_mode`, `clip`, `smooth`, `no_smooth` |
| Text | `text`, `text_size`, `text_align`, `text_leading`, `text_width`, `text_ascent`, `text_descent`, `text_font`, `text_contours` |
| Images | `load_image`, `image`, `image_mode`, `tint`, `no_tint`, `create_graphics`, `filter`, `get`, `set`, `load_pixels`, `pixels`, `update_pixels`, `save`, `record_svg`, `save_gif`, `gif_frames_remaining`, `shader_background` |
| Transforms | `translate`, `rotate`, `scale`, `shear_x`, `shear_y`, `apply_matrix`, `push`, `pop`, `reset_matrix` |
| Numbers | `random`, `random_gaussian`, `random_seed`, `noise`, `noise_seed`, `noise_detail`, `map`, `lerp`, `constrain`, `dist`, `degrees`, `radians` |

Some of them differ from Processing:

- `circle` takes the center and a radius, not a diameter.
- `ellipse` takes the top-left corner of its bounding box. `ellipse_mode :center` selects the center.
- `noise` has one octave until `noise_detail 4` adds finer ones, and its values always stay between 0 and 1.
- `push` and `pop` save only the transform, not the styles. `push do ... end` calls `pop` after the block.
- `background` replaces the canvas, also with an opacity below 255. To fade the previous frame, draw a `rect` over the canvas with `no_stroke` and `fill 0, 25`.
- `text` places the top of the first line at `y`. `text_align :left, :baseline` places the baseline there.

## CLI

~~~sh
gesso run examples/bubbles.rb
gesso render examples/bubbles.rb --frames 120 -o bubbles.gif
gesso render examples/bubbles.rb --frames 120 -o last.png
gesso render examples/bubbles.rb --frames 120 -o last.svg
gesso render examples/bubbles.rb --frames 3 -o frames
~~~

The file describes its sketch at its top level or with `Gesso.run`. `render` draws without a window. The name after `-o` selects what it writes: an animation for `.gif` and `.apng`, which need the [Flipbook](https://github.com/rbgfx/flipbook) gem, the last frame for `.png`, `.jpg`, and `.svg`, or a folder of PNG frames. `--fps 25` sets the speed of an animation. `-o -` writes the last frame to the standard output as a PNG, for example for `| termvas view -`, which shows it in the terminal.

`gesso run examples/bubbles.rb --backend terminal` runs the sketch in the terminal instead of a window, also over SSH and with the mouse. It needs the [Termvas](https://github.com/rbgfx/termvas) gem and [RBGL](https://github.com/rbgfx/rbgl) 1.5.0 or newer. Ctrl-C ends it.

Use <code>--backend file</code> for a headless window run. The
<code>examples/gui_sketch.rb</code> example shows the optional Twiddle panel.

## Browser

Add the Webvas gem to the application bundle to run a sketch in a browser worker. The Webvas playground build includes Gesso and its graphics dependencies.

~~~ruby
require "gesso"

Gesso.run(width: 480, height: 320, runner: :web) do
  background "#171a18"
  draw do
    background "#171a18"
    fill "#d38a62"
    circle 240, 160, 48
  end
end
~~~

## Development

~~~sh
bundle install
bundle exec rake verify
~~~

## Contributing

Bug reports and pull requests are welcome at [rbgfx/gesso](https://github.com/rbgfx/gesso).

## License

[MIT](LICENSE.txt)
