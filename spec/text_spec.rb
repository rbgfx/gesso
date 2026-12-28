# frozen_string_literal: true

require "glyphic"

# The font of Gesso has lines of 9 pixels, whose baseline is 7 pixels below their top.
RSpec.describe "Text" do
  def draw(width = 90, height = 70, &block)
    Gesso::Sketch.new(width: width, height: height).tap { |sketch| sketch.instance_eval(&block) }
  end

  # The place of each pixel with a color, by default of any color.
  def ink(sketch, color = nil)
    sketch.canvas.bytes.unpack("N*").each_with_index.select { |pixel, _| color ? pixel == color : pixel & 255 != 0 }.map { |_, index| index.divmod(sketch.width).reverse }
  end

  def box(places) = places.transpose.map(&:minmax)

  it "stands with the named side of its lines at its place" do
    [nil, 18, 27].product(["Hi", "Wide\ni"]).each do |size, value|
      lines = value.lines.length
      factor = (size || 9) / 9
      corner = draw(180, 120) { fill 255; text_size(size) if size; text value, 0, 0 }
      width, height = corner.text_width(value), lines * 9 * factor
      expect(width).to eq(value.lines(chomp: true).map { |line| Glyphic.default.text_width(line) }.max * factor)
      { left: 0, center: width / 2.0, right: width }.each do |across, left|
        { top: 0, center: height / 2.0, bottom: height, baseline: 7 * factor }.each do |down, above|
          moved = draw(180, 120) { fill 255; text_size(size) if size; text_align across, down; text value, 80, 60 }
          places = ink(moved)
          wanted = box(ink(corner)).zip([80 - left, 60 - above]).map { |ends, by| ends.map { |place| place + by } }
          expect(box(places)).to match(wanted.map { |ends| ends.map { |place| be_within(across == :center || down == :center ? 0.5 : 0).of(place) } }), "#{size} #{value.inspect} #{across} #{down}"
        end
      end
    end
    marked = draw { text_align :left, :baseline; text "\u00C5", 20.4, 30.6 }
    plain = draw { text_align :left, :baseline; text "A", 20, 31 }
    expect(ink(marked).map(&:last).max).to eq(ink(plain).map(&:last).max)
  end

  it "has an outline of the given width, or a twelfth of its size" do
    # Large pixels of a small font have an outline of whole such pixels.
    { [9, nil] => 1, [36, nil] => 4, [9, 1] => 1, [9, 3] => 3, [18, 3] => 4, [18, 6] => 6, [18, 0.5] => 2 }.each do |(size, width), edge|
      letters, both = [{}, { outline: "#f00", outline_width: width }].map { |options| draw { fill 255; text_size size; text "Hi", 20, 20, **options } }
      grown = box(ink(letters)).map { |first, last| [first - edge, last + edge] }
      expect(box(ink(both))).to eq(grown), "#{size} #{width}"
      expect(ink(both, 0xffffffff)).to eq(ink(letters))
    end
  end

  it "keeps its distance of lines and its width in columns and lines" do
    rows = ->(sketch) { ink(sketch).map(&:last).uniq.sort }
    [[nil, 9], [12, 12], [18, 18]].each do |leading, step|
      [%i[left top], %i[right center]].each do |align|
        drawn = draw { text_align(*align); text_leading(leading) if leading; text "H\nH", 40, 30 }
        tops = rows.call(drawn).slice_when { |one, other| other > one + 1 }.map(&:first)
        expect(tops.last - tops.first).to eq(step)
      end
    end
    lines = draw { text_size 18; text_leading 24; text "HH HH", 10, 5, 40 }
    single = draw { text_size 18; text_leading 24; text "HH\nHH", 10, 5 }
    expect(lines.canvas.bytes).to eq(single.canvas.bytes)
    # A width is a box from the place to the right, in which the lines stand.
    %i[left center right].zip([10, 40, 70]).each do |align, x|
      boxed, free = [["HH", 10, 5, 60], ["HH", x, 5]].map { |arguments| draw { text_align align; text(*arguments) } }
      expect(boxed.canvas.bytes).to eq(free.canvas.bytes)
    end
    turned = draw { translate 60, 10; rotate Math::PI / 2; text "Hi", 0, 0 }
    expect(ink(turned).map { |x, y| [y - 10, 59 - x] }).to match_array(ink(draw { text "Hi", 0, 0 }))
  end

  it "follows the outlines of its letters" do
    skip "needs Glyphic 0.8" unless Glyphic.const_defined?(:Contours)
    # An l is a line of whole pixels with corners.
    area = ->(contours) { contours.sum { |points| points.zip(points.rotate).sum { |(x, y), (next_x, next_y)| x * next_y - next_x * y } / 2.0 }.abs }
    [[9, nil], [18, 24], [27, nil]].each do |size, leading|
      %i[left center right].product(%i[top center bottom baseline]).each do |align|
        contours = nil
        drawn = draw(120, 120) { fill 255; text_size size; text_leading(leading) if leading; text_align(*align); text "HL\nL", 60, 60; contours = text_contours("HL\nL", 60, 60) }
        expect(area.call(contours)).to be_within(1e-6).of(ink(drawn).length)
        expect(box(contours.flatten(1)).flatten).to match(box(ink(drawn)).flat_map { |first, last| [be_within(1).of(first), be_within(1).of(last + 1)] })
      end
    end
    helper = draw { text_size 90 }
    corners = helper.text_contours("l", 5, 7).first
    around = corners.zip(corners.rotate).sum { |one, other| Math.hypot(one[0] - other[0], one[1] - other[1]) }
    [1, 3.5, 10, 1000].each do |spacing|
      points = helper.text_contours("l", 5, 7, spacing: spacing).first
      expect(points.length).to eq([(around / spacing).round, 3].max)
      # Every point lies on the outline, as far along it as its number says.
      points.each_with_index do |(x, y), index|
        rest = around * index / points.length
        side = corners.zip(corners.rotate).find { |one, other| (length = Math.hypot(one[0] - other[0], one[1] - other[1])) > rest || (rest -= length; false) }
        length = Math.hypot(side[0][0] - side[1][0], side[0][1] - side[1][1])
        expect([x, y]).to match([0, 1].map { |axis| be_within(1e-6).of(side[0][axis] + (side[1][axis] - side[0][axis]) * rest / length) })
      end
    end
  end

  it "draws any value, in every mode and at every size" do
    expect(ink(draw { text 42, 5, 6 })).to eq(ink(draw { text "42", 5, 6 }))
    normal, added = %i[blend add].map { |mode| draw { translate 7, 12; blend_mode mode; fill 200, 100, 50; text "Hi", 3, 5 }.canvas.bytes }
    expect(added).to eq(normal)
    expect { draw { text_size 0.1; text ".", 5, 5; text "Hi", 5, 5 } }.not_to raise_error
    skip "needs Glyphic 0.8" unless Glyphic.const_defined?(:Contours)
    # The width of columns is their height, and does not break lines like those of a row.
    letters = ink(draw { fill 255; text "HH HH", 60, 2, 60, vertical: true })
    expect(letters).to eq(ink(draw { fill 255; text "HH HH", 60, 2, vertical: true }))
  end

  it "loads a font in 16 pixels unless a size is given" do
    font = Glyphic.default
    sizes = []
    allow(Glyphic).to receive(:load) { |_path, size:, **| sizes << size; font }
    draw { text_font "a.ttf" }
    draw { text_font "a.ttf", size: 20.5 }
    draw { text_size 12; text_font "a.ttf" }
    expect(sizes).to eq([16, 20.5, 12])
  end

  it "warns about ten characters at most, and not about marks alone" do
    expect { draw { text "一二三四五六七八九十百千", 0, 0 } }.to output(/ for 一 二 三 四 五 六 七 八 九 十; [^百]*\z/).to_stderr
    expect { draw { text "a\u200B\u0300", 0, 0 } }.not_to output.to_stderr
  end

  it "explains wrong values" do
    helper = draw {}
    { [:text_size, 0] => "text size must be positive", [:text_leading, -1] => "text leading must be positive", [:text_leading, Float::INFINITY] => "text leading must be positive",
      [:text_align, :middle] => "text horizontal alignment must be :left, :center, or :right", [:text_align, :left, :middle] => "text vertical alignment must be :top, :center, :bottom, or :baseline" }.each do |call, message|
      expect { helper.public_send(*call) }.to raise_error(ArgumentError, message)
    end
  end
end
