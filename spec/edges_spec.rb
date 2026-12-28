# frozen_string_literal: true

require "tmpdir"
require "flipbook"
require "rbgl"

# What happens at the edges of the canvas, at the ends of value ranges, and before and after drawing.
RSpec.describe "Edges" do
  def sketch(width = 40, height = 30, &block)
    Gesso::Sketch.new(width: width, height: height, seed: 1).tap { |new| new.instance_eval(&block) if block }
  end

  def colors(sketch) = sketch.canvas.bytes.unpack("N*")

  # The columns and rows of the pixels that are not transparent.
  def ink(sketch) = colors(sketch).each_index.select { |index| colors(sketch)[index] & 255 != 0 }.map { |index| index.divmod(sketch.width).reverse }

  def pattern(width, height)
    Tessel::Image.from_rgba(width, height, Random.new(9).bytes(width * height * 4).unpack("N*").map { |pixel| pixel | 255 }.pack("N*"))
  end

  let(:picture) { pattern(7, 5) }

  it "shows the part of a larger canvas that lies in a smaller one" do
    random = Random.new(6)
    picture = self.picture
    draws = {
      ellipse: ->(s, x, y) { s.ellipse(x, y, 23.47, 17.31) }, lines: ->(s, x, y) { s.line(x, y, x + 21.3, y + 14.2) }, rect: ->(s, x, y) { s.rect(x, y, 19.7, 13.1) },
      polygon: ->(s, x, y) { s.quad(x, y, x + 25.2, y + 3.1, x + 14.4, y + 18.3, x + 4.8, y + 11.6) }, round: ->(s, x, y) { s.rect(x, y, 19.7, 16.1, 5) },
      image: ->(s, x, y) { s.image(picture, x.round, y.round, 21, 15) },
      turned: ->(s, x, y) { s.push { s.apply_matrix(2.1, 0.7, -0.9, 1.8, x, y); s.image(picture, 0, 0) } }
    }
    styles = {
      opaque: ->(s, _, _) { s.fill(200, 100, 50); s.stroke(10, 60, 90); s.stroke_weight(3) }, clear: ->(s, _, _) { s.fill(200, 100, 50, 99); s.stroke(10, 60, 90, 120) },
      mode: ->(s, _, _) { s.blend_mode(:difference); s.fill(200, 100, 50, 199); s.stroke(10, 60, 90, 120); s.stroke_weight(4) },
      gradient: ->(s, x, y) { s.fill(s.linear_gradient(x, y, x + 9, y + 20, "#f00", "#00ff0080")); s.stroke(s.radial_gradient(x, y, 30, "#0f0", "#fff")) }
    }
    places = [[-9.3, -8.2], [28.1, 21.6], [-7.7, 20.9], [27.4, -6.6], [-60.2, 4.4], [4.3, -50.1], [70.6, 5.2], [6.1, 60.3], [9.2, 7.7]] + Array.new(4) { [random.rand(-15.0..35.0), random.rand(-12.0..25.0)] }
    # Rounding depends on the sign, so no corner lies on the half of a pixel.
    places = places.map { |place| place.map { |value| value + 0.0137 } }
    [false, true].product(draws.to_a, styles.to_a, places).each do |smooth, (name, draw), (style, paint), (x, y)|
      small, large = [[40, 30, 0], [160, 140, 50]].map do |width, height, by|
        sketch(width, height) do
          background "#345"
          smooth(smooth)
          paint.call(self, x + by, y + by)
          draw.call(self, x + by, y + by)
        end.canvas
      end
      one, other = [small.bytes, large.crop(50, 50, 40, 30).bytes].map(&:bytes)
      far = one.zip(other).map { |a, b| (a - b).abs }.max
      # Sums of parts of a pixel can round to the other side.
      expect(far).to be <= (smooth || style == :gradient ? 1 : 0), "#{smooth} #{name} #{style} #{x} #{y}: #{far}"
    end
  end

  it "mixes a shape with each pixel below it alone" do
    below = ["#ff0000", "#10a020", "#3344ff80", "#00000000", "#ffffff"].map { |color| Tessel::Color.pack(color).unpack1("N") }
    board = Array.new(40 * 30) { |index| below[(index * 7 + index / 40) % 5] }
    %i[blend add subtract multiply screen lightest darkest difference remove].product([false, true]).each do |mode, smooth|
      draw = lambda do |pixels|
        sketch do
          background Tessel::Image.from_rgba(40, 30, pixels.pack("N*"))
          blend_mode mode
          smooth smooth
          fill 200, 90, 30, 170
          stroke 20, 200, 90, 140
          stroke_weight 3
          triangle 4, 3, 37, 10, 14, 27
        end
      end
      alone = below.to_h { |color| [color, colors(draw.call([color] * 1200))] }
      expect(colors(draw.call(board))).to eq(board.each_with_index.map { |color, index| alone[color][index] }), "#{mode} #{smooth}"
    end
  end

  it "rounds what a blend mode calculates to the nearest level" do
    exact = {
      add: ->(b, a, o) { [b + (a * o).quo(255).round, 255].min }, subtract: ->(b, a, o) { [b - (a * o).quo(255).round, 0].max },
      multiply: ->(b, a, o) { b - (b * (255 - a) * o).quo(65_025).round }, screen: ->(b, a, o) { b + ((255 - b) * a * o).quo(65_025).round },
      lightest: ->(b, a, o) { b + ([a - b, 0].max * o).quo(255).round }, darkest: ->(b, a, o) { b - ([b - a, 0].max * o).quo(255).round },
      difference: ->(b, a, o) { ((a - b).abs * o + b * (255 - o)).quo(255).round }
    }
    levels = (0..255).flat_map { |level| [level, 255 - level, level * 7 % 256, 255] } * 4
    exact.each do |mode, formula|
      [[0, 127, 255], [1, 128, 254], [77, 200, 33]].product([1, 127, 128, 200, 255]).each do |color, opacity|
        # Small shapes and large ones take different ways.
        [[16, 1], [256, 4]].each do |width, height|
          drawn = sketch(256, 4) do
            background Tessel::Image.from_rgba(256, 4, levels.pack("C*"))
            no_stroke
            blend_mode mode
            fill(*color, opacity)
            rect 0, 0, width, height
          end
          wanted = levels.each_slice(4).first(width * height).flat_map { |(*below, _)| [*below.zip(color).map { |b, a| formula.call(b, a, opacity) }, 255] }
          expect(drawn.canvas.bytes.bytes.first(width * height * 4)).to eq(wanted), "#{mode} #{color} #{opacity} #{width}"
        end
      end
    end
    levels = (0..255).flat_map { |level| [9, 8, 7, level] }
    [1, 100, 127, 200].each do |opacity|
      removed = sketch(256, 1) { background Tessel::Image.from_rgba(256, 1, levels.pack("C*")); no_stroke; blend_mode :remove; fill 0, opacity; rect 0, 0, 256, 1 }
      expect(colors(removed).map { |pixel| pixel & 255 }).to eq((0..255).map { |level| (level * (255 - opacity)).quo(255).round })
    end
  end

  it "covers each pixel once and paints soft edges in the color of the shape" do
    lines = lambda do |color|
      sketch { smooth; no_fill; stroke(*color); stroke_weight 5; begin_shape; [[4, 4], [35, 25], [35, 4], [4, 25], [20, 2]].each { |x, y| vertex(x, y) }; end_shape }
    end
    expect(colors(lines.call([10, 20, 30, 100])).map { |pixel| pixel & 255 }.max).to eq(100)
    # A gradient of one color is that color.
    [["#c86432", 0], ["#c8643280", 1]].each do |color, difference|
      plain, graded = [false, true].map do |gradient|
        sketch { smooth; fill(gradient ? linear_gradient(0, 0, 9, 9, color, color) : color); no_stroke; triangle 4.3, 3.1, 37.2, 10.8, 14.6, 27.4 }.canvas.bytes.bytes
      end
      expect(plain.zip(graded).map { |one, other| (one - other).abs }.max).to be <= difference
    end
    expect(lines.call(Gesso::Sketch.new.linear_gradient(0, 0, 9, 9, "#0a141e", "#0a141e").then { |paint| [paint] }).canvas.bytes).to eq(lines.call([10, 20, 30]).canvas.bytes)
  end

  it "draws rectangles with any stroke like other shapes with four corners" do
    settings = [->(_) {}, ->(s) { s.stroke_weight 1.5 }, ->(s) { s.stroke_weight 2 }, ->(s) { s.stroke_weight 3 }, ->(s) { s.stroke_dash 3, 2 }, ->(s) { s.stroke_cap :square }, ->(s) { s.stroke_weight 0 }, ->(s) { s.no_stroke }]
    settings.product([[4, 5, 20, 12], [4.4, 5.6, 0.3, 9], [10, 9, -5, -4]]).each_with_index do |(setting, (x, y, width, height)), index|
      rect, quad = [->(s) { s.rect(x, y, width, height) }, ->(s) { s.quad(x, y, x + width, y, x + width, y + height, x, y + height) }].map { |draw| sketch { fill 9, 99, 199; setting.call(self); draw.call(self) }.canvas.bytes }
      expect(rect).to eq(quad), index.to_s
    end
    thin, one = [0, 1].map { |weight| sketch { smooth; stroke_weight weight; line 3.2, 4.1, 30.5, 20.3 }.canvas.bytes }
    expect(thin).to eq(one)
  end

  it "takes radii up to half of the shorter side, and keeps the sides straight" do
    { [10, 24] => 5, [24, 10] => 5, [20, 20] => 10 }.each do |(width, height), radius|
      large, exact = [99, radius].map { |value| sketch { smooth; no_stroke; rect 4, 3, width, height, value }.canvas.bytes }
      expect(large).to eq(exact)
    end
    drawn = sketch(70, 60) { smooth; no_stroke; rect 5, 5, 60, 50, 16 }
    rows = colors(drawn).map { |pixel| pixel & 255 }.each_slice(70).to_a
    expect([rows[5], rows[54]].map { |row| row[21...49].uniq } + [5, 64].map { |x| rows[21...39].map { |row| row[x] }.uniq }).to eq([[255]] * 4)
    expect(rows.flatten.sum / 255.0).to be_within(6).of(60 * 50 - (4 - Math::PI) * 16**2)
  end

  it "draws circles by their radius and small ones too" do
    modes = { corner: [20, 15], center: [20, 15], radius: [20, 15] }.map { |mode, (x, y)| sketch { ellipse_mode mode; circle x, y, 8 }.canvas.bytes }
    expect(modes.uniq.length).to eq(1)
    expect(ink(sketch { no_stroke; ellipse 5, 5, 2, 2 })).not_to be_empty
    expect(ink(sketch { ellipse 5, 5, 0, 4; ellipse 5, 5, 4, -1; circle 9, 9, 0 })).to eq([])
  end

  it "begins with black lines, white areas, and a mouse that has not moved" do
    fresh = sketch
    expect([fresh.mouse_x, fresh.mouse_y, fresh.pmouse_x, fresh.pmouse_y, fresh.frame_count]).to eq([0] * 5)
    expect([fresh.mouse_pressed?, fresh.key_pressed?, fresh.key, fresh.mouse_button, fresh.frame_rate, fresh.title]).to eq([false, false, nil, nil, 60.0, "gesso"])
    before = nil
    fresh.draw { before = [fresh.pmouse_x, fresh.pmouse_y] }
    fresh.handle(type: :mouse_move, x: 5, y: 6)
    fresh.frame
    expect(before).to eq([0, 0])
    expect(fresh.tap { |s| s.size("20", 10.7) }.then { |s| [s.width, s.height] }).to eq([20, 10])
    [[0, 5], [5, 0]].each { |size| expect { fresh.size(*size) }.to raise_error(ArgumentError, "size must be positive") }
  end

  it "keeps the position of the mouse at events without one, and counts other buttons" do
    s = sketch
    log = []
    s.mouse_pressed { log << [s.mouse_x, s.mouse_y, s.mouse_button] }
    s.mouse_moved { log << :moved }
    s.mouse_dragged { log << :dragged }
    s.handle(type: "mouse_move", x: 3, y: 4)
    s.handle(type: :mouse_press, button: 1)
    s.handle(type: :mouse_press, button: 8, x: 5)
    s.handle(type: :mouse_press, button: 3, y: 5)
    (4..7).each { |button| s.handle(type: :mouse_press, button: button, x: 9, y: 9) }
    s.handle(type: :scroll, dy: 1, x: 9, y: 9)
    s.handle(type: :mouse_move, x: 6, y: 7)
    expect(log).to eq([:moved, [3, 4, 1], [3, 4, 8], [3, 4, 3], :moved, :dragged])
    expect([s.pmouse_x, s.pmouse_y, s.mouse_x, s.mouse_y]).to eq([3, 4, 6, 7])
  end

  it "takes the names of modes as text and refuses others" do
    texts = sketch do
      color_mode "hsb", 360, 100, 100
      stroke_cap "square"
      stroke_join "square"
      rect_mode "center"
      ellipse_mode "center"
      image_mode "center"
      text_align "center", "bottom"
      blend_mode "add"
      frame_rate 30
    end
    symbols = sketch { color_mode :hsb, 360, 100, 100; stroke_cap :square; stroke_join :square; rect_mode :center; ellipse_mode :center; image_mode :center; text_align :center, :bottom; blend_mode :add }
    picture = self.picture
    drawn = [texts, symbols].map { |s| s.instance_eval { background 200; stroke_weight 5; fill 120, 90, 90; rect 9, 9, 8, 6; ellipse 25, 9, 8, 6; image picture, 9, 22; begin_shape "lines"; vertex 20, 20; vertex 30, 26; end_shape; arc 30, 20, 9, 9, 0, 2, "pie"; text 42, 25, 20 }; s.canvas.bytes }
    expect(drawn[0]).to eq(drawn[1])
    expect(texts.frame_rate).to eql(30.0)
    3.times { texts.frame }
    expect(texts.millis).to eq(100)
    { stroke_cap: /stroke cap must be/, stroke_join: /stroke join must be/, rect_mode: /rect mode must be/, ellipse_mode: /ellipse mode must be/, image_mode: /image mode must be/, text_align: /horizontal alignment must be/ }.each do |name, message|
      expect { texts.public_send(name, :sideways) }.to raise_error(ArgumentError, message)
    end
    expect { texts.arc(1, 1, 2, 2, 0, 1, :half) }.to raise_error(ArgumentError, /arc mode must be/)
  end

  it "calculates with numbers" do
    s = sketch
    expect([s.map(3, 1, 5, 10, 30), s.map(0, 1, 5, 10, 30), s.dist(1, 2, 4, 6), s.dist(-1, 2, 2, -2), s.lerp(10, 20, 0.25)]).to eq([20.0, 5.0, 5.0, 5.0, 12.5])
    expect([s.radians(90), s.radians(180), s.degrees(Math::PI / 2)]).to match([be_within(1e-12).of(Math::PI / 2), be_within(1e-12).of(Math::PI), be_within(1e-12).of(90)])
    s.random_seed(5)
    random = Random.new(5)
    # The method of Box and Muller.
    expected = Array.new(5) { first, second = random.rand, random.rand; 10 + 2 * Math.sqrt(-2 * Math.log(1 - first)) * Math.cos(2 * Math::PI * second) }
    expect(Array.new(5) { s.random_gaussian(10, 2) }).to eq(expected)
  end

  it "moves, turns, and stretches in the order of the calls" do
    spot = ->(&block) { ink(sketch(&block)) }
    expect(spot.call { rotate Math::PI / 2; translate 3, -10; point 0, 0 }).to eq([[10, 3]])
    expect(spot.call { apply_matrix 1, 0.5, 0.25, 2, 3, 4; translate 4, 8; point 0, 0 }).to eq([[9, 22]])
    # Stretched along one side only.
    picture = self.picture
    [[1, 3], [3, 1], [2, 3]].each do |across, down|
      stretched = sketch { scale across, down; image picture, 1, 1 }
      sized = sketch { image picture, across, down, 7 * across, 5 * down }
      expect(stretched.canvas.bytes).to eq(sized.canvas.bytes)
    end
    [[0, 1], [1, 0]].each do |across, down|
      flat = sketch { scale across, down; image picture, 1, 1; no_stroke; fill linear_gradient(0, 0, 5, 5, 0, 255); rect 1, 1, 20, 20 }
      expect(ink(flat)).to eq([])
      expect { sketch { scale across, down; stroke linear_gradient(0, 0, 5, 5, 0, 255); line 1, 1, 20, 20; image picture, 0, 0, 3000, 3000 } }.not_to raise_error
    end
  end

  it "keeps what is below a clip in place, and refuses canvases that are sheared along either axis" do
    picture = pattern(40, 30)
    [[5, 6, 12, 9], [-5, -6, 12, 9], [30, 20, 20, 20]].each do |box|
      expect(sketch { background picture; clip(*box) { nil } }.canvas.bytes).to eq(picture.bytes)
      left, top, right, bottom = box[0], box[1], box[0] + box[2], box[1] + box[3]
      filled = sketch { background picture; clip(*box) { background 0 } }
      wanted = picture.bytes.unpack("N*").each_with_index.map { |pixel, index| y, x = index.divmod(40); x.between?(left, right - 1) && y.between?(top, bottom - 1) ? 255 : pixel }
      expect(colors(filled)).to eq(wanted)
    end
    [[1, 0, 0.5, 1], [1, 0.5, 0, 1], [0, 1, 1, 1], [1, 1, 1, 0]].each { |numbers| expect { sketch { apply_matrix(*numbers, 0, 0); clip(1, 1, 5, 5) { nil } } }.to raise_error(ArgumentError, "clip needs a canvas that is not turned or sheared") }
    [[1, 0, 0, 1], [0, 1, 1, 0]].each { |numbers| expect { sketch { apply_matrix(*numbers, 0, 0); clip(1, 1, 5, 5) { nil } } }.not_to raise_error }
  end

  it "multiplies the channels of a picture with a tint, rounded to the nearest level" do
    picture = pattern(16, 16)
    tints = [[0, 255, 255, 255], [255, 0, 255, 255], [255, 255, 0, 255], [254, 255, 255, 255], [255, 254, 255, 255], [255, 255, 254, 255], [255, 255, 255, 254], [90, 127, 128, 200], [255] * 4]
    tints.each do |tint|
      wanted = picture.bytes.bytes.each_slice(4).map { |pixel| pixel.zip(tint).map { |value, level| (value * level).quo(255).round } }
      drawn = sketch(16, 16) { tint(*tint); blend_mode :blend; image picture, 0, 0 }
      # A transparent canvas keeps the color of what is drawn on it.
      expect(drawn.canvas.bytes.bytes.each_slice(4).to_a).to eq(wanted), tint.inspect
    end
  end

  it "draws pictures that are larger than the canvas with a tint or a part alone, and none without pixels" do
    sheet = Tessel::Image.new(4, 2, fill: "#ffffff").tap { |image| image.fill_rect(2, 0, 2, 2, "#ff0000") }
    corners = ->(s) { [s.canvas[0, 0], s.canvas[39, 29]] }
    expect(corners.call(sketch { image sheet, -1480, -1485, 3000, 3000, 1, 0, 2, 2 })).to eq([[255, 255, 255, 255], [255, 0, 0, 255]])
    expect(corners.call(sketch { tint 100, 200, 50; image sheet, -1480, -1485, 3000, 3000 })).to eq([[100, 200, 50, 255], [100, 0, 0, 255]])
    [Tessel::Image.new(0, 2), Tessel::Image.new(2, 0)].each { |empty| expect(ink(sketch { image empty, 0, 0, 3000, 3000 })).to eq([]) }
    # Places between two pixels are the same in every mode.
    picture = self.picture
    modes = %i[blend add].map { |mode| sketch { blend_mode mode; image picture, 3.6, 4.7 }.canvas.bytes }
    expect(modes[0]).to eq(modes[1])
  end

  it "draws nothing for shapes with less than three corners, and ends a hole when the next one begins" do
    [[], [[5, 5]], [[5, 5], [20, 20]]].each { |points| expect(ink(sketch { begin_shape; points.each { |x, y| vertex x, y }; end_shape })).to eq([]) }
    corners = [[1, 1], [38, 1], [38, 28], [1, 28]]
    holes = [[[4, 4], [12, 4], [4, 12]], [[20, 10], [30, 10], [30, 20]]]
    once, twice = [false, true].map do |ended|
      sketch { begin_shape; corners.each { |x, y| vertex x, y }; holes.each { |hole| begin_contour; hole.each { |x, y| vertex x, y }; end_contour if ended }; end_shape }.canvas.bytes
    end
    expect(once).to eq(twice)
    # The curve of a hole does not lead to that of the outline, wherever the hole stands.
    hole = ->(s) { s.begin_contour; [[9, 9], [9, 9], [15, 9], [9, 15], [9, 15]].each { |x, y| s.curve_vertex x, y }; s.end_contour }
    curve = ->(s) { [[38, 1], [30, 28], [5, 28], [1, 1]].each { |x, y| s.curve_vertex x, y } }
    first, last = [[hole, curve], [curve, hole]].map { |parts| sketch { begin_shape; vertex 1, 1; vertex 38, 1; parts.each { |part| part.call(self) }; end_shape }.canvas.bytes }
    expect(first).to eq(last)
  end

  it "goes on with dashes in one line, and starts again at the next one" do
    [[5, 4], [5.0, 4.0], [3, 2, 7]].product([1, 3], [0, 4]).each do |lengths, weight, offset|
      whole, split = [[], [[18, 6], [18, 6], [29.5, 6]]].map do |between|
        sketch(80, 12) { no_fill; stroke_weight weight; stroke_dash(*lengths, offset: offset); begin_shape; [[5, 6], *between, [75, 6]].each { |x, y| vertex x, y }; end_shape close: false }.canvas.bytes
      end
      expect(split).to eq(whole)
    end
    whole, parts = [[5, 4], [5.0, 4.0]].map { |lengths| sketch(80, 12) { stroke_weight 3; stroke_dash(*lengths); line 5, 6, 75, 6 }.canvas.bytes }
    expect(whole).to eq(parts)
    outline, hole = [[1, 1], [38, 1], [38, 28], [1, 28]], [[8, 8], [20, 8], [20, 20]]
    dashed = ->(&block) { ink(sketch { no_fill; stroke_dash 5, 4; instance_eval(&block) }) }
    both = dashed.call { begin_shape; outline.each { |x, y| vertex x, y }; begin_contour; hole.each { |x, y| vertex x, y }; end_shape }
    expect(both).to match_array(dashed.call { quad(*outline.flatten) } | dashed.call { triangle(*hole.flatten) })
    # A point has no length, and a dash shorter than the brush is one point in its middle.
    expect(dashed.call { point 9, 9 }).to eq([[9, 9]])
    short = sketch(80, 30) { stroke_weight 10; stroke_dash 4, 20; line 10, 15, 60, 15 }
    dots = sketch(80, 30) { stroke_weight 10; [12, 36, 60].each { |x| point x, 15 } }
    expect(ink(short).group_by { |x, _| x < 24 }[true]).to eq(ink(dots).group_by { |x, _| x < 24 }[true])
  end

  it "changes pixels to the nearest level that exists" do
    { -1 => 0, 256 => 255, -300 => 0, 999 => 255, 0 => 0, 255 => 255 }.each do |value, level|
      s = sketch(2, 1) { load_pixels.fill(100) }
      s.pixels[5] = value
      s.update_pixels
      expect(s.canvas.bytes.bytes).to eq([100] * 5 + [level, 100, 100])
    end
  end

  it "gives shaders the time in seconds and the mouse from the bottom left" do
    s = sketch(4, 8)
    s.frame_rate(4)
    s.draw { s.shader_background(:state) { |_place, _size, u| vec3(u.time / 4.0, u.mouse.x / 4.0, u.mouse.y / 8.0) } }
    s.handle(type: :mouse_move, x: 1, y: 2)
    3.times { s.frame }
    expect(colors(s).uniq.map { |pixel| [pixel].pack("N").bytes }).to match([[be_within(1).of(0.5 / 4 * 255), be_within(1).of(64), be_within(1).of(191), 255]])
    expect { s.shader_background }.to raise_error(ArgumentError, "shader_background requires a block")
  end

  describe "a recording" do
    around { |example| Dir.mktmpdir { |directory| @directory = directory; example.run } }

    let(:path) { File.join(@directory, "a.gif") }

    it "ends after its frames, which stand as long as fps says, and keeps the rights of the file" do
      { nil => 0o666 & ~File.umask, 0o751 => 0o751, 0o600 => 0o600 }.each do |mode, rights|
        File.delete(path) if File.exist?(path)
        File.write(path, "", perm: 0o600).then { File.chmod(mode, path) } if mode
        s = sketch(3, 2) { draw { background frame_count * 40 } }
        s.save_gif(path, frames: 3, fps: 12.5)
        expect(Array.new(3) { s.frame; s.gif_frames_remaining }).to eq([2, 1, nil])
        s.frame
        expect(File.stat(path).mode & 0o777).to eq(rights)
        expect(Flipbook.info(path)).to include(frames: 3, duration: 0.24r)
        expect(Dir.children(@directory)).to eq(["a.gif"])
      end
    end

    it "refuses wrong numbers and a second recording, and leaves nothing behind" do
      s = sketch(3, 2)
      { { frames: 2.5 } => [TypeError, "frames must be an Integer"], { frames: 0 } => [ArgumentError, "frames must be positive"], { fps: 0 } => [ArgumentError, "fps must be finite and positive"], { fps: Float::INFINITY } => [ArgumentError, "fps must be finite and positive"] }.each do |options, error|
        expect { s.save_gif(path, **options) }.to raise_error(*error)
      end
      expect { s.save_gif(path, loop: -5) }.to raise_error(ArgumentError)
      expect(Dir.children(@directory)).to eq([])
      s.save_gif(path)
      expect { s.save_gif(path) }.to raise_error(ArgumentError, "a GIF recording is already active")
      s.close(discard: true)
      Dir.mkdir(path)
      s.save_gif(path, frames: 1)
      expect { s.frame }.to raise_error(SystemCallError)
      expect(Dir.children(@directory)).to eq(["a.gif"])
    end

    it "keeps the frames that a headless run drew" do
      s = sketch(3, 2)
      s.save_gif(path, frames: 5)
      Gesso::Runner::Headless.run(s, frames: 2)
      expect(Flipbook.info(path)[:frames]).to eq(2)
    end
  end

  describe "a window" do
    # Stands in for the window of RBGL and notes what happens.
    def window(width, height, frames: 1, events: [])
      log = []
      fake = Object.new
      { width: width, height: height, close: nil }.each { |name, value| fake.define_singleton_method(name) { log << name if name == :close; value } }
      fake.define_singleton_method(:should_close?) { log.count { |entry| entry.is_a?(Array) } == frames }
      fake.define_singleton_method(:poll_events_raw) { events.shift(events.length) }
      fake.define_singleton_method(:set_pixels) { |bytes| log << bytes.unpack("N*").each_slice(width).to_a }
      fake.define_singleton_method(:cursor_visible=) { |value| log << value }
      allow(RBGL::GUI::Window).to receive(:new).and_return(fake)
      log
    end

    it "takes settings, waits for the rest of a frame, and closes" do
      s = sketch(4, 2) { no_cursor; frame_rate 20 }
      log = window(4, 2, frames: 2)
      times = [10.0, 10.01, 20.0, 20.5]
      allow(Process).to receive(:clock_gettime).and_wrap_original { |original, *arguments| arguments == [Process::CLOCK_MONOTONIC] && times.any? ? times.shift : original.call(*arguments) }
      waits = []
      allow(Gesso::Runner::Window).to receive(:sleep) { |seconds| waits << seconds }
      Gesso::Runner::Window.run(s)
      expect(waits).to match([be_within(1e-9).of(0.04)])
      expect([log.first, log.last]).to eq([false, :close])
    end

    it "shows the sketch as large as it fits and finds the mouse there" do
      black, red = 255, 0xff0000ff
      allow(Gesso::Runner::Window).to receive(:sleep)
      {
        [4, 2, 4, 6] => [[[black] * 4] * 2 + [[red] * 4] * 2 + [[black] * 4] * 2, [2, 0.5]], [2, 2, 7, 4] => [[[black] + [red] * 4 + [black] * 2] * 4, [0.5, 1.25]],
        [4, 2, 4, 2] => [[[red] * 4] * 2, [2, 2.5]], [90, 1, 9, 4] => [[[black] * 9] + [[red] * 9] + [[black] * 9] * 2, [20, 1.5]]
      }.each do |(width, height, across, down), (picture, mouse)|
        s = sketch(width, height) { background "#f00" }
        log = window(across, down, events: [{ type: :mouse_move, x: 2, y: 2.5 }, { type: :key_press, key: :a, x: 1 }])
        Gesso::Runner::Window.run(s)
        expect(log.first).to eq(picture)
        expect([s.mouse_x, s.mouse_y, s.key]).to eq([*mouse, :a])
      end
    end

    it "writes one frame to a file without a number of frames, and closes after an error" do
      Dir.mktmpdir do |directory|
        Gesso::Runner::Window.run(sketch(2, 2), backend: "file", output_dir: directory)
        expect(Dir.children(directory).length).to eq(1)
      end
      log = window(2, 2)
      expect { Gesso::Runner::Window.run(sketch(2, 2) { draw { raise "stop" } }) }.to raise_error("stop")
      expect(log).to eq([:close])
    end
  end
end
