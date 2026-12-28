# frozen_string_literal: true

RSpec.describe "SVG" do
  def record(width = 60, height = 40, &block)
    Gesso::Sketch.new(width: width, height: height, seed: 1).tap(&:record_svg).tap { |sketch| sketch.instance_eval(&block) }
  end

  def shapes(sketch) = sketch.to_svg.lines(chomp: true).grep(/\A<(?!\/|svg|defs|image|clipPath|linear|radial)/)
  def lines(sketch) = shapes(sketch).map { |shape| shape[/ d="([^"]*)"/, 1] }

  it "writes outlines, holes, and open lines as single paths" do
    drawn = record do
      no_stroke
      fill 255, 0, 0
      begin_shape
      [[0, 0], [20, 0], [20.5, 20], [0, 20]].each { |x, y| vertex x, y }
      begin_contour
      [[5, 5], [10, 5], [5, 10]].each { |x, y| vertex x, y }
      end_shape
      stroke 0, 0, 255
      stroke_cap :square
      stroke_join :square
      begin_shape
      [[0, 0], [20, 0], [20, 20.12345]].each { |x, y| vertex x, y }
      end_shape close: false
      no_fill
      triangle 1, 2, 3, 4, 5, 6
      begin_shape
      [[1, 1], [2, 2]].each { |x, y| vertex x, y }
      end_shape close: false
      point 7, 8
    end
    stroke = 'stroke="#0000ff" stroke-width="1" stroke-linecap="square" stroke-linejoin="miter"'
    expect(shapes(drawn)).to eq([
      '<path d="M0 0L20 0L20.5 20L0 20ZM5 5L10 5L5 10Z" fill="#ff0000" fill-rule="evenodd"/>',
      %(<path d="M0 0L20 0L20 20.123" fill="none" #{stroke}/>),
      %(<path d="M1 2L3 4L5 6Z" fill="none" #{stroke}/>),
      %(<path d="M1 1L2 2" fill="none" #{stroke}/>),
      %(<path d="M7 8L7 8" fill="none" #{stroke}/>)
    ])
    # Nothing is left to see without a fill and a stroke.
    expect(shapes(record { no_fill; no_stroke; rect 1, 1, 5, 5; circle 9, 9, 4; line 0, 0, 3, 3 })).to eq([])
  end

  it "writes an ellipse as four curves that stay on it" do
    { corner: [10, 5, 40, 20], center: [30, 15, 40, 20], radius: [30, 15, 20, 10] }.each do |mode, place|
      path = lines(record { ellipse_mode mode; translate 1, 2; ellipse(*place) }).first
      numbers = path.scan(/-?[\d.]+/).map(&:to_f).each_slice(2).to_a
      expect([path[0], path.count("C"), path[-1], numbers.length, numbers.first]).to eq(["M", 4, "Z", 13, [51, 17]])
      numbers.drop(1).each_slice(3).inject(numbers.first) do |from, controls|
        (1..7).each do |step|
          points = [from, *controls]
          points = points.each_cons(2).map { |one, other| one.zip(other).map { |a, b| a + (b - a) * step / 8.0 } } while points.length > 1
          expect(Math.hypot((points[0][0] - 31) / 20, (points[0][1] - 17) / 10)).to be_within(0.001).of(1)
        end
        controls.last
      end
      expect(numbers.values_at(3, 6, 9, 12)).to eq([[31, 27], [11, 17], [31, 7], [51, 17]])
    end
    expect(shapes(record { ellipse 5, 5, 0, 9; ellipse 5, 5, 9, 0; ellipse 5, 5, -4, 9 })).to eq([])
  end

  it "writes letters at their place, with an outline around them" do
    require "glyphic"
    skip "needs Glyphic 0.8" unless Glyphic.const_defined?(:Contours)
    written = lambda do |*text, align: :left, size: nil, **options|
      shapes(record { fill "#f00"; text_align align; text_size size if size; text(*text, **options) }).map do |shape|
        scale, _, _, down, x, y = shape[/matrix\(([^)]*)/, 1].split.map(&:to_f)
        left, top = shape[/ d="M([\d.]+)[ ,]([\d.]+)/].scan(/[\d.]+/).map(&:to_f)
        [[(x + left * scale).round(3), (y + top * down).round(3)], [scale, down], shape[/stroke-width="([^"]*)"/, 1]]
      end
    end
    # The first pixel of an I is one to the right.
    plain = written.call("I", 3, 5)
    expect(plain).to match([[[be_between(3, 5), 5], [1, 1], nil]])
    expect(written.call("I", 3, 5, size: 12).map { |shape| shape[1] }).to eq([[1.333333, 1.333333]])
    [%w[I left], %w[Hello right], %w[Hello center]].each do |value, align|
      letters = written.call(value, 30, 5, align: align)
      [1, 2].each { |width| expect(written.call(value, 30, 5, align: align, outline: "#00f", outline_width: width)).to eq([[*letters[0].first(2), (width * 2).to_s], letters[0]]) }
    end
    column = written.call("II", 30, 5, vertical: true)
    expect(written.call("II", 30, 5, vertical: true, outline: "#00f", outline_width: 2).last).to eq(column.first)
    # The font of a sketch stays as it was.
    before, after = [false, true].map { |first| record { text "a", 1, 1 if first; background 0; text "Hi", 20, 10 }.canvas.bytes }
    expect(before).to eq(after)
  end

  it "gives dashes the ends of the brush" do
    # A brush of 4 covers 2 at each end of a dash, and all of a dash that is shorter.
    attributes = ->(*lengths, **options) { shapes(record { stroke_weight 4; stroke_dash(*lengths, **options); line 0, 0, 50, 0 }).first[/stroke-dash.*(?=\/)/] }
    expect(attributes.call(10, 6)).to eq('stroke-dasharray="6 10" stroke-dashoffset="-2"')
    expect(attributes.call(10, 6, 2, 8, offset: 3)).to eq('stroke-dasharray="6 9 0 11" stroke-dashoffset="1"')
    expect(attributes.call(1, 5, 2, 5, 9, 5)).to eq('stroke-dasharray="0 6.5 0 8 5 7.5" stroke-dashoffset="-0.5"')
    expect(attributes.call(7)).to eq('stroke-dasharray="3 11" stroke-dashoffset="-2"')
  end

  it "writes colors, gradients, and blend modes as other programs read them" do
    drawn = record do
      background 10, 20, 30, 51
      no_stroke
      { multiply: "multiply", screen: "screen", lightest: "lighten", darkest: "darken", difference: "difference", blend: nil }.each_key { |mode| blend_mode mode; rect 0, 0, 5, 5 }
      translate 3, 4
      fill linear_gradient(1, 2, 3, 4, "#f00", "#0f08", "#00f", "#fff")
      2.times { rect 0, 0, 5, 5 }
    end
    first, *rects = shapes(drawn)
    expect(first).to eq('<rect width="100%" height="100%" fill="#0a141e" fill-opacity="0.2"/>')
    expect(rects.first(6).map { |shape| shape[/style="([^"]*)"/, 1] }).to eq([*%w[multiply screen lighten darken difference].map { |mode| "mix-blend-mode:#{mode}" }, nil])
    expect(rects.last(2).map { |shape| shape[/fill="[^"]*"/] }).to eq(['fill="url(#d1)"'] * 2)
    expect(drawn.to_svg.scan(/<linearGradient.*/)).to eq([
      '<linearGradient id="d1" gradientUnits="userSpaceOnUse" x1="1" y1="2" x2="3" y2="4" gradientTransform="matrix(1 0 0 1 3 4)"><stop offset="0" stop-color="#ff0000"/>' \
      '<stop offset="0.333333" stop-color="#00ff00" stop-opacity="0.533"/><stop offset="0.666667" stop-color="#0000ff"/><stop offset="1" stop-color="#ffffff"/></linearGradient>'
    ])
    expect(drawn.to_svg).to start_with('<svg xmlns="http://www.w3.org/2000/svg" width="60" height="40" viewBox="0 0 60 40">').and end_with("</svg>\n")
    expect(record {}.to_svg).to eq(%(<svg xmlns="http://www.w3.org/2000/svg" width="60" height="40" viewBox="0 0 60 40">\n</svg>\n))
  end

  it "covers the whole canvas with a background in every mode and transform" do
    drawn = record do
      blend_mode :multiply
      translate 5, 6
      background Tessel::Image.new(30, 20, fill: "#123")
    end
    expect(shapes(drawn)).to eq(['<use href="#d1" transform="matrix(2 0 0 2 0 0)"/>'])
    graded = record { translate 5, 6; scale 2; background linear_gradient(1, 2, 3, 4, "#f00", "#0000fffe") }
    expect(graded.to_svg).to include('gradientTransform="matrix(1 0 0 1 0 0)"><stop offset="0" stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff" stop-opacity="0.996"/>')
    thirds = record { scale 1 / 3.0; stroke linear_gradient(0, 0, 9, 9, 0, 255); line 0, 0, 9, 9; image Tessel::Image.new(1, 1), 0, 0 }.to_svg
    expect(thirds.scan(/ransform="matrix\(([^)]*)/).flatten).to eq(["0.333333 0 0 0.333333 0 0"] * 2)
  end

  it "takes a picture of the canvas for what SVG cannot show" do
    names = ->(sketch) { shapes(sketch).map { |shape| shape[/\A<\w+/] } }
    picture = ->(sketch) { Tessel.decode(sketch.to_svg[/base64,([^"]+)/, 1].unpack1("m0")).bytes }
    [->(sketch) { sketch.blend_mode(:add).then { sketch.rect 0, 0, 9, 9 }.then { sketch.blend_mode :blend } }, ->(sketch) { sketch.load_pixels.fill(99).then { sketch.update_pixels } }, ->(sketch) { sketch.set 3, 3, "#f00" }].each do |change|
      before = nil
      drawn = record { rect 5, 5, 20, 20; change.call(self); before = canvas.bytes; line 0, 0, 9, 9 }
      expect(names.call(drawn)).to eq(%w[<use <path])
      expect([picture.call(drawn), shapes(drawn).first[/matrix\([^)]*\)/]]).to eq([before, "matrix(1 0 0 1 0 0)"])
    end
    expect(names.call(record { set 1, 1, "#f00"; background 9 })).to eq(["<rect"])
    expect(names.call(record { set 1, 1, "#f00" })).to eq(["<use"])
    expect(names.call(record { set 1, 1, "#f00"; clip(0, 0, 9, 9) { rect 1, 1, 5, 5 } })).to eq(%w[<use <g <path])
    # What is there already is no part of a mode that comes later.
    expect(shapes(record { set 1, 1, "#f00"; blend_mode :screen; rect 1, 1, 5, 5 }).map { |shape| shape.include?("screen") }).to eq([false, true])
    expect(names.call(record { begin_shape; vertex 1, 1; vertex 5, 5; end_shape; triangle 1, 1, 5, 5, 1, 5 })).to eq(["<path"])
    expect(names.call(record { rect 1, 1, 2, 2; size 9, 9; line 0, 0, 1, 1 })).to eq(["<path"])
    expect(record { size 9, 8 }.to_svg).to include('width="9" height="8" viewBox="0 0 9 8"')
  end

  it "cuts pictures and shapes in clips off, also inside of each other" do
    drawn = record do
      translate 2, 1
      scale 2
      clip(1, 2, 10, 5) do
        clip(3, 3, 4, 4) { rect 0, 0, 9, 9 }
        line 0, 0, 1, 1
      end
      rect 1, 1, 1, 1
    end
    text = drawn.to_svg
    expect(text.scan(/<clipPath id="(\w+)" ><rect ([^\/]*)\//)).to eq([["d1", 'x="4" y="5" width="20" height="10"'], ["d2", 'x="8" y="7" width="8" height="8"']])
    expect(shapes(drawn).map { |shape| shape[/\A<g[^>]*>|\A<path d="[^"]*"/] }).to eq(['<g clip-path="url(#d1)">', '<g clip-path="url(#d2)">', '<path d="M2 1L20 1L20 19L2 19Z"', '<path d="M2 1L4 3"', '<path d="M4 3L6 3L6 5L4 5Z"'])
    expect(text.scan("</g>").length).to eq(2)
    # A new background in a clip takes away only what the clip has.
    kept = record { rect 0, 0, 5, 5; clip(1, 1, 9, 9) { line 0, 0, 3, 3; background 0 } }
    expect(shapes(kept).map { |shape| shape[/\A<\w+/] }).to eq(%w[<path <g <rect])
    expect(kept.to_svg).to include('<clipPath id="d1"')
    expect { record { clip(1, 1, 2, 2) } }.to raise_error(ArgumentError, "clip requires a block")
    broken = record { clip(1, 1, 5, 5) { raise "stop" } rescue rect(0, 0, 1, 1) }
    expect(shapes(broken).map { |shape| shape[/\A<\w+/] }).to eq(%w[<g <path])
  end

  it "stretches pictures over the canvas and to their size" do
    picture = Tessel::Image.new(4, 2, fill: "#0af")
    drawn = record do
      background picture
      image picture, 1, 2
      scale 2
      image picture, 1, 2, 8, 6
      image_mode :center
      image picture, 10, 10
      image picture, 10, 10, 8, 6
      image Tessel::Image.new(0, 2), 1, 1
      image Tessel::Image.new(2, 0), 1, 1
    end
    expect(shapes(drawn).map { |shape| shape[/matrix\(([^)]*)/, 1] }).to eq(["15 0 0 20 0 0", "1 0 0 1 1 2", "4 0 0 6 2 4", "2 0 0 2 16 18", "4 0 0 6 12 14"])
    expect(shapes(drawn)).to all(start_with('<use href="#d1" '))
    expect(drawn.to_svg.scan(/<image[^>]*style="[^"]*"/)).to eq(['<image id="d1" width="4" height="2" style="image-rendering:pixelated"'])
  end
end
