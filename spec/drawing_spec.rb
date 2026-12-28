# frozen_string_literal: true

# Compares what a sketch draws with simple calculations for each pixel.
RSpec.describe "Drawing" do
  def sketch(width = 40, height = 30, **options, &block)
    Gesso::Sketch.new(width: width, height: height, seed: 1, **options).tap { |new| new.instance_eval(&block) if block }
  end

  # The opacity of each pixel, row by row.
  def alphas(sketch) = sketch.canvas.bytes.unpack("N*").map { |pixel| pixel & 255 }.each_slice(sketch.width).to_a

  # The columns of the covered pixels in each row that has some.
  def covered(sketch) = alphas(sketch).each_with_index.to_h { |row, y| [y, row.each_index.select { |x| row[x].positive? }] }.reject { |_, columns| columns.empty? }

  # Moves a point as the calls say, from the last one to the first.
  def moved(point, calls)
    calls.reverse.inject(point) do |(x, y), (name, *values)|
      case name
      when :translate then [x + values[0], y + values[1]]
      when :scale then [x * values[0], y * values.last]
      when :rotate then [x * Math.cos(values[0]) - y * Math.sin(values[0]), x * Math.sin(values[0]) + y * Math.cos(values[0])]
      when :shear_x then [x + y * Math.tan(values[0]), y]
      when :shear_y then [x, y + x * Math.tan(values[0])]
      when :apply_matrix then [values[0] * x + values[2] * y + values[4], values[1] * x + values[3] * y + values[5]]
      end
    end
  end

  # How often a ray to the left of a point crosses the outlines. An odd number is inside.
  def inside?(x, y, outlines)
    outlines.sum do |points|
      points.zip(points.rotate).count do |(x1, y1), (x2, y2)|
        (y1 <= y) != (y2 <= y) && x1 + (y - y1) * (x2 - x1) / (y2 - y1).to_f <= x
      end
    end.odd?
  end

  let(:transforms) do
    [[], [[:translate, 3.25, -2.5]], [[:translate, 20, 15], [:rotate, 0.7], [:scale, 1.5, 0.5]], [[:scale, 2], [:translate, 1, 1], [:shear_x, 0.4]], [[:shear_y, -0.3], [:translate, 4, 9]], [[:apply_matrix, 0.8, 0.3, -0.4, 1.1, 6, 2]]]
  end

  describe "without smooth" do
    it "fills the pixels whose center lies in a shape" do
      random = Random.new(4)
      shapes = Array.new(5) { Array.new(3 + random.rand(4)) { [random.rand(-8.0..36.0), random.rand(-8.0..28.0)] } }
      hole = [[8.3, 7.1], [15.2, 8.4], [11.7, 14.9]]
      transforms.each do |calls|
        shapes.each do |points|
          drawn = sketch do
            no_stroke
            calls.each { |call| public_send(*call) }
            begin_shape
            points.each { |x, y| vertex(x, y) }
            begin_contour
            hole.each { |x, y| vertex(x, y) }
            end_shape
          end
          outlines = [points, hole].map { |outline| outline.map { |point| moved(point, calls) } }
          expected = Array.new(30) { |y| Array.new(40) { |x| inside?(x + 0.5, y + 0.5, outlines) ? 255 : 0 } }
          expect(alphas(drawn)).to eq(expected)
        end
      end
    end

    it "draws a line of one pixel for each step along its longer side" do
      [[2, 3, 30, 11], [30, 11, 2, 3], [5, 25, 14, 2], [14, 2, 5, 25], [3, 3, 20, 20], [20, 5, 4, 21], [7, 9, 7, 9], [2, 8, 30, 8], [9, 28, 9, 1], [2.4, 3.6, 20.5, 9.4]].each do |x1, y1, x2, y2|
        pixels = covered(sketch { line(x1, y1, x2, y2) }).flat_map { |y, columns| columns.map { |x| [x, y] } }
        first, last = [x1.round, y1.round], [x2.round, y2.round]
        across, down = last[0] - first[0], last[1] - first[1]
        expect(pixels.length).to eq([across.abs, down.abs].max + 1)
        expect(pixels).to include(first, last)
        # The center of each pixel is at most half a pixel away from the line.
        expect(pixels.map { |x, y| ((x - first[0]) * down - (y - first[1]) * across).abs }).to all(be <= [across.abs, down.abs].max / 2.0)
      end
    end

    it "draws a thick line with a round or a square brush around each pixel of the thin one" do
      { [2, 5, 30, 14] => 5, [28, 3, 12, 25] => 6, [20, 12, 20, 12] => 9, [-3, 20, 45, 8] => 4.5, [4, 28, 9, -5] => 3, [10, 10, 25, 10] => 2 }.each do |ends, weight|
        thin = sketch(60, 50) { translate(10, 10); line(*ends) }
        centers = covered(thin).flat_map { |y, columns| columns.map { |x| [x - 10, y - 10] } }
        radius = weight / 2.0
        reach = radius.floor
        { round: ->(row) { Math.sqrt(radius**2 - row**2).floor }, square: ->(_) { reach } }.each do |join, width|
          drawn = sketch { stroke_weight(weight); stroke_join(join); line(*ends) }
          expected = Array.new(30) { Array.new(40, 0) }
          centers.each do |x, y|
            (-reach..reach).each do |row|
              (-width.call(row)..width.call(row)).each { |column| expected[y + row][x + column] = 255 if (0...30).cover?(y + row) && (0...40).cover?(x + column) }
            end
          end
          expect(alphas(drawn)).to eq(expected)
        end
        # A square end goes on for half of the weight.
        length = Math.hypot(ends[2] - ends[0], ends[3] - ends[1])
        next if length.zero?

        along = [(ends[2] - ends[0]) / length * radius, (ends[3] - ends[1]) / length * radius]
        capped = sketch { stroke_weight(weight); stroke_cap(:square); line(*ends) }
        longer = sketch { stroke_weight(weight); line(ends[0] - along[0], ends[1] - along[1], ends[2] + along[0], ends[3] + along[1]) }
        expect(alphas(capped)).to eq(alphas(longer))
      end
    end

    it "fills ellipses to their edge in every mode" do
      { corner: [6, 4, 25, 18], center: [18.5, 13, 25, 18], radius: [18.5, 13, 12.5, 9] }.each do |mode, place|
        transforms.each do |calls|
          drawn = sketch do
            no_stroke
            ellipse_mode(mode)
            calls.each { |call| public_send(*call) }
            ellipse(*place)
          end
          # The same circle of radius one, moved the same way.
          a, b, e, f = [[1, 0], [0, 1], [0, 0]].map { |x, y| moved([18.5 + 12.5 * x, 13 + 9 * y], calls) }.then { |right, down, middle| [right.zip(middle).map { |one, other| one - other }, down.zip(middle).map { |one, other| one - other }, *middle] }
          area = (a[0] * b[1] - a[1] * b[0]).to_f
          alphas(drawn).each_with_index do |row, y|
            row.each_with_index do |alpha, x|
              across, down = x + 0.5 - e, y + 0.5 - f
              distance = Math.hypot((across * b[1] - down * b[0]) / area, (down * a[0] - across * a[1]) / area)
              expect(alpha).to eq(distance < 1 ? 255 : 0), "#{mode} #{calls} #{[x, y]}" if (distance - 1).abs > 0.14
            end
          end
        end
      end
      expect([[0, 5], [5, 0], [-3, 5]].map { |size| covered(sketch { ellipse(10, 10, *size) }) }).to eq([{}] * 3)
    end

    it "outlines ellipses within half a pixel, without gaps" do
      [[4, 3, 30, 22], [10, 10, 3, 3], [-10, -10, 60, 50]].each do |x, y, width, height|
        pixels = covered(sketch { no_fill; ellipse(x, y, width, height) }).flat_map { |row, columns| columns.map { |column| [column, row] } }
        middle = [x + width / 2.0, y + height / 2.0]
        pixels.each do |column, row|
          across, down = (column - middle[0]) / (width / 2.0), (row - middle[1]) / (height / 2.0)
          # The distance from the ellipse is about the value divided by its slope.
          value = across**2 + down**2 - 1
          slope = 2 * Math.hypot(across / (width / 2.0), down / (height / 2.0))
          expect(value.abs / slope).to be < 1.1
        end
        full = pixels.count { |column, row| pixels.count { |other_x, other_y| (other_x - column).abs <= 1 && (other_y - row).abs <= 1 } >= 3 }
        expect(full).to be >= pixels.length - 6
      end
    end

    it "rounds the corners of rectangles by their radii" do
      # Top left, top right, bottom right, and bottom left.
      [[5], [2, 9, 0, 6], [100]].each do |radii|
        [[1, 1], [-1, 1]].each do |flip, _|
          drawn = sketch { no_stroke; translate(20, 15); scale(flip, 1); rect(-15.5, -10.5, 31, 21, *radii) }
          each = (radii * 4).first(4).map { |radius| [radius, 10.5].min }
          alphas(drawn).each_with_index do |row, y|
            row.each_with_index do |alpha, x|
              across, down = (x + 0.5 - 20) * flip, y + 0.5 - 15
              radius = each[down.negative? ? (across.negative? ? 0 : 1) : (across.negative? ? 3 : 2)]
              beyond = [across.abs - (15.5 - radius), down.abs - (10.5 - radius)].map { |value| [value, 0].max }
              distance = across.abs > 15.5 || down.abs > 10.5 ? 9 : Math.hypot(*beyond) - radius
              distance = -9 if radius.zero? && across.abs < 15.5 && down.abs < 10.5
              expect(alpha).to eq(distance.negative? ? 255 : 0), "#{radii} #{[x, y]}" if distance.abs > 0.25
            end
          end
        end
      end
      expect(covered(sketch { no_stroke; rect_mode(:center); rect(20, 15, 10, 6, 0, 0, 0, 0) })).to eq((12..17).to_h { |y| [y, (15..24).to_a] })
      expect(covered(sketch { no_stroke; square(3, 4, 5) })).to eq((4..8).to_h { |y| [y, (3..7).to_a] })
      expect(covered(sketch { no_stroke; rect(3, 4, 5, 3, -2) })).to eq((4..6).to_h { |y| [y, (3..7).to_a] })
      expect { sketch { rect(0, 0, 5, 5, 1, 2) } }.to raise_error(ArgumentError, "rect needs one radius, or one for each of the four corners")
    end

    it "fills the part of an ellipse between two angles" do
      quarter = Math::PI / 2
      { [0.3, 2.5] => 2.2, [-quarter, quarter] => 2 * quarter, [2.5, 0.3] => -2.2, [1, 40] => 4 * quarter, [1, -40] => -4 * quarter }.each do |(from, to), sweep|
        %i[pie chord open].each do |mode|
          drawn = sketch { no_stroke; arc(20, 15, 32, 24, from, to, mode) }
          alphas(drawn).each_with_index do |row, y|
            row.each_with_index do |alpha, x|
              across, down = (x + 0.5 - 20) / 16, (y + 0.5 - 15) / 12
              low, high = [from, from + sweep].minmax
              turn = (Math.atan2(down, across) - low) % (2 * Math::PI)
              # The corner of the chord is where the pie and the circle around it meet.
              chord = Math.cos(Math.atan2(down, across) - (low + high) / 2) * Math.hypot(across, down) - Math.cos((high - low) / 2)
              edge = mode == :pie ? [turn, high - low - turn, 2 * Math::PI - turn].map(&:abs).min * Math.hypot(across, down) : chord.abs
              next if (Math.hypot(across, down) - 1).abs < 0.12 || edge < 0.1

              part = mode == :pie ? turn < high - low : chord.positive?
              expect(alpha).to eq(part && Math.hypot(across, down) < 1 ? 255 : 0), "#{mode} #{[from, to]} #{[x, y]}"
            end
          end
        end
      end
      expect { sketch { arc(0, 0, 1, 1, 0, 1, :closed) } }.to raise_error(ArgumentError, "arc mode must be :open, :chord, or :pie")
      # Only the outline of an open arc has no chord.
      ends = %i[open chord pie].map { |mode| alphas(sketch { no_fill; arc(20, 15, 32, 24, 0, Math::PI, mode) })[15][10..30].sum }
      expect(ends).to eq([0, 21 * 255, 21 * 255])
    end

    it "draws opaque rectangles like any other shape" do
      random = Random.new(9)
      20.times do
        place = [random.rand(-9..38), random.rand(-9..28), random.rand(1..20), random.rand(1..20)].map { |value| value + [0, 0.25, 0.5, 0.75].sample(random: random) }
        flip = [[1, 1], [-1, 1], [1, -2], [0.5, 1.5]].sample(random: random)
        corners = [[place[0], place[1]], [place[0] + place[2], place[1]], [place[0] + place[2], place[1] + place[3]], [place[0], place[1] + place[3]]]
        [[true, false], [false, true], [true, true]].each do |filled, outlined|
          one, two = %i[rect quad].map do |name|
            sketch do
              fill(filled ? "#ff0000" : "#00000000")
              filled ? fill(255, 0, 0) : no_fill
              outlined ? stroke(0, 0, 255) : no_stroke
              translate(flip[0].negative? ? 30 : 0, flip[1].negative? ? 28 : 0)
              scale(*flip)
              name == :rect ? rect(*place) : quad(*corners.flatten)
            end
          end
          expect(one.canvas.bytes).to eq(two.canvas.bytes)
        end
      end
    end

    it "passes the points of curves" do
      ends = [4, 26, 2, -10, 40, 5, 36, 24]
      place = lambda do |t|
        # De Casteljau: the middle of the middles, for any share.
        points = ends.each_slice(2).to_a
        points = points.each_cons(2).map { |from, to| from.zip(to).map { |one, other| one + (other - one) * t } } while points.length > 1
        points.first
      end
      helper = sketch
      [0, 0.2, 0.5, 0.9, 1].each do |t|
        expect(helper.bezier_point(*ends, t)).to match(place.call(t).map { |value| be_within(1e-9).of(value) })
        before, after = place.call([t - 1e-4, 0].max), place.call([t + 1e-4, 1].min)
        expect(helper.bezier_angle(*ends, t)).to be_within(1e-3).of(Math.atan2(after[1] - before[1], after[0] - before[0]))
      end
      drawn = covered(sketch { no_fill; bezier(*ends) }).flat_map { |y, columns| columns.map { |x| [x, y] } }
      curve = (0..400).map { |step| place.call(step / 400.0) }
      expect(drawn.map { |x, y| curve.map { |cx, cy| Math.hypot(cx - x, cy - y) }.min }.max).to be < 1.0
      expect(curve.map { |cx, cy| drawn.map { |x, y| Math.hypot(cx - x, cy - y) }.min }.max).to be < 1.0

      # A quadratic curve is the same as a cubic one whose controls lie two thirds of the way to its own.
      shape = ->(&vertices) { sketch { no_fill; begin_shape; vertex(4, 26); instance_eval(&vertices); end_shape(close: false) } }
      expect(shape.call { quadratic_vertex(16, -4, 37, 23) }.canvas.bytes).to eq(shape.call { bezier_vertex(12, 6, 23, 5, 37, 23) }.canvas.bytes)
      # A curve through points runs from the second to the third, in the direction of their neighbors.
      through = sketch { no_fill; begin_shape; [[4, 0], [4, 26], [36, 24], [36, 12]].each { |x, y| curve_vertex(x, y) }; end_shape(close: false) }
      expect(through.canvas.bytes).to eq(shape.call { bezier_vertex(4 + 32 / 6.0, 26 + 24 / 6.0, 36 - 32 / 6.0, 24 + 14 / 6.0, 36, 24) }.canvas.bytes)
    end

    it "keeps lines in place that go on far outside of the canvas" do
      { [-200_000, 5, 300_000, 5] => ->(x, y) { y == 5 }, [12, -50_000, 12, 70_000] => ->(x, y) { x == 12 }, [-100_000, -100_000, 100_000, 100_000] => ->(x, y) { x == y },
        [-20_000, 40_000, 20_000, -40_000] => nil, [50_000, 5, 60_000, 5] => ->(*) { false }, [5, -60_000, 5, -50_000] => ->(*) { false }, [-60_000, -5, 60_000, -5] => ->(*) { false } }.each do |ends, rule|
        [false, true].each do |dashed|
          drawn = sketch { stroke_dash(1_000_000, 1e-9) if dashed; line(*ends) }
          rule ||= ->(x, y) { (2 * x + y).abs <= 1 }
          pixels = covered(drawn).flat_map { |y, columns| columns.map { |x| [x, y] } }
          expected = 30.times.flat_map { |y| 40.times.select { |x| rule.call(x, y) }.map { |x| [x, y] } }
          ends[1] == 40_000 ? expect(pixels - expected).to(be_empty) : expect(pixels).to(eq(expected))
        end
      end
      expect(covered(sketch { stroke_weight(9); line(-50_000, -3, 50_000, -3) }).keys).to eq([0, 1])
    end
  end

  describe "with smooth" do
    # The share of a pixel that a shape covers, measured on four lines.
    def share(x, y)
      16.times.sum { |index| yield(x + (index + 0.5) / 16, y + 0.125) ? 1 : 0 } + [0.375, 0.625, 0.875].sum { |down| 16.times.sum { |index| yield(x + (index + 0.5) / 16, y + down) ? 1 : 0 } }
    end

    def compare(drawn, &rule)
      alphas(drawn).each_with_index do |row, y|
        row.each_with_index { |alpha, x| expect(alpha).to be_within(14).of(share(x, y, &rule) * 255 / 64.0), "#{[x, y]}: #{alpha}" }
      end
    end

    it "covers each pixel by the part of it that lies in a shape" do
      points, hole = [[2.3, 3.1], [27.8, -2.4], [31.2, 17.7], [11.5, 25.3]], [[14, 6], [20, 9.5], [12.2, 14]]
      transforms.values_at(0, 2, 5).each do |calls|
        drawn = sketch(30, 20) do
          smooth
          no_stroke
          calls.each { |call| public_send(*call) }
          begin_shape
          points.each { |x, y| vertex(x, y) }
          begin_contour
          hole.each { |x, y| vertex(x, y) }
          end_shape
        end
        outlines = [points, hole].map { |outline| outline.map { |point| moved(point, calls) } }
        compare(drawn) { |x, y| inside?(x, y, outlines) }
      end
    end

    it "covers each pixel by the part of it that lies in a line" do
      { [3.2, 4.1, 25.3, 14.7] => 5, [24, 2, 9, 17] => 4, [12, -3, 14, 26] => 7, [15, 9, 15, 9] => 11, [4, 10, 25, 10] => 2.6 }.each do |(x1, y1, x2, y2), weight|
        # Lines with an odd weight lie on the middle of a pixel.
        shift = weight.round.odd? ? 0.5 : 0
        length = Math.hypot(x2 - x1, y2 - y1)
        across, down = length.zero? ? [1, 0] : [(x2 - x1) / length, (y2 - y1) / length]
        place = ->(x, y) { [(x - x1 - shift) * across + (y - y1 - shift) * down, (y - y1 - shift) * across - (x - x1 - shift) * down] }
        [[x1, y1, x2, y2], [x2, y2, x1, y1]].each do |ends|
          compare(sketch(30, 20) { smooth; stroke_weight(weight); line(*ends) }) do |x, y|
            along, beside = place.call(x, y)
            Math.hypot([0 - along, along - length, 0].max, beside) < weight / 2.0
          end
          compare(sketch(30, 20) { smooth; stroke_weight(weight); stroke_cap(:square); line(*ends) }) do |x, y|
            along, beside = place.call(x, y)
            along.between?(-weight / 2.0, length + weight / 2.0) && beside.abs < weight / 2.0
          end
        end
      end
    end

    it "covers ellipses, also when they are turned" do
      transforms.values_at(0, 2, 5).each do |calls|
        right, down, middle = [[24, 9], [14, 15], [14, 9]].map { |point| moved(point, calls) }
        a, b = [right, down].map { |point| point.zip(middle).map { |one, other| one - other } }
        area = (a[0] * b[1] - a[1] * b[0]).to_f
        drawn = sketch(30, 20) { smooth; no_stroke; calls.each { |call| public_send(*call) }; ellipse(4, 3, 20, 12) }
        distance = ->(x, y) { Math.hypot(((x - middle[0]) * b[1] - (y - middle[1]) * b[0]) / area, ((y - middle[1]) * a[0] - (x - middle[0]) * a[1]) / area) }
        # The edge lies at most an eighth of a pixel inside of the ellipse.
        inner = 1 - 0.125 * [Math.hypot(*a), Math.hypot(*b)].max / area.abs
        alphas(drawn).each_with_index do |row, y|
          row.each_with_index { |alpha, x| expect(alpha).to be_between(*[inner, 1].zip([-14, 14]).map { |edge, more| share(x, y) { |across, below| distance.call(across, below) < edge } * 255 / 64.0 + more }) }
        end
      end
    end
  end

  it "mixes every pair of colors as the blend modes say" do
    mixes = {
      blend: ->(_, above) { above }, multiply: ->(below, above) { below * above }, screen: ->(below, above) { below + above - below * above }, lightest: ->(below, above) { [below, above].max },
      darkest: ->(below, above) { [below, above].min }, difference: ->(below, above) { (below - above).abs }, subtract: ->(below, above) { [below - above, 0].max }
    }
    random = Random.new(2)
    pairs = Array.new(60) { [Array.new(4) { random.rand(256) }, Array.new(4) { random.rand(256) }] } + [[[10, 20, 30, 0], [1, 2, 3, 4]], [[1, 2, 3, 255], [9, 8, 7, 0]]]
    # Opaque below, and as it comes.
    pairs += pairs.first(30).map { |below, above| [[*below.first(3), 255], above] }
    mixes.each do |mode, mix|
      pairs.each do |below, above|
        next if below.last.zero? && above.last.zero?

        drawn = sketch(1, 1) { set(0, 0, below); no_stroke; blend_mode(mode); fill(*above); rect(0, 0, 1, 1) }
        cover, under = above.last / 255.0, below.last / 255.0
        total = cover + under - cover * under
        # Where the canvas is empty, the color stays as it is. Subtracting is stronger than its opacity on what is there.
        wanted = below.first(3).zip(above).map do |one, other|
          one, other = one / 255.0, other / 255.0
          mixed = mode == :subtract ? [one - other * cover, 0].max * under : ((1 - cover) * one + cover * mix.call(one, other)) * under
          total.zero? ? 0 : (cover * (1 - under) * other + mixed) / total * 255
        end
        color = drawn.get(0, 0)
        # A faint color has few steps.
        expect(color).to match([*wanted.map { |value| be_within(1.01 + (total < 0.99 ? 128 / (total * 255) : 0)).of(value) }, be_within(1).of(total * 255)]), "#{mode} #{below} #{above} #{color}"
      end
    end
    pairs.each do |below, above|
      next if below.last.zero? || above.last.zero?

      added = sketch(1, 1) { set(0, 0, below); no_stroke; blend_mode(:add); fill(*above); rect(0, 0, 1, 1) }.get(0, 0)
      total = [below.last + above.last, 255].min
      expect(added).to match([*below.first(3).zip(above).map { |one, other| be_within(1).of([(one * below.last + other * above.last) / total.to_f, 255].min) }, total])
      removed = sketch(1, 1) { set(0, 0, below); no_stroke; blend_mode(:remove); fill(*above); rect(0, 0, 1, 1) }.get(0, 0)
      rest = below.last * (255 - above.last) / 255.0
      expect(removed.last).to be_within(0.51).of(rest)
      expect(removed.first(3)).to eq(removed.last.zero? ? [0, 0, 0] : below.first(3))
    end
  end

  it "reads colors by their hue, saturation, and brightness" do
    # Every channel follows the same trapezoid along the hue, a third of the circle apart.
    channel = ->(hue, saturation, brightness, shift) { k = (shift + hue / 60.0) % 6; brightness - brightness * saturation * [k, 4 - k, 1].min.clamp(0, 1) }
    helper = sketch { color_mode(:hsb, 360, 100, 50, 10) }
    [0, 25, 60, 100, 120, 170, 200, 240, 290, 330, 359, 360, 400, -30].product([0, 40, 100, 150], [0, 20, 50, 80]).each do |hue, saturation, brightness|
      wanted = [5, 3, 1].map { |shift| (channel.call(hue, [saturation / 100.0, 1].min, [brightness / 50.0, 1].min, shift) * 255) }
      color = helper.color(hue, saturation, brightness, 5)
      expect([color[1, 6]].pack("H*").bytes).to match(wanted.map { |value| be_within(0.5001).of(value) })
      expect(color[7, 2]).to eq("80")
    end
    expect([helper.color(25), helper.color(25, 5)]).to eq(["#808080ff", "#80808080"])
    rgb = sketch { color_mode(:rgb, 10, 20, 40, 2) }
    expect([rgb.color(5, 5, 10), rgb.color(20, -3, 40, 1), rgb.color("#010203"), rgb.color("#010203", 1), rgb.color(:red), rgb.color([1, 2, 4])])
      .to eq(%w[#804040ff #ff00ff80 #010203ff #01020380 #ff0000ff #1a1a1aff])
    expect(sketch { color_mode(:rgb, 10) }.color(5, 5, 10)).to eq("#8080ffff")
    expect(sketch { color_mode }.color(5, 5, 10, 20)).to eq("#05050a14")
    [[], [1, 2, 3, 4, 5]].each { |channels| expect { helper.color(*channels) }.to raise_error(ArgumentError, "color needs 1 to 4 channels") }
    expect { helper.color_mode(:cmyk) }.to raise_error(ArgumentError, "color mode must be :rgb or :hsb")
    [[0], [1, -1], [1, 1, 1, Float::INFINITY]].each { |ranges| expect { helper.color_mode(:rgb, *ranges) }.to raise_error(ArgumentError, "color ranges must be finite and positive") }
  end

  it "makes the same noise in every version" do
    # The well-known hash of shaders, whose fraction looks random.
    corner = ->(x, y, z, seed) { (Math.sin(x * 12.9898 + y * 78.233 + z * 37.719 + seed * 0.12345) * 43_758.5453) % 1 }
    ease = ->(share) { (3 - 2 * share) * share**2 }
    smooth = lambda do |x, y, z, seed|
      [0, 1].product([0, 1], [0, 1]).sum do |offsets|
        weight = [x, y, z].zip(offsets).map { |value, offset| offset == 1 ? ease.call(value - value.floor) : 1 - ease.call(value - value.floor) }.inject(:*)
        weight.zero? ? 0 : weight * corner.call(x.floor + offsets[0], y.floor + offsets[1], z.floor + offsets[2], seed)
      end
    end
    [0, 7, -12_345].each do |seed|
      helper = sketch { noise_seed(seed) }
      [[0, 0, 0], [3, 4, 0], [0.25, 0, 0], [2.5, -1.75, 0], [-0.3, 8.6, 2], [1.1, 2.2, 3.3], [5, 0, 0.5]].each do |x, y, z|
        expect(helper.noise(x, y, z)).to be_within(1e-9).of(smooth.call(x, y, z, seed))
        helper.noise_detail(3, 0.25)
        octaves = [1, 0.25, 0.0625].each_with_index.sum { |strength, octave| strength * smooth.call(x * 2**octave, y * 2**octave, z * 2**octave, seed) } / 1.3125
        expect(helper.noise(x, y, z)).to be_within(1e-9).of(octaves)
        helper.noise_detail(1)
      end
      expect([helper.noise(1.3), helper.noise(1.3, 2.4)]).to eq([helper.noise(1.3, 0, 0), helper.noise(1.3, 2.4, 0)])
    end
    helper = sketch
    [[0, 0.5], [17, 0.5], [2, -0.1], [2, 1.1]].each { |values| expect { helper.noise_detail(*values) }.to raise_error(ArgumentError, "noise detail needs 1 to 16 octaves and a falloff between 0 and 1") }
    [[1, 0], [16, 1]].each { |values| expect { helper.noise_detail(*values) }.not_to raise_error }
  end

  it "changes colors along a line or around a point" do
    red, blue, clear = [255, 0, 0, 255], [0, 0, 255, 255], [0, 255, 0, 0]
    mixed = lambda do |colors, share|
      place = share.clamp(0, 1) * (colors.length - 1)
      from = [place.floor, colors.length - 2].min
      colors[from].zip(colors[from + 1]).map { |one, other| one + (other - one) * (place - from) }
    end
    lines = { linear: ->(x, y) { ((x - 5) * 20 + (y - 4) * 10) / 500.0 }, radial: ->(x, y) { Math.hypot(x - 15, y - 10) / 12 } }
    [[red, blue], [red, clear, blue]].each do |colors|
      lines.each do |kind, share|
        [[], [[:translate, 6, -3], [:rotate, 0.4], [:scale, 1.5, 0.75]]].each do |calls|
          drawn = sketch do
            no_stroke
            calls.each { |call| public_send(*call) }
            fill(kind == :linear ? linear_gradient(5, 4, 25, 14, *colors) : radial_gradient(15, 10, 12, *colors))
            rect(-90, -90, 200, 200)
          end
          # The place of a pixel before the calls.
          back = lambda do |x, y|
            x, y = x - 6, y + 3
            [(x * Math.cos(0.4) + y * Math.sin(0.4)) / 1.5, (y * Math.cos(0.4) - x * Math.sin(0.4)) / 0.75]
          end
          30.times.to_a.product(40.times.to_a).each do |y, x|
            place = calls.empty? ? [x + 0.5, y + 0.5] : back.call(x + 0.5, y + 0.5)
            wanted = mixed.call(colors, share.call(*place))
            expect(drawn.get(x, y)).to match(wanted.map { |value| be_within(1.6).of(value) }) unless wanted.last < 2
          end
        end
        whole = sketch { translate(9, 9); background(kind == :linear ? linear_gradient(5, 4, 25, 14, *colors) : radial_gradient(15, 10, 12, *colors)) }
        expect([[0, 0], [20, 10], [39, 29]].map { |x, y| whole.get(x, y) }).to match([[0, 0], [20, 10], [39, 29]].map { |x, y| mixed.call(colors, share.call(x + 0.5, y + 0.5)).map { |value| be_within(1.6).of(value) } })
      end
    end
  end

  it "places the pixels of turned and scaled pictures" do
    random = Random.new(6)
    picture = Tessel::Image.from_rgba(5, 4, Array.new(20) { [random.rand(256), random.rand(256), random.rand(256), 255] }.flatten.pack("C*"))
    [[[:translate, 12, 3], [:rotate, 0.6], [:scale, 3, 2]], [[:translate, 30, 4], [:scale, -4, 5]], [[:translate, 8, 25], [:rotate, -Math::PI / 2], [:scale, 4]], [[:translate, 4, 4], [:shear_x, 0.5], [:shear_y, 0.2], [:scale, 5]]].each do |calls|
      %i[corner center].each do |mode|
        drawn = sketch { calls.each { |call| public_send(*call) }; image_mode(mode); image(picture, 1, 0.5) }
        origin, right, down = [[0, 0], [1, 0], [0, 1]].map { |point| moved(point, calls) }
        a, b = right.zip(origin).map { |one, other| one - other }
        c, d = down.zip(origin).map { |one, other| one - other }
        area = a * d - b * c
        30.times.to_a.product(40.times.to_a).each do |y, x|
          across, below = x + 0.5 - origin[0], y + 0.5 - origin[1]
          u = (d * across - c * below) / area - (mode == :corner ? 1 : 1 - 2.5)
          v = (a * below - b * across) / area - (mode == :corner ? 0.5 : 0.5 - 2)
          next if [u, v].any? { |value| (value - value.round).abs < 1e-6 }

          expect(drawn.get(x, y)).to eq((0...5).cover?(u.floor) && (0...4).cover?(v.floor) ? picture[u.floor, v.floor] : [0, 0, 0, 0])
        end
      end
    end
  end

  it "draws dashes as long as they say, on any path" do
    # A long line at the height of 10, with thin dashes and thick ones.
    { [[6, 4], 0, 1] => [6, 4], [[6, 4], 2.0, 1] => [6, 4], [[3, 2, 7], 0, 1] => [3, 2, 7, 3, 2, 7], [[8, 6], 5, 4] => [8, 6], [[2, 9], 0, 6] => [2, 9] }.each do |(lengths, offset, weight), pattern|
      drawn = sketch(200, 20) { smooth; stroke_weight(weight); stroke_cap(:round); stroke_dash(*lengths, offset: offset); line(20, 10, 180, 10) }
      row = alphas(drawn)[10]
      total = pattern.sum
      (24..176).each do |x|
        place = (x + 0.5 - (weight.odd? ? 0.5 : 0) - 20 + offset) % total
        starts = pattern.each_slice(2).inject([[], 0]) { |(list, at), (dash, gap)| [[*list, [at, at + dash]], at + dash + gap] }.first
        # The brush makes a dash shorter than itself as long as the brush.
        starts = starts.map { |from, to| to - from < weight ? [(from + to - weight) / 2.0, (from + to + weight) / 2.0] : [from, to] }
        near = starts.flat_map { |from, to| [from, to, from + total, to - total] }.map { |edge| (place - edge).abs }.min
        next if near < 1.6

        on = starts.any? { |from, to| place.between?(from, to) || (place + total).between?(from, to) || (place - total).between?(from, to) }
        expect(row[x]).to eq(on ? 255 : 0), "#{lengths} #{offset} #{weight} at #{x}: #{row[x]}"
      end
    end
    { [0, 3] => "stroke_dash needs positive lengths", [3, -1] => "stroke_dash needs positive lengths", [Float::INFINITY] => "stroke_dash needs positive lengths" }.each { |lengths, message| expect { sketch { stroke_dash(*lengths) } }.to raise_error(ArgumentError, message) }
    expect { sketch { stroke_dash(3, offset: Float::NAN) } }.to raise_error(ArgumentError, "stroke_dash offset must be finite")
  end
end
