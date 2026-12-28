# frozen_string_literal: true

require "tessel"
require "tempfile"

require_relative "gesso/version"

module Gesso
  class Error < StandardError; end

  class Sketch
    include Math # sin, cos, atan2, sqrt, and so on

    # Tessel reads a packed color whose first byte is "#" as hexadecimal text, so colors stay unpacked here.
    Paint = Struct.new(:to_bytes) do
      def blend = to_bytes[3] == 255 ? :copy : :alpha
    end
    # Colors that change over the canvas. The block returns the place of a point in the sketch, from 0 for the first color to 1 for the last.
    class Gradient
      # Neighboring colors differ by at most 255 levels.
      STEPS = 255

      # Text has one color, the first. Gradients with the same key are equal.
      attr_reader :to_bytes, :key

      def initialize(colors, *key, &place)
        raise ArgumentError, "a gradient needs at least two colors" if colors.length < 2

        @colors = colors
        @key = [*key, colors]
        @to_bytes = colors.first
        @place = place
        @last = (colors.length - 1) * STEPS
        @ramp = []
      end

      def blend = :gradient

      # The packed colors of a row of pixels. The matrix leads from the sketch to the canvas.
      def row(first, last, row, matrix)
        a, b, c, d, e, f = matrix
        determinant = (a * d - b * c).to_f
        down = row + 0.5 - f
        (first..last).map do |column|
          across = column + 0.5 - e
          place = @place.call((d * across - c * down) / determinant, (a * down - b * across) / determinant)
          index = place <= 0 ? 0 : (place >= 1 ? @last : (place * @last).round)
          @ramp[index] ||= mix(index)
        end
      end

      private

      def mix(index)
        part, step = index.divmod(STEPS)
        from = @colors[part]
        to = @colors[part + 1] || from
        from.zip(to).map { |below, above| below + ((above - below) * step).fdiv(STEPS).round }.pack("C4").unpack1("N")
      end
    end
    # Four bytes each, so the images of recent labels take at most 16 MB, and so do scaled and tinted images.
    IMAGE_CACHE_PIXELS = 4_194_304
    # Noise adds the seed to the position, and a Float would round the position away next to a larger seed.
    NOISE_SEEDS = 1 << 32
    # Every block mixes a channel of the opaque canvas with the same channel of a color and the opacity of that color.
    BLEND_MODES = {
      blend: nil,
      add: ->(below, above, alpha) { [below + (above * alpha + 127) / 255, 255].min },
      subtract: ->(below, above, alpha) { [below - (above * alpha + 127) / 255, 0].max },
      multiply: ->(below, above, alpha) { below - (below * (255 - above) * alpha + 32_512) / 65_025 },
      screen: ->(below, above, alpha) { below + ((255 - below) * above * alpha + 32_512) / 65_025 },
      lightest: ->(below, above, alpha) { above > below ? below + ((above - below) * alpha + 127) / 255 : below },
      darkest: ->(below, above, alpha) { above < below ? below - ((below - above) * alpha + 127) / 255 : below },
      difference: ->(below, above, alpha) { ((above - below).abs * alpha + below * (255 - alpha) + 127) / 255 },
      remove: nil # Only takes opacity away and keeps the color.
    }.freeze
    # The number of vertices that draw one part of a shape, and the number of new ones that draw the next part.
    SHAPE_KINDS = { points: [1, 1], lines: [2, 2], triangles: [3, 3], triangle_strip: [3, 1], triangle_fan: [3, 1], quads: [4, 4], quad_strip: [4, 2] }.freeze
    # The bytes from which a blend mode changes all pixels at once. Its tables take longer than a few pixels.
    MIXED_AT_ONCE = 2048
    # Smooth shapes measure how much of a pixel they cover on this number of lines.
    SAMPLES = 4
    # A curve far larger than the canvas would otherwise need millions of points.
    CURVE_POINTS = 10_000
    # Lines are cut off this many pixels outside of the canvas.
    FAR_OUTSIDE = 10_000
    private_constant :CURVE_POINTS, :FAR_OUTSIDE, :Paint, :Gradient, :IMAGE_CACHE_PIXELS, :NOISE_SEEDS, :BLEND_MODES, :SHAPE_KINDS, :MIXED_AT_ONCE, :SAMPLES

    attr_reader :canvas, :width, :height, :frame_count, :mouse_x, :mouse_y, :mouse_button, :key

    # A copy of the canvas, for gems that take such objects as images.
    def to_image = @canvas.dup

    def initialize(width: 640, height: 480, seed: Random.new_seed)
      @width = width
      @height = height
      @canvas = Tessel::Image.new(width, height)
      @random = Random.new(seed)
      @noise_seed = seed.remainder(NOISE_SEEDS)
      @noise_detail = [1, 0.5]
      @frame_count = 0
      @mouse_x = @mouse_y = 0
      @pmouse_x = @pmouse_y = 0
      @frame_mouse = [0, 0]
      @pressed = false
      @held_keys = {}
      @fill = Paint.new([255, 255, 255, 255])
      @stroke = Paint.new([0, 0, 0, 255])
      @color_mode = :rgb
      @color_ranges = [255.0, 255.0, 255.0, 255.0]
      @rect_mode = :corner
      @ellipse_mode = :corner
      @image_mode = :corner
      @fill_enabled = true
      @stroke_enabled = true
      @stroke_weight = 1
      @stroke_cap = :round
      @stroke_dash = nil
      @dash_offset = 0.0
      @stroke_join = :round
      @blend_mode = :blend
      @smooth = false
      @text_align = [:left, :top]
      @tint = nil
      @matrix = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]
      @matrices = []
      @draw_block = nil
      @setup_block = nil
      @setup_ran = false
      @looping = true
      @redraw = false
      @handlers = Hash.new { |hash, key| hash[key] = [] }
      @ui_events = []
      @window_settings = {}
      @title = "gesso"
      @background = nil
      @warned_of_characters = false
      @shader_cache = {}
      @mix_tables = {}
      @prepared_images = {}
      @prepared_pixels = 0
      @text_images = {}
      @text_image_pixels = 0
    end

    def size(width, height)
      width = Integer(width)
      height = Integer(height)
      raise ArgumentError, "size must be positive" unless width.positive? && height.positive?
      @width, @height = width, height
      @canvas = Tessel::Image.new(width, height)
      @pixels = nil
    end

    def setup(&block) = (@setup_block = block)
    def draw(&block) = (@draw_block = block)
    def gui(&block) = (@gui_block = block)

    def prepare!
      return self if @setup_ran

      @setup_ran = true
      @setup_block&.call
      self
    end
    def shader_background(name = nil, &block)
      raise ArgumentError, "shader_background requires a block" unless block

      require "rlsl"
      key = name || block.source_location
      shader = (@shader_cache[key] ||= begin
        builder = RLSL::ShaderBuilder.new(:"gesso_#{@shader_cache.length}")
        builder.uniforms { float :time; vec4 :mouse }
        builder.fragment(&block)
        builder.compile_and_load
      end)
      buffer = "\0".b * (@width * @height * 4)
      shader.render(buffer, @width, @height, time: millis / 1000.0, mouse: [@mouse_x.to_f, (@height - @mouse_y).to_f, 0.0, 0.0])
      # rlsl writes opaque BGRA, which reads as ARGB in little-endian integers. One byte further, big-endian
      # ARGB reads as RGBA with the alpha of the next pixel, which is the same.
      rgba = buffer.unpack("V*").pack("N*").byteslice(1..) << 255
      @canvas = Tessel::Image.from_rgba(@width, @height, rgba)
    end
    def key_pressed(&block) = @handlers[:key_pressed] << block
    def key_released(&block) = @handlers[:key_released] << block
    def mouse_pressed(&block) = @handlers[:mouse_pressed] << block
    def mouse_released(&block) = @handlers[:mouse_released] << block
    def mouse_moved(&block) = @handlers[:mouse_moved] << block
    def mouse_dragged(&block) = @handlers[:mouse_dragged] << block
    def mouse_wheel(&block) = @handlers[:mouse_wheel] << block

    # Names the native window. Set it before the first frame.
    def title(text = nil)
      return @title unless text

      @title = text.to_s
    end

    # Draws only one frame, and then only after a call to redraw or while a gui control is used.
    def no_loop(enabled = true) = (@looping = !enabled)
    def redraw = (@redraw = true)

    # Take effect in a native window. Rendering to images and the browser ignore them.
    def full_screen(enabled = true) = (@window_settings[:fullscreen] = enabled)
    def cursor = (@window_settings[:cursor_visible] = true)
    def no_cursor = (@window_settings[:cursor_visible] = false)

    def apply_window_settings(window)
      @window = window
      @window_settings.each do |name, value|
        raise Error, "full_screen, cursor, and no_cursor require an rbgl version newer than 1.0.2" unless window.respond_to?(:"#{name}=")

        window.public_send(:"#{name}=", value)
      end
      @window_settings.clear
    end

    def frame
      prepare!
      if still?
        record_gif_frame
        return @canvas
      end
      @redraw = false
      reset_matrix
      @matrices.clear
      @pmouse_x, @pmouse_y = @frame_mouse
      @frame_mouse = [@mouse_x, @mouse_y]
      @draw_block&.call
      if @gui_block
        require "twiddle"
        require "glyphic"
        @ui ||= Twiddle::Context.new(font: Glyphic.default, **clipboard_option)
        @ui.frame(events: @ui_events) { |context| @gui_block.call(context) }
        @ui.render(@canvas)
        @ui_events.clear
      end
      @frame_count += 1
      record_gif_frame
      @canvas
    end

    # Tells whether nothing will change on the canvas before the next event or call to redraw.
    def idle? = still? && @gif_recorder.nil?

    def handle(event)
      type = event[:type]&.to_sym
      # X11 reports each wheel step as a press and a release of buttons 4 to 7.
      return if %i[mouse_press mouse_release].include?(type) && (4..7).cover?(event[:button])

      @ui_events << event if @gui_block
      if %i[mouse_move mouse_press mouse_release].include?(type) && event[:x] && event[:y]
        @pmouse_x, @pmouse_y, @mouse_x, @mouse_y = @mouse_x, @mouse_y, event[:x], event[:y]
      end
      case type
      when :mouse_move
        @handlers[:mouse_moved].each(&:call)
        @handlers[:mouse_dragged].each(&:call) if @pressed
      when :mouse_press
        @gui_pressed = over_gui? unless @pressed || @gui_pressed
        return if @gui_pressed

        @pressed = true
        @mouse_button = event[:button_name] || event[:button]
        @handlers[:mouse_pressed].each(&:call)
      when :mouse_release
        return @gui_pressed = false if @gui_pressed

        @pressed = false
        @mouse_button = event[:button_name] || event[:button]
        @handlers[:mouse_released].each(&:call)
      when :scroll then @handlers[:mouse_wheel].each { |handler| handler.call(event[:dy].to_f) } unless over_gui?
      when :key_press
        return if @ui&.wants_keyboard?

        @held_keys[@key = event[:key]] = true
        @handlers[:key_pressed].each(&:call)
      when :key_release then @held_keys.delete(@key = event[:key]); @handlers[:key_released].each(&:call)
      when :blur
        @held_keys.clear
        @gui_pressed = false
      end
    end

    # An image is stretched to the size of the canvas.
    def background(*args)
      if args.length == 1 && picture?(args.first)
        return @canvas.blit(prepared(picture(args.first), @width, @height, nil), 0, 0, blend: :copy)
      end
      color = paint(*args)
      return @canvas.clear(color) unless color.is_a?(Gradient)

      # Most sketches draw the same background in every frame.
      key = [@width, @height, color.key]
      unless @background&.first == key
        rows = @height.times.flat_map { |row| color.row(0, @width - 1, row, [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]) }
        @background = [key, Tessel::Image.from_rgba(@width, @height, rows.pack("N*"))]
      end
      @canvas.blit(@background.last, 0, 0, blend: :copy)
    end

    # The colors change from the first point to the second one, and stay the same beyond them.
    def linear_gradient(x1, y1, x2, y2, *colors)
      across, down = x2 - x1, y2 - y1
      length = (across * across + down * down).to_f
      raise ArgumentError, "a gradient needs two different points" unless length.finite? && length.positive?

      Gradient.new(colors.map { |color| paint(color).to_bytes }, :linear, x1, y1, x2, y2) { |x, y| ((x - x1) * across + (y - y1) * down) / length }
    end

    # The colors change from the center to the radius, and stay the same beyond it.
    def radial_gradient(x, y, radius, *colors)
      raise ArgumentError, "a gradient needs a positive radius" unless radius.to_f.finite? && radius.positive?

      Gradient.new(colors.map { |color| paint(color).to_bytes }, :radial, x, y, radius) { |column, row| Math.hypot(column - x, row - y) / radius }
    end

    def color_mode(mode = :rgb, max1 = 255, max2 = max1, max3 = max1, max_alpha = 255)
      mode = mode.to_sym
      raise ArgumentError, "color mode must be :rgb or :hsb" unless %i[rgb hsb].include?(mode)
      ranges = [max1, max2, max3, max_alpha].map(&:to_f)
      raise ArgumentError, "color ranges must be finite and positive" unless ranges.all? { |range| range.finite? && range.positive? }
      @color_mode = mode
      @color_ranges = ranges
    end

    def color(*args) = format("#%02x%02x%02x%02x", *paint(*args).to_bytes)

    def lerp_color(start, stop, amount)
      amount = constrain(amount, 0.0, 1.0)
      channels = paint(start).to_bytes.zip(paint(stop).to_bytes).map { |from, to| lerp(from, to, amount).round }
      format("#%02x%02x%02x%02x", *channels)
    end

    def fill(*args) = (@fill_enabled = true; @fill = paint(*args))
    def no_fill = (@fill_enabled = false)
    def stroke(*args) = (@stroke_enabled = true; @stroke = paint(*args))
    def no_stroke = (@stroke_enabled = false)
    def stroke_weight(value) = (@stroke_weight = [value.to_f, 1].max)
    # Draws dashes of the first length with gaps of the second one, and so on. Without lengths, lines are solid again.
    # The dashes begin offset pixels into their pattern, so a growing offset moves them back along the path.
    def stroke_dash(*lengths, offset: 0)
      raise ArgumentError, "stroke_dash offset must be finite" unless Float(offset).finite?

      lengths = lengths.map(&:to_f)
      raise ArgumentError, "stroke_dash needs positive lengths" unless lengths.all? { |length| length.finite? && length.positive? }

      lengths *= 2 if lengths.length.odd?
      @dash_offset = offset.to_f
      @stroke_dash = (lengths if lengths.any?)
    end

    def stroke_cap(mode)
      mode = mode.to_sym
      raise ArgumentError, "stroke cap must be :round or :square" unless %i[round square].include?(mode)
      @stroke_cap = mode
    end
    def stroke_join(mode)
      mode = mode.to_sym
      raise ArgumentError, "stroke join must be :round or :square" unless %i[round square].include?(mode)
      @stroke_join = mode
    end
    def blend_mode(mode)
      mode = mode.to_sym
      raise ArgumentError, "blend mode must be one of #{BLEND_MODES.keys.map(&:inspect).join(", ")}" unless BLEND_MODES.key?(mode)
      @blend_mode = mode
    end
    # Shapes, lines, and fonts loaded by text_font get soft edges.
    def smooth(enabled = true) = (@smooth = enabled)
    def no_smooth = smooth(false)

    def mouse_pressed? = @pressed
    def key_pressed?(key = nil) = key ? @held_keys.key?(key.is_a?(String) ? key.to_sym : key) : @held_keys.any?
    def pmouse_x = @pmouse_x
    def pmouse_y = @pmouse_y
    def frame_rate(value = nil)
      return (@frame_rate || 60.0) unless value
      value = value.to_f
      raise ArgumentError, "frame rate must be finite and positive" unless value.finite? && value.positive?
      @frame_rate = value
    end
    def millis = (@frame_count * 1000.0 / frame_rate).round

    def point(x, y)
      stroke_path([[[x, y], [x, y]]])
    end

    def line(x1, y1, x2, y2)
      stroke_path([[[x1, y1], [x2, y2]]])
    end

    # Four radii are those of the corners at the top left, top right, bottom right, and bottom left.
    def rect(x, y, width, height, *radii)
      raise ArgumentError, "rect needs one radius, or one for each of the four corners" unless [0, 1, 4].include?(radii.length)

      x, y = x - width / 2.0, y - height / 2.0 if @rect_mode == :center
      right, bottom = x + width, y + height
      radii = [0] if radii.empty?
      radii = radii.map { |radius| [radius, width / 2.0, height / 2.0].min.clamp(0, nil) }
      return plain_rect(x, y, right, bottom) if radii.all?(&:zero?)

      a, b, c, d = @matrix
      top_left, top_right, bottom_right, bottom_left = radii.length == 1 ? radii * 4 : radii
      corners = [[right, y, -1, 1, top_right], [right, bottom, -1, -1, bottom_right], [x, bottom, 1, -1, bottom_left], [x, y, 1, 1, top_left]]
      points = corners.each_with_index.flat_map do |(corner_x, corner_y, across, down, radius), quarter|
        next [[corner_x, corner_y]] if radius.zero?

        cx, cy = corner_x + across * radius, corner_y + down * radius
        count = [(radius * [Math.hypot(a, b), Math.hypot(c, d)].max / 2).ceil, 8].max.clamp(nil, CURVE_POINTS)
        (0..count).map { |step| angle = (quarter - 1 + step.fdiv(count)) * Math::PI / 2; [cx + Math.cos(angle) * radius, cy + Math.sin(angle) * radius] }
      end
      polygon(points)
    end

    def rect_mode(mode)
      mode = mode.to_sym
      raise ArgumentError, "rect mode must be :corner or :center" unless %i[corner center].include?(mode)
      @rect_mode = mode
    end

    def square(x, y, size, *radii) = rect(x, y, size, size, *radii)

    def ellipse(x, y, width, height)
      case @ellipse_mode
      when :center then x, y = x - width / 2.0, y - height / 2.0
      when :radius then width, height = width * 2.0, height * 2.0; x, y = x - width / 2.0, y - height / 2.0
      end
      cx = x + width / 2.0
      cy = y + height / 2.0
      rx = width / 2.0
      ry = height / 2.0
      return if rx <= 0 || ry <= 0
      if @smooth
        a, b, c, d = @matrix
        # Keeps the edges within an eighth of a pixel of the ellipse.
        count = [(2 * Math::PI * Math.sqrt([rx * Math.hypot(a, b), ry * Math.hypot(c, d)].max)).ceil, 16].max.clamp(nil, CURVE_POINTS)
        return polygon(count.times.map { |index| angle = index * 2 * Math::PI / count; [cx + Math.cos(angle) * rx, cy + Math.sin(angle) * ry] })
      end
      unless @matrix == [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]
        a, b, c, d = @matrix
        count = [(Math::PI * [rx, ry].max * [Math.hypot(a, b), Math.hypot(c, d), 1.0].max).ceil, 16].max.clamp(nil, CURVE_POINTS)
        return polygon(count.times.map { |index| angle = index * 2 * Math::PI / count; [cx + Math.cos(angle) * rx, cy + Math.sin(angle) * ry] })
      end
      spans = ([(y).floor, 0].max..[(y + height).ceil, @height - 1].min).filter_map do |row|
        dy = (row + 0.5 - cy) / ry
        next if dy.abs > 1
        half = (rx * Math.sqrt(1 - dy * dy)).floor
        [(cx - half).floor, (cx + half).floor, row]
      end
      fill_spans(spans) if @fill_enabled
      ellipse_outline(cx, cy, rx, ry) if @stroke_enabled
    end

    def circle(x, y, radius)
      case @ellipse_mode
      when :corner then ellipse(x - radius, y - radius, radius * 2, radius * 2)
      when :center then ellipse(x, y, radius * 2, radius * 2)
      when :radius then ellipse(x, y, radius, radius)
      end
    end

    def ellipse_mode(mode)
      mode = mode.to_sym
      raise ArgumentError, "ellipse mode must be :corner, :center, or :radius" unless %i[corner center radius].include?(mode)
      @ellipse_mode = mode
    end

    def triangle(*points) = polygon(points.each_slice(2).to_a)
    def quad(*points) = polygon(points.each_slice(2).to_a)

    def bezier(x1, y1, control_x1, control_y1, control_x2, control_y2, x2, y2)
      polygon(bezier_points([x1, y1], [control_x1, control_y1], [control_x2, control_y2], [x2, y2]), close: false)
    end

    # Returns the position on the curve that bezier draws, from the first point at 0 to the last one at 1.
    def bezier_point(x1, y1, control_x1, control_y1, control_x2, control_y2, x2, y2, amount)
      bezier_position([x1, y1], [control_x1, control_y1], [control_x2, control_y2], [x2, y2], amount.to_f)
    end

    # Returns the angle in which the curve runs at that position, for rotate.
    def bezier_angle(x1, y1, control_x1, control_y1, control_x2, control_y2, x2, y2, amount)
      # A control point on the end of the curve leaves no direction exactly there.
      t = amount.to_f.clamp(1e-6, 1 - 1e-6)
      u = 1 - t
      x, y = [[x1, control_x1, control_x2, x2], [y1, control_y1, control_y2, y2]].map do |first, control1, control2, last|
        u * u * (control1 - first) + 2 * u * t * (control2 - control1) + t * t * (last - control2)
      end
      Math.atan2(y, x)
    end

    # Without a kind, the vertices surround one shape. With a kind, every few of them draw a part, such as a triangle.
    def begin_shape(kind = nil)
      kind = kind&.to_sym
      raise ArgumentError, "shape kind must be one of #{SHAPE_KINDS.keys.map(&:inspect).join(", ")}" unless kind.nil? || SHAPE_KINDS.key?(kind)

      @shape_kind = kind
      @shape = []
      @curve = []
      @holes = []
      @outline = nil
    end

    # The vertices until end_contour surround a hole in the shape.
    def begin_contour
      raise RuntimeError, "begin_contour requires begin_shape" unless @shape
      require_outline("begin_contour")

      end_contour
      @outline = @shape
      @shape = []
      @curve = []
    end

    def end_contour
      return unless @outline

      @holes << @shape if @shape.length >= 3
      @shape = @outline
      @curve = []
      @outline = nil
    end

    def vertex(x, y)
      raise RuntimeError, "vertex requires begin_shape" unless @shape

      @shape << [x, y]
      draw_shape_part if @shape_kind
    end

    def bezier_vertex(control_x1, control_y1, control_x2, control_y2, x, y)
      raise RuntimeError, "bezier_vertex requires a vertex before it" if @shape.nil? || @shape.empty?
      require_outline("bezier_vertex")

      @shape.concat(bezier_points(@shape.last, [control_x1, control_y1], [control_x2, control_y2], [x, y]).drop(1))
    end

    # Its two bezier_vertex controls lie two thirds of the way from each end to the control.
    def quadratic_vertex(control_x, control_y, x, y)
      raise RuntimeError, "quadratic_vertex requires a vertex before it" if @shape.nil? || @shape.empty?

      controls = [@shape.last, [x, y]].map { |end_x, end_y| [end_x + (control_x - end_x) * 2 / 3.0, end_y + (control_y - end_y) * 2 / 3.0] }
      bezier_vertex(*controls.flatten, x, y)
    end

    # The curve passes through every point except the first and the last, which only set its direction.
    def curve_vertex(x, y)
      raise RuntimeError, "curve_vertex requires begin_shape" unless @shape

      require_outline("curve_vertex")
      @curve = [*@curve.last(3), [x, y]]
      return if @curve.length < 4

      before, first, last, after = @curve
      @shape << first if @shape.empty?
      controls = [first.zip(last, before).map { |at, to, from| at + (to - from) / 6.0 }, last.zip(after, first).map { |at, to, from| at - (to - from) / 6.0 }]
      @shape.concat(bezier_points(first, *controls, last).drop(1))
    end

    def end_shape(close: true)
      raise RuntimeError, "end_shape requires begin_shape" unless @shape

      end_contour
      return @shape = nil if @shape_kind # Its parts are drawn already.

      # A shape can consist of contours only, such as those of text_contours.
      @shape = @holes.shift if @shape.empty? && @holes.any?
      if close
        polygon(@shape, holes: @holes)
      else
        stroke_path([@shape, *@holes.map { |hole| [*hole, hole.first] }].flat_map { |points| points.each_cons(2).to_a })
      end
      @shape = nil
    end

    def arc(x, y, width, height, start_angle, stop_angle, mode = :chord)
      mode = mode.to_sym
      raise ArgumentError, "arc mode must be :open, :chord, or :pie" unless %i[open chord pie].include?(mode)
      # Further turns would only draw over the first one.
      sweep = (stop_angle - start_angle).clamp(-2 * Math::PI, 2 * Math::PI)
      count = [sweep.abs * [width, height].max / 4, 8].max.to_i.clamp(nil, CURVE_POINTS)
      points = (0..count).map do |index|
        angle = start_angle + sweep * index.to_f / count
        [x + Math.cos(angle) * width / 2, y + Math.sin(angle) * height / 2]
      end
      polygon(mode == :pie ? [[x, y], *points] : points, close: mode != :open)
    end

    # With a block, the transform returns to its state before the block, and pop is not needed.
    def push
      @matrices << @matrix.dup
      return @matrices unless block_given?

      begin
        yield
      ensure
        pop
      end
    end

    def pop
      raise RuntimeError, "transform stack is empty" if @matrices.empty?
      @matrix = @matrices.pop
    end
    def reset_matrix = (@matrix = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0])
    def translate(x, y) = multiply_matrix([1, 0, 0, 1, x, y])
    def scale(x, y = x) = multiply_matrix([x, 0, 0, y, 0, 0])
    def rotate(angle)
      # The cosine of half of PI is 6e-17 in place of 0, which would make the pixels of a quarter turn uneven.
      cosine, sine = [Math.cos(angle), Math.sin(angle)].map { |value| value.abs < 1e-15 ? 0.0 : value }
      multiply_matrix([cosine, sine, -sine, cosine, 0, 0])
    end
    # Moves a point to a * x + c * y + e, b * x + d * y + f, in the order of p5.js and of SVG.
    def apply_matrix(a, b, c, d, e, f) = multiply_matrix([a, b, c, d, e, f])
    def shear_x(angle) = multiply_matrix([1, 0, Math.tan(angle), 1, 0, 0])
    def shear_y(angle) = multiply_matrix([1, Math.tan(angle), 0, 1, 0, 0])

    def random_seed(seed) = (@random = Random.new(seed))
    def random(maximum = 1, maximum2 = nil)
      return maximum.sample(random: @random) if maximum.is_a?(Array)
      return @random.rand(maximum) if maximum.is_a?(Range)

      low, high = maximum2 ? [maximum.to_f, maximum2.to_f] : [0.0, maximum.to_f]
      low < high ? @random.rand(low...high) : low
    end
    # Most values are close to the mean, and two of three are at most one deviation away.
    def random_gaussian(mean = 0, deviation = 1)
      mean + deviation * Math.sqrt(-2 * Math.log(1 - @random.rand)) * Math.cos(2 * Math::PI * @random.rand)
    end
    def noise_seed(seed) = (@noise_seed = Integer(seed).remainder(NOISE_SEEDS))
    # Adds finer noise to each value. Every octave has twice the frequency of the one before, and its strength times falloff.
    def noise_detail(octaves, falloff = 0.5)
      octaves, falloff = Integer(octaves), Float(falloff)
      raise ArgumentError, "noise detail needs 1 to 16 octaves and a falloff between 0 and 1" unless octaves.between?(1, 16) && falloff.between?(0, 1)

      @noise_detail = [octaves, falloff]
    end

    def noise(x, y = 0, z = 0)
      octaves, falloff = @noise_detail
      return noise_at(x.to_f, y.to_f, z.to_f) if octaves == 1

      strengths = Array.new(octaves) { |octave| falloff**octave }
      strengths.each_with_index.sum { |strength, octave| strength * noise_at(*[x, y, z].map { |value| value.to_f * 2**octave }) } / strengths.sum
    end
    def map(value, start1, stop1, start2, stop2) = start2 + (value - start1).to_f / (stop1 - start1) * (stop2 - start2)
    def lerp(start, stop, amount) = start + (stop - start) * amount
    def constrain(value, minimum, maximum) = [[value, minimum].max, maximum].min
    def dist(x1, y1, x2, y2) = Math.hypot(x2 - x1, y2 - y1)
    def degrees(radians) = radians * 180 / Math::PI
    def radians(degrees) = degrees * Math::PI / 180

    def tint(*args) = (@tint = paint(*args).to_bytes)
    def no_tint = (@tint = nil)

    # The last four numbers select a part of the source, such as one picture of a sprite sheet: its left, top, width, and height.
    def image(source, x, y, width = nil, height = nil, *part)
      raise ArgumentError, "a part of an image needs its left, top, width, and height" unless [0, 4].include?(part.length)

      source = picture(source)
      tint = @tint if @tint != [255, 255, 255, 255]
      return image_beyond_canvas(source, x, y, width, height, tint, part) if width && height && width.positive? && width * height > IMAGE_CACHE_PIXELS

      source = prepared(source, width, height, tint, part) if tint || (width && height) || part.any?
      x, y = x - source.width / 2.0, y - source.height / 2.0 if @image_mode == :center
      draw_image(source, x, y)
    end

    def image_mode(mode)
      mode = mode.to_sym
      raise ArgumentError, "image mode must be :corner or :center" unless %i[corner center].include?(mode)
      @image_mode = mode
    end

    # Shows what the block draws only inside of the rectangle.
    def clip(x, y, width, height)
      raise ArgumentError, "clip requires a block" unless block_given?

      a, b, c, d = @matrix.first(4).map { |value| value.abs < 1e-9 }
      raise ArgumentError, "clip needs a canvas that is not turned or sheared" unless (b && c) || (a && d)

      corners = [transform([x, y]), transform([x + width, y + height])].transpose.map { |values| values.map(&:round).minmax }
      (left, right), (top, bottom) = corners.zip([@width, @height]).map { |ends, size| ends.map { |value| value.clamp(0, size) } }
      whole = @canvas
      @canvas = whole.crop(0, 0, @width, @height)
      begin
        yield
      ensure
        whole.blit(@canvas, left, top, sx: left, sy: top, w: right - left, h: bottom - top, blend: :copy)
        @canvas = whole
      end
    end

    # Changes everything that is drawn so far with an operation of Retouch, such as :blur.
    def filter(name, *arguments, **options)
      begin
        require "retouch"
      rescue LoadError => error
        raise LoadError, "Gesso#filter requires the optional retouch gem", cause: error
      end
      raise ArgumentError, "unknown filter: #{name}" unless Retouch::Pipeline::OPERATIONS.include?(name.to_sym)

      # The pipeline explains wrong arguments.
      result = Retouch::Pipeline.new(@canvas).public_send(name, *arguments, **options).to_image
      raise ArgumentError, "#{name} changes the size of the canvas" unless [result.width, result.height] == [@width, @height]

      @canvas = result
    end

    # Returns a transparent layer with the same drawing methods, which image draws.
    def create_graphics(width, height)
      Sketch.new(width: 1, height: 1, seed: @noise_seed).tap do |layer|
        layer.size(width, height)
        layer.noise_detail(*@noise_detail)
        yield layer if block_given?
      end
    end

    # Phones store many photos sideways.
    def load_image(path) = Tessel.read(path).then { |image| image.respond_to?(:upright) ? image.upright : image }
    def save(path)
      extension = File.extname(path).downcase
      raise ArgumentError, "an SVG file needs record_svg before the first shape" if extension == ".svg"
      raise ArgumentError, "save writes one picture; save_gif records an animation" if extension == ".gif"

      @canvas.write(path)
    end

    # Notes all shapes from here on, so that save can write them as an SVG file.
    def record_svg
      require_relative "gesso/svg"
      extend(SVG)
      record_svg
    end

    def save_gif(path, frames: 120, fps: frame_rate, loop: true)
      raise ArgumentError, "a GIF recording is already active" if @gif_recorder
      raise TypeError, "frames must be an Integer" unless frames.is_a?(Integer)
      raise ArgumentError, "frames must be positive" unless frames.positive?

      rate = Float(fps)
      raise ArgumentError, "fps must be finite and positive" unless rate.finite? && rate.positive?
      begin
        require "flipbook"
      rescue LoadError => error
        raise LoadError, "Gesso#save_gif requires the optional flipbook gem", cause: error
      end
      target = File.expand_path(path)
      mode = File.exist?(target) ? File.stat(target).mode & 0o777 : 0o666 & ~File.umask
      io = Tempfile.new(".gesso-", File.dirname(target))
      io.binmode
      writer = Flipbook::GIF::Writer.new(io, width: @width, height: @height, loop:, palette: :per_frame)
      @gif_recorder = { writer:, io:, target:, mode:, remaining: frames, delay: Rational(1, rate.to_s) }
      path
    rescue Exception
      io&.close!
      raise
    end
    def gif_frames_remaining = @gif_recorder&.fetch(:remaining)

    def close(discard: false)
      recorder = @gif_recorder
      @gif_recorder = nil
      return unless recorder
      return recorder[:io].close! if discard

      recorder[:writer].close
      recorder[:io].close
      File.chmod(recorder[:mode], recorder[:io].path)
      File.rename(recorder[:io].path, recorder[:target])
    rescue Exception
      recorder&.fetch(:io)&.close!
      raise
    end
    def get(x, y) = @canvas[x, y]
    def set(x, y, value) = @canvas[x, y] = value

    # Four values from 0 to 255 for each pixel, row by row: red, green, blue, and alpha.
    def pixels = @pixels || load_pixels
    def load_pixels = (@pixels = @canvas.bytes.bytes)

    def update_pixels
      low, high = pixels.minmax
      bytes = low < 0 || high > 255 ? pixels.map { |value| value.clamp(0, 255) } : pixels
      @canvas = Tessel::Image.from_rgba(@width, @height, bytes.pack("C*"))
    end

    # A width breaks the text into lines between its words, and aligns them in a box that starts at x.
    # An outline in another color keeps the text readable on any picture.
    def text(value, x, y, width = nil, color: @fill, outline: nil, outline_width: nil, vertical: false)
      raise ArgumentError, "outline_width needs a color for the outline" if outline_width && !outline
      raise ArgumentError, "outline_width must be positive" if outline_width && !outline_width.positive?

      require "glyphic"
      font = @font || Glyphic.default
      value = value.to_s
      warn_of_missing_characters(font, value) unless value.ascii_only? || @warned_of_characters
      scale = font_scale(font)
      raise ArgumentError, "vertical text needs Glyphic 0.8.0 or newer" if vertical && !font.respond_to?(:render_vertical)

      spacing = @text_leading ? @text_leading / (font.line_height * scale) : (vertical ? 1.4 : 1.0)
      if scale == 1.0 && @text_align == [:left, :top] && translation_only? && width.nil? && outline.nil? && !vertical
        return blit(rendered_text(font, value, scale, color, spacing), x + @matrix[4], y + @matrix[5]) if @blend_mode != :blend

        font.draw(@canvas, x + @matrix[4], y + @matrix[5], value, color: color, line_spacing: spacing)
        return
      end
      edge = outline ? [((outline_width || font.line_height * scale / 12) / scale).round, 1].max : 0
      # Marks above capital letters, as in Å, can be higher than the line.
      margin = edge + (value.match?(/[\u00C0-\u1FFF]/) ? font.ascent / 4 : 0)
      image = rendered_text(font, value, scale, color, spacing, width && width / scale, outline, edge, vertical, margin)
      margin = (margin * scale).round
      x += { center: width / 2.0, right: width }.fetch(@text_align[0], 0) if width && !vertical
      draw_x = x - (@text_align[0] == :center ? image.width / 2.0 : @text_align[0] == :right ? image.width - margin : margin)
      draw_y = case @text_align[1]
      when :center then y - image.height / 2.0
      when :bottom then y - image.height + margin
      when :baseline then y - (@font || Glyphic.default).ascent * scale - margin
      else y - margin
      end
      draw_image(image, draw_x.round, draw_y.round)
    end
    # Takes the path of a font file, or the name of an installed font, or several of them. Each character then comes from
    # the first font that has it.
    def text_font(path, size: nil)
      require "glyphic"
      @font_size = Float(size) if size
      antialias = @smooth
      # A sketch can change the size in every frame, so keep some sizes.
      @fonts = Hash.new do |fonts, pixels|
        fonts.shift if fonts.length >= 16
        fonts[pixels] = Glyphic.load(path, size: pixels, antialias: antialias)
      end
      @font = @fonts[@font_size || 16]
    end
    def text_align(horizontal = :left, vertical = :top)
      horizontal = horizontal.to_sym
      vertical = vertical.to_sym
      raise ArgumentError, "text horizontal alignment must be :left, :center, or :right" unless %i[left center right].include?(horizontal)
      raise ArgumentError, "text vertical alignment must be :top, :center, :bottom, or :baseline" unless %i[top center bottom baseline].include?(vertical)
      @text_align = [horizontal, vertical]
    end
    def text_size(size)
      size = Float(size)
      raise ArgumentError, "text size must be positive" unless size.positive?
      @font = @fonts[size] if @font && !bitmap?(@font)
      @font_size = size
    end
    # The distance in pixels from one line of a text to the next. Without it, the font decides.
    def text_leading(distance)
      distance = Float(distance)
      raise ArgumentError, "text leading must be positive" unless distance.finite? && distance.positive?
      @text_leading = distance
    end
    def text_width(value)
      require "glyphic"
      font = @font || Glyphic.default
      (font.text_width(value.to_s) * font_scale(font)).round
    end
    # Returns the outlines of the letters that text draws at the same place, as lists of points. With spacing, the points
    # are about that far apart, and otherwise as few as the curves need.
    def text_contours(value, x, y, spacing: nil)
      require "glyphic"
      raise Error, "text_contours needs Glyphic 0.8.0 or newer" unless Glyphic.const_defined?(:Contours)
      raise ArgumentError, "spacing must be positive" if spacing && !spacing.positive?

      font = @font || Glyphic.default
      scale = font_scale(font)
      style = { line_spacing: @text_leading ? @text_leading / (font.line_height * scale) : 1.0 }
      width, height = font.measure(value.to_s, **style)
      left = { left: 0, center: width / 2.0, right: width }[@text_align[0]]
      up = { top: 0, center: height / 2.0, bottom: height, baseline: font.ascent }[@text_align[1]]
      letters = font.draw_text_box(Glyphic::Contours.new, x: 0, y: 0, width: width, text: value.to_s, wrap: nil, align: @text_align[0], **style)
      contours = letters.map { |points| points.map { |right, down| [x + (right - left) * scale, y + (down - up) * scale] } }
      spacing ? contours.map { |points| evenly_spaced(points, spacing) } : contours
    end
    # The height of the text above and below its baseline.
    def text_ascent = font_measure(:ascent)
    def text_descent = font_measure(:descent)

    private

    # Walks around a closed outline.
    def evenly_spaced(points, spacing)
      sides = points.zip(points.rotate).map { |from, to| [from, to, Math.hypot(to[0] - from[0], to[1] - from[1])] }
      length = sides.sum(&:last)
      count = [(length / spacing).round, 3].max
      side = 0
      passed = 0.0
      Array.new(count) do |index|
        place = length * index / count
        while side < sides.length - 1 && passed + sides[side][2] <= place
          passed += sides[side][2]
          side += 1
        end
        from, to, size = sides[side]
        share = size.zero? ? 0 : (place - passed) / size
        [from[0] + (to[0] - from[0]) * share, from[1] + (to[1] - from[1]) * share]
      end
    end

    def font_measure(name)
      require "glyphic"
      font = @font || Glyphic.default
      font.public_send(name) * font_scale(font)
    end

    # Bitmap fonts have one size, so their pixels grow. Other fonts are loaded in the size of the text.
    def font_scale(font) = @font_size && bitmap?(font) ? @font_size / font.line_height : 1.0

    def bitmap?(font) = font.instance_of?(Glyphic::Font)

    def still? = !@looping && @frame_count.positive? && !@redraw && @ui_events.empty?

    # Older versions of twiddle and rbgl cannot share the clipboard. Then text stays inside the panel.
    def clipboard_option
      return {} unless @window.respond_to?(:clipboard_available?) && @window.clipboard_available?

      Twiddle::Context.instance_method(:initialize).parameters.include?([:key, :clipboard]) ? { clipboard: @window } : {}
    end

    # Warns once, because a sketch draws the same text in every frame.
    def warn_of_missing_characters(font, value)
      return if value.each_char.all? { |character| font.glyph?(character) }

      missing = value.unicode_normalize.gsub(/[\p{C}\p{M}\s]/, "").each_char.uniq.reject { |character| font.glyph?(character) }
      return if missing.empty?

      @warned_of_characters = true
      search = " Find one with: glyphic fonts --for '#{missing.first(10).join}'" if Glyphic.respond_to?(:system_fonts)
      warn "Gesso has no letter shapes for #{missing.first(10).join(" ")}; choose a font with these characters with text_font.#{search}"
    end

    # Labels rarely change between frames, so keep their images. The oldest ones go when they need too much memory.
    def rendered_text(font, value, scale, color, spacing, width = nil, outline = nil, edge = 0, vertical = false, margin = edge)
      key = [font, -value, scale, Tessel::Color.pack(color), spacing, width, @text_align[0], (Tessel::Color.pack(outline) if outline), edge, vertical, margin]
      @text_images.fetch(key) do
        value = Glyphic::Layout.lines(value, font, width: width, wrap: :word).join("\n") if width && !vertical
        style = { padding: margin, **(outline ? { outline: outline, outline_width: edge } : {}) }
        image = if vertical
          font.render_vertical(value, color: color, height: width&.floor, line_spacing: spacing, **style)
        else
          font.render(value, color: color, align: @text_align[0], line_spacing: spacing, **style)
        end
        image = image.scale_nearest([(image.width * scale).round, 1].max, [(image.height * scale).round, 1].max) if scale != 1.0
        @text_images[key] = image
        @text_image_pixels += image.width * image.height
        while @text_image_pixels > IMAGE_CACHE_PIXELS
          _, oldest = @text_images.shift
          @text_image_pixels -= oldest.width * oldest.height
        end
        image
      end
    end

    # Twiddle versions without wants_mouse_at? only know the position of the previous frame.
    def over_gui?
      return false unless @ui

      @ui.respond_to?(:wants_mouse_at?) ? @ui.wants_mouse_at?(@mouse_x, @mouse_y) : @ui.wants_mouse?
    end

    def record_gif_frame
      return unless @gif_recorder

      @gif_recorder[:writer].add(@canvas, delay: @gif_recorder[:delay])
      @gif_recorder[:remaining] -= 1
      close if @gif_recorder[:remaining].zero?
    end

    def paint(*args)
      args = args.first if args.length == 1 && args.first.is_a?(Array)
      return args.first if args.length == 1 && args.first.is_a?(Gradient)
      args = [args.first.to_s, *args.drop(1)] if args.first.is_a?(Symbol)
      return Paint.new(Tessel::Color.pack(args.first).bytes) if args.length == 1 && args.first.is_a?(String)
      raise ArgumentError, "color needs 1 to 4 channels" unless (1..4).cover?(args.length)
      alpha = args.length.even? ? args.last : @color_ranges[3]
      return Paint.new([*Tessel::Color.pack(args.first).bytes.first(3), scale_color(alpha, @color_ranges[3])]) if args.first.is_a?(String)

      # A gray has no hue and no saturation.
      gray = @color_mode == :hsb ? [0, 0, args[0]] : [args[0]] * 3
      channels = args.length <= 2 ? gray : args.first(3)
      channels = if @color_mode == :hsb
        hsb_to_rgb(channels).map { |value| (value * 255.0).round }
      else
        channels.each_with_index.map { |value, index| scale_color(value, @color_ranges[index]) }
      end
      Paint.new([*channels, scale_color(alpha, @color_ranges[3])])
    end

    def multiply_matrix(other)
      a, b, c, d, e, f = @matrix
      oa, ob, oc, od, oe, of = other
      @matrix = [a * oa + c * ob, b * oa + d * ob, a * oc + c * od, b * oc + d * od, a * oe + c * of + e, b * oe + d * of + f]
    end

    def ease(value) = value * value * (3 - 2 * value)

    def interpolate(first, second, amount) = first + (second - first) * amount

    def noise_at(x, y, z)
      column, row, layer = x.floor, y.floor, z.floor
      across, down = ease(x - column), ease(y - row)
      near = noise_layer(column, row, layer, across, down)
      return near if z == layer

      interpolate(near, noise_layer(column, row, layer + 1, across, down), ease(z - layer))
    end

    def noise_layer(column, row, layer, across, down)
      top = interpolate(noise_value(column, row, layer), noise_value(column + 1, row, layer), across)
      return top if down.zero?

      interpolate(top, interpolate(noise_value(column, row + 1, layer), noise_value(column + 1, row + 1, layer), across), down)
    end

    def noise_value(x, y, z)
      value = Math.sin(x * 12.9898 + y * 78.233 + z * 37.719 + @noise_seed * 0.12345) * 43_758.5453
      value - value.floor
    end

    def scale_color(value, maximum)
      [[Float(value) / maximum * 255.0, 0.0].max, 255.0].min.round
    end

    def hsb_to_rgb(channels)
      hue, saturation, brightness = channels.map.with_index { |value, index| Float(value) / @color_ranges[index] }
      saturation = [[saturation, 0.0].max, 1.0].min
      brightness = [[brightness, 0.0].max, 1.0].min
      return [brightness, brightness, brightness] if saturation.zero?

      hue = (hue % 1.0) * 6.0
      sector = hue.floor
      fraction = hue - sector
      low = brightness * (1.0 - saturation)
      down = brightness * (1.0 - saturation * fraction)
      up = brightness * (1.0 - saturation * (1.0 - fraction))
      case sector
      when 0 then [brightness, up, low]
      when 1 then [down, brightness, low]
      when 2 then [low, brightness, up]
      when 3 then [low, down, brightness]
      when 4 then [up, low, brightness]
      else [brightness, low, down]
      end
    end

    def bezier_points(first, control1, control2, last)
      a, b, c, d = @matrix
      length = [first, control1, control2, last].each_cons(2).sum { |from, to| dist(*from, *to) }
      count = [(length * [Math.hypot(a, b), Math.hypot(c, d)].max / 4).ceil, 8].max.clamp(nil, CURVE_POINTS)
      (0..count).map do |index|
        bezier_position(first, control1, control2, last, index.to_f / count)
      end
    end

    def bezier_position(first, control1, control2, last, t)
      u = 1 - t
      [0, 1].map { |axis| u**3 * first[axis] + 3 * u * u * t * control1[axis] + 3 * u * t * t * control2[axis] + t**3 * last[axis] }
    end

    def transform(point)
      a, b, c, d, e, f = @matrix
      [a * point[0] + c * point[1] + e, b * point[0] + d * point[1] + f]
    end

    def translation_only? = @matrix.first(4) == [1.0, 0.0, 0.0, 1.0]

    def picture?(source) = source.is_a?(Tessel::Image) || source.respond_to?(:to_image)

    def picture(source)
      return source.canvas if source.is_a?(Sketch)

      source = source.to_image if !source.is_a?(Tessel::Image) && source.respond_to?(:to_image)
      raise TypeError, "image takes a picture from load_image or create_graphics, got #{source.inspect}" unless source.is_a?(Tessel::Image)

      source
    end

    # Sketches draw the same pictures in every frame, so the scaled and tinted ones are kept until the source changes.
    # Strings that share their memory compare at once.
    def prepared(source, width, height, tint, part = [])
      key = [source.object_id, width, height, tint, *part]
      bytes = source.bytes
      known_bytes, output = @prepared_images[key]
      return output if known_bytes == bytes

      output = part.empty? ? source : source.crop(*part)
      output = output.scale_nearest(width, height) if width && height
      output = tinted(output) if tint
      @prepared_pixels += output.width * output.height
      if @prepared_pixels > IMAGE_CACHE_PIXELS
        @prepared_images.clear
        @prepared_pixels = output.width * output.height
      end
      @prepared_images[key] = [bytes, output]
      output
    end

    def tinted(source)
      red, green, blue, alpha = @tint.map.with_index { |level, index| Array.new(256) { |value| (value * level + 127) / 255 << 24 - index * 8 } }
      pixels = source.bytes.unpack("N*").map { |pixel| red[pixel >> 24] | green[pixel >> 16 & 255] | blue[pixel >> 8 & 255] | alpha[pixel & 255] }
      Tessel::Image.from_rgba(source.width, source.height, pixels.pack("N*"))
    end

    # Looks up only the pixels on the canvas. An enlarged copy would need the memory for all of them.
    def image_beyond_canvas(source, x, y, width, height, tint, part)
      source = prepared(source, nil, nil, tint, part) if tint || part.any?
      return if source.width.zero? || source.height.zero?

      x, y = x - width / 2.0, y - height / 2.0 if @image_mode == :center
      matrix = @matrix
      translate(x, y)
      scale(width.to_f / source.width, height.to_f / source.height)
      draw_image(source, 0, 0)
    ensure
      @matrix = matrix if matrix
    end

    def draw_image(source, x, y)
      a, b, c, d, e, f = @matrix
      return blit(source, x + e, y + f) if translation_only?

      determinant = a * d - b * c
      return if determinant.zero?

      corners = [[0, 0], [source.width, 0], [0, source.height], [source.width, source.height]].map { |dx, dy| transform([x + dx, y + dy]) }
      left, right = corners.map(&:first).minmax
      top, bottom = corners.map(&:last).minmax
      columns = [left.floor, 0].max...[right.ceil, @width].min
      rows = [top.floor, 0].max...[bottom.ceil, @height].min
      return if columns.none? || rows.none?

      source_width, source_height = source.width, source.height
      pixels = source.bytes.unpack("N*")
      determinant = determinant.to_f
      count = columns.size
      # The place in the image for each column, without the part that depends on the row. Dividing last keeps
      # enlarged pixels even, because their edges can lie exactly on the center of a pixel.
      along_x, along_y = [d, -b].map { |factor| columns.map { |column| factor * (column + 0.5 - e) / determinant } }
      sampled = Array.new(count * rows.size, 0)
      rows.each_with_index do |row, index|
        shift_x, shift_y = [[-c, x], [a, y]].map { |factor, edge| factor * (row + 0.5 - f) / determinant - edge }
        inside = ->(place) { (along_x[place] + shift_x).floor.between?(0, source_width - 1) && (along_y[place] + shift_y).floor.between?(0, source_height - 1) }
        # A row crosses the image in one piece, so only its ends need to be compared with the edges.
        place, last = row_within([d / determinant, -shift_x, source_width], [-b / determinant, -shift_y, source_height], e - 0.5 - columns.begin, count)
        place += 1 while place <= last && !inside.call(place)
        last -= 1 while place <= last && !inside.call(last)
        start = index * count
        while place <= last
          sampled[start + place] = pixels[(along_y[place] + shift_y).to_i * source_width + (along_x[place] + shift_x).to_i]
          place += 1
        end
      end
      blit(Tessel::Image.from_rgba(columns.size, rows.size, sampled.pack("N*")), columns.begin, rows.begin)
    end

    # The first and last place of a row that can lie within the image. Each limit is a factor of the distance
    # from the origin, the product at one edge, and what the opposite edge adds to it.
    def row_within(*limits, origin, count)
      low, high = -Float::INFINITY, Float::INFINITY
      limits.each do |factor, edge, size|
        next if factor.zero?

        near, far = [edge / factor, (edge + size) / factor].minmax
        low = near if near > low
        high = far if far < high
      end
      [(low + origin).floor.clamp(0, count), (high + origin).ceil.clamp(-1, count - 1)]
    end

    def blit(source, x, y)
      return @canvas.blit(source, x, y, blend: :alpha) if @blend_mode == :blend

      x, y = Integer(x), Integer(y)
      left, top = [x, 0].max, [y, 0].max
      width, height = [x + source.width, @width].min - left, [y + source.height, @height].min - top
      return unless width.positive? && height.positive?

      below = @canvas.crop(left, top, width, height).bytes.unpack("N*")
      mixed = source.crop(left - x, top - y, width, height).bytes.unpack("N*").zip(below).map { |color, pixel| mix(color, pixel) }
      @canvas.blit(Tessel::Image.from_rgba(width, height, mixed.pack("N*")), left, top, blend: :copy)
    end

    # Mixes one color with one pixel of the canvas, both packed as red, green, blue, and alpha.
    def mix(color, pixel)
      alpha, below_alpha = color & 255, pixel & 255
      return pixel if alpha.zero?
      if @blend_mode == :remove
        rest = (below_alpha * (255 - alpha) + 127) / 255
        return rest.zero? ? 0 : pixel & 0xffffff00 | rest
      end
      return color if below_alpha.zero?

      formula = BLEND_MODES[@blend_mode]
      if below_alpha == 255
        return formula.call(pixel >> 24, color >> 24, alpha) << 24 | formula.call(pixel >> 16 & 255, color >> 16 & 255, alpha) << 16 |
            formula.call(pixel >> 8 & 255, color >> 8 & 255, alpha) << 8 | 255
      end

      # Light adds up on a translucent layer too. The other modes mix only with the share of the pixel that is covered.
      total = @blend_mode == :add ? [alpha + below_alpha, 255].min : 255 - ((255 - alpha) * (255 - below_alpha) + 127) / 255
      [24, 16, 8].sum(total) do |shift|
        above, below = color >> shift & 255, pixel >> shift & 255
        level = if @blend_mode == :add
          (above * alpha + below * below_alpha + total / 2) / total
        else
          (above * alpha * (255 - below_alpha) + formula.call(below, above, alpha) * below_alpha * 255 + total * 127) / (total * 255)
        end
        [level, 255].min << shift
      end
    end

    # Sketches draw grids of thousands of these, so opaque ones that are not turned skip the steps of a polygon.
    def plain_rect(x, y, right, bottom)
      points = [[x, y], [right, y], [right, bottom], [x, bottom]]
      a, b, c, d, e, f = @matrix
      opaque = @blend_mode == :blend && (!@fill_enabled || @fill.blend == :copy) && (!@stroke_enabled || @stroke.blend == :copy)
      thin = !@stroke_enabled || (@stroke_weight <= 1 && @stroke_cap == :round && @stroke_dash.nil?)
      return polygon(points) unless b.zero? && c.zero? && opaque && thin

      left, right = [a * x + e, a * right + e].minmax
      top, bottom = [d * y + f, d * bottom + f].minmax
      return polygon(points) if @smooth && [left, right, top, bottom].any? { |edge| edge != edge.floor }

      if @fill_enabled
        first, row = (left - 0.5).ceil, (top - 0.5).ceil
        @canvas.fill_rect(first, row, (right - 0.5).ceil - first, (bottom - 0.5).ceil - row, @fill.to_bytes)
      end
      return unless @stroke_enabled

      left, top, right, bottom = left.round, top.round, right.round, bottom.round
      color = @stroke.to_bytes
      [top, bottom].each { |row| @canvas.hspan(left, right, row, color) }
      [left, right].each { |column| @canvas.fill_rect(column, top, 1, bottom - top + 1, color) }
    end

    def require_outline(name)
      raise RuntimeError, "#{name} requires begin_shape without a kind" if @shape_kind
    end

    # Draws a part as soon as its last vertex is there, so every part can have its own color.
    def draw_shape_part
      count, step = SHAPE_KINDS[@shape_kind]
      return if @shape.length < count || (@shape.length - count) % step != 0

      first, second, third, fourth = @shape.last(count)
      case @shape_kind
      when :points then point(*first)
      when :lines then line(*first, *second)
      when :triangle_fan then polygon([@shape.first, second, third])
      when :quad_strip then polygon([first, second, fourth, third])
      else polygon(@shape.last(count))
      end
    end

    def polygon(points, close: true, holes: [])
      return if points.length < 3
      outlines = [points, *holes].map { |outline| outline.map { |point| transform(point) } }
      points = outlines.flatten(1)
      min_y = [[points.map(&:last).min.floor, 0].max, @height - 1].min
      max_y = [[points.map(&:last).max.ceil, 0].max, @height - 1].min
      edges = outlines.map { |outline| outline.each_cons(2).to_a << [outline[-1], outline[0]] }
      if @fill_enabled
        @smooth ? fill_smoothly(edges.flatten(1)) : fill_spans(polygon_spans(edges.flatten(1), min_y, max_y))
      end
      edges[0].pop unless close
      stroke_segments(edges.flatten(1)) if @stroke_enabled
    end

    # Visits only the rows that each edge crosses.
    def polygon_spans(edges, min_y, max_y)
      crossings = Array.new(max_y - min_y + 1) { [] }
      edges.each do |(x1, y1), (x2, y2)|
        next if y1 == y2

        # Shapes on both sides of an edge have to round it the same way, so always calculate from its top.
        x1, y1, x2, y2 = x2, y2, x1, y1 if y1 > y2
        ([(y1 - 0.5).ceil, min_y].max..[(y2 - 0.5).ceil - 1, max_y].min).each do |y|
          crossings[y - min_y] << x1 + (y + 0.5 - y1) * (x2 - x1) / (y2 - y1)
        end
      end
      crossings.each_with_index.flat_map do |row, index|
        row.sort.each_slice(2).filter_map { |left, right| [(left - 0.5).ceil, (right - 0.5).ceil - 1, min_y + index] if right }
      end
    end

    def fill_spans(spans)
      blend = @fill.blend
      return mix_spans(spans, @fill) if @blend_mode != :blend || blend == :gradient

      return blend_spans(spans) if blend == :alpha

      color = @fill.to_bytes
      spans.each { |first, last, row| @canvas.hspan(first, last, row, color) }
    end

    def mix_spans(spans, paint)
      return paint_gradient(spans, paint) if paint.blend == :gradient

      color = paint.to_bytes.pack("C4").unpack1("N")
      mixed = Hash.new { |known, pixel| known[pixel] = mix(color, pixel) }
      replace_pixels(spans) { |bytes| mix_opaque(bytes, paint) || bytes.unpack("N*").map { |pixel| mixed[pixel] }.pack("N*") }
    end

    def paint_gradient(spans, gradient)
      spans = spans.map { |first, last, row, opacity| [[first, 0].max, [last, @width - 1].min, row, opacity] }.select { |first, last, row, _| first <= last && row.between?(0, @height - 1) }
      return if spans.empty? || (@matrix[0] * @matrix[3] - @matrix[1] * @matrix[2]).zero?

      left, top, bottom = spans.map(&:first).min, *spans.map { |span| span[2] }.minmax
      width = spans.map { |span| span[1] }.max - left + 1
      pixels = Array.new(width * (bottom - top + 1), 0)
      spans.each do |first, last, row, opacity|
        colors = gradient.row(first, last, row, @matrix)
        colors.map! { |color| color & 0xffffff00 | ((color & 255) * opacity + 127) / 255 } if opacity && opacity < 255
        pixels[(row - top) * width + first - left, colors.length] = colors
      end
      blit(Tessel::Image.from_rgba(width, bottom - top + 1, pixels.pack("N*")), left, top)
    end

    # Mixes a color with opaque pixels, or returns nil if one is not opaque or if they are too few to be worth it.
    # Each channel of the result depends only on that of the pixel, so String#tr replaces all of them at once.
    def mix_opaque(bytes, paint)
      size = bytes.bytesize
      return if size < MIXED_AT_ONCE || @blend_mode == :remove

      opaque = to_integer("\0\0\0\xFF".b * (size / 4))
      return if to_integer(bytes) & opaque != opaque

      *color, alpha = paint.to_bytes
      mixed = color.each_with_index.inject(opaque) do |sum, (above, index)|
        sum | (to_integer(bytes.tr("\0-\xFF".b, mix_table(above, alpha))) & (opaque >> (24 - index * 8)))
      end
      Marshal.dump(mixed).byteslice(-size, size)
    end

    # The results of a blend mode for every channel value, as String#tr reads them.
    def mix_table(above, alpha)
      @mix_tables.clear if @mix_tables.length > 1000
      @mix_tables[[@blend_mode, above, alpha]] ||=
        Array.new(256) { |below| BLEND_MODES[@blend_mode].call(below, above, alpha) }.pack("C*").gsub(/[\\^-]/n) { |special| "\\#{special}" }
    end

    # Marshal stores an Integer as its bytes, from the lowest one. The type "l" and the count of 16-bit parts
    # before the bytes let it load nothing but an Integer.
    def to_integer(bytes) = Marshal.load("\x04\bl+\x04".b << [bytes.bytesize / 2].pack("V") << bytes)

    # Tessel blends a color over many pixels at once, so all rows of the shape go there as one.
    def blend_spans(spans)
      replace_pixels(spans) do |bytes|
        width = bytes.bytesize / 4
        Tessel::Image.from_rgba(width, 1, bytes).hspan(0, width - 1, 0, @fill, blend: :alpha).bytes
      end
    end

    # Yields the pixels under the spans and writes back what the block returns.
    def replace_pixels(spans)
      spans = spans.map { |first, last, row| [[first, 0].max, [last, @width - 1].min, row] }.select { |first, last, _| first <= last }
      return if spans.empty?

      left, top, bottom = spans.map(&:first).min, *spans.map(&:last).minmax
      width, height = spans.map { |span| span[1] }.max - left + 1, bottom - top + 1
      region = @canvas.crop(left, top, width, height).bytes
      slices = spans.map { |first, last, row| [((row - top) * width + first - left) * 4, (last - first + 1) * 4] }
      painted = yield(slices.map { |slice| region.byteslice(*slice) }.join)
      result = region.dup
      start = 0
      slices.each do |offset, length|
        result[offset, length] = painted.byteslice(start, length)
        start += length
      end
      @canvas.blit(Tessel::Image.from_rgba(width, height, result), left, top, blend: :copy)
    end

    def stroke_path(segments)
      stroke_segments(segments.map { |segment| segment.map { |point| transform(point) } }) if @stroke_enabled
    end

    # Collects where the edges cross each sample line. Two crossings in a row enclose a part of the shape.
    def fill_smoothly(edges)
      lines = Hash.new { |known, line| known[line] = [] }
      edges.each do |(x1, y1), (x2, y2)|
        next if y1 == y2

        x1, y1, x2, y2 = x2, y2, x1, y1 if y1 > y2
        slope = (x2 - x1) / (y2 - y1).to_f
        line = sample_line(y1)
        finish = sample_line(y2)
        while line < finish
          lines[line] << x1 + ((line + 0.5) / SAMPLES - y1) * slope
          line += 1
        end
      end
      # Most lines have two crossings, and swapping those allocates nothing.
      lines.each_value { |ends| ends.length > 2 ? ends.sort! : ends[0] > ends[1] && ends.reverse! }
      paint_lines(lines, @fill)
    end

    # The first sample line below a position, within the canvas.
    def sample_line(y) = (y * SAMPLES - 0.5).ceil.clamp(0, @height * SAMPLES)

    def stroke_smoothly(segments)
      # An odd weight centers the line on the pixel, so that straight lines stay sharp.
      shift = @stroke_weight.round.odd? ? 0.5 : 0.0
      lines = Hash.new { |known, line| known[line] = [] }
      segments.each do |(x1, y1), (x2, y2)|
        x1, y1, x2, y2 = x2, y2, x1, y1 if y1 > y2
        trace_smoothly(lines, x1 + shift, y1 + shift, x2 + shift, y2 + shift, @stroke_weight / 2.0)
      end
      lines.transform_values! { |ends| ends.length > 2 ? join_ends(ends) : ends }
      paint_lines(lines, @stroke)
    end

    # Adds the left and right end of a thick segment, which goes down, on each sample line.
    def trace_smoothly(lines, x1, y1, x2, y2, radius)
      length = Math.hypot(x2 - x1, y2 - y1)
      across, down = length.zero? ? [1.0, 0.0] : [(x2 - x1) / length, (y2 - y1) / length]
      if (square = @stroke_cap == :square || @stroke_join == :square)
        x1, y1, x2, y2 = x1 - across * radius, y1 - down * radius, x2 + across * radius, y2 + down * radius
      end
      # A side reaches from the height of one end to that of the other. The tilt moves the left side down and the right side up.
      tilt = across * radius
      side = down * radius
      side_slope = down.zero? ? 0.0 : across / down
      end_slope = across.zero? ? 0.0 : -down / across
      reach = square ? tilt.abs : radius
      line = sample_line(y1 - reach)
      finish = sample_line(y2 + reach)
      while line < finish
        y = (line + 0.5) / SAMPLES
        above = y - y1
        below = y - y2
        lines[line] <<
          if above >= tilt && below < tilt then x1 - side + (above - tilt) * side_slope
          else
            x, distance = above < tilt ? [x1, above] : [x2, below]
            square ? x + distance * end_slope : x - Math.sqrt([radius * radius - distance * distance, 0.0].max)
          end <<
          if above >= -tilt && below < -tilt then x1 + side + (above + tilt) * side_slope
          else
            x, distance = above < -tilt ? [x1, above] : [x2, below]
            square ? x + distance * end_slope : x + Math.sqrt([radius * radius - distance * distance, 0.0].max)
          end
        line += 1
      end
    end

    # Merges the parts of a line that overlap, so that a translucent stroke covers each pixel once.
    def join_ends(ends)
      joined = []
      ends.each_slice(2).sort.each do |left, right|
        if joined.empty? || left > joined[-1]
          joined << left << right
        elsif right > joined[-1]
          joined[-1] = right
        end
      end
      joined
    end

    # Paints between each pair of positions of a line. The covered part of a pixel sets its opacity.
    def paint_lines(lines, paint)
      red, green, blue, = paint.to_bytes
      colors = Hash.new { |known, opacity| known[opacity] = [red, green, blue, opacity].pack("C4").freeze }
      mixed = [] if @blend_mode != :blend || paint.blend == :gradient
      # The colors of a gradient have their own opacity.
      alpha = paint.blend == :gradient ? 255 : paint.to_bytes[3]
      row = nil
      # Where the covered part of a row grows or shrinks. One hash serves all rows, because sketches would allocate thousands.
      changes = Hash.new(0.0)
      lines.keys.sort!.each do |line|
        if line / SAMPLES != row
          paint_row(row, changes, alpha, colors, mixed) if row
          row = line / SAMPLES
        end
        sign = 1
        lines[line].each do |x|
          x = x < 0 ? 0 : (x > @width ? @width : x)
          column = x.to_i
          part = (x - column) * sign
          changes[column] += sign - part
          changes[column + 1] += part
          sign = -sign
        end
      end
      paint_row(row, changes, alpha, colors, mixed) if row
      mix_covered(mixed, paint) if mixed
    end

    # Paints a row, or adds its spans to mixed, and empties the changes.
    def paint_row(row, changes, alpha, colors, mixed)
      covered = 0.0
      first = nil
      changes.keys.sort!.each do |column|
        opacity = (covered * alpha / SAMPLES).round
        if opacity.positive?
          mixed ? mixed << [first, column - 1, row, opacity] : @canvas.hspan(first, column - 1, row, colors[opacity], blend: opacity == 255 ? :copy : :alpha)
        end
        covered += changes[column]
        first = column
      end
      changes.clear
    end

    def mix_covered(spans, paint)
      return paint_gradient(spans, paint) if paint.blend == :gradient

      color = paint.to_bytes.pack("C4").unpack1("N") & 0xffffff00
      replace_pixels(spans) do |bytes|
        pixels = bytes.unpack("N*")
        start = 0
        mixed = spans.flat_map do |first, last, _row, opacity|
          part = pixels[start, last - first + 1]
          start += part.length
          part.map { |pixel| mix(color | opacity, pixel) }
        end
        mixed.pack("N*")
      end
    end

    # Collects the pixels of a whole path first so that a translucent stroke covers each pixel once.
    # A span is the integer left * width + right, because a sketch of many outlines would allocate millions of arrays.
    def stroke_segments(segments)
      segments = @stroke_dash ? dashes(segments) : near_canvas(segments)
      return stroke_smoothly(segments) if @smooth

      radius = @stroke_weight / 2.0
      reaches = brush_reaches(radius)
      rows = Hash.new { |spans, row| spans[row] = [] }
      segments.each do |first, last|
        first, last = extend_segment(first, last, radius) if @stroke_cap == :square && first != last
        trace_segment(rows, reaches, first[0].round, first[1].round, last[0].round, last[1].round)
      end
      blend = @stroke.blend
      color = @stroke.to_bytes
      mixed = [] if @blend_mode != :blend || blend == :gradient
      rows.each do |row, spans|
        left = right = nil
        spans.sort!.each do |span|
          first = span / @width
          last = span % @width
          if left.nil?
            left, right = first, last
          elsif first > right + 1
            mixed ? mixed << [left, right, row] : @canvas.hspan(left, right, row, color, blend: blend)
            left, right = first, last
          elsif last > right
            right = last
          end
        end
        mixed ? mixed << [left, right, row] : @canvas.hspan(left, right, row, color, blend: blend)
      end
      mix_spans(mixed, @stroke) if mixed
    end

    def near_canvas(segments)
      return segments if segments.all? { |(x1, y1), (x2, y2)| x1.abs < FAR_OUTSIDE && y1.abs < FAR_OUTSIDE && x2.abs < FAR_OUTSIDE && y2.abs < FAR_OUTSIDE }

      segments.filter_map do |first, last|
        part = visible_part(first, last)
        part&.map { |share| first.zip(last).map { |from, to| from + (to - from) * share } }
      end
    end

    # The shares of a segment where it enters and leaves the canvas and a wide border around it, or nil if it never does.
    def visible_part(first, last)
      border = FAR_OUTSIDE + @stroke_weight
      from, to = 0.0, 1.0
      first.zip(last, [@width, @height]) do |start, finish, size|
        next if start.between?(-border, size + border) && finish.between?(-border, size + border)
        return if start == finish

        near, far = [-border, size + border].map { |edge| (edge - start) / (finish - start).to_f }.minmax
        from, to = [from, near].max, [to, far].min
      end
      [from, to] if from <= to
    end

    # Cuts the segments into dashes, which go on around the corners of a path.
    def dashes(segments)
      position = @dash_offset
      ending = nil
      segments.flat_map do |first, last|
        position = @dash_offset unless first == ending
        ending = last
        length = Math.hypot(last[0] - first[0], last[1] - first[1])
        next (segments.one? ? [[first, last]] : []) if length.zero? # A point, or a corner that is there twice.

        start = position
        position += length
        part = visible_part(first, last)
        next [] unless part

        dash_ends(*part.map { |share| start + length * share }).map do |ends|
          ends.map { |distance| first.zip(last).map { |from, to| from + (to - from) * (distance - start) / length } }
        end
      end
    end

    # Where the dashes between two distances from the start of a path begin and end. The brush reaches beyond both ends,
    # so they are closer together than the dash is long.
    def dash_ends(start, finish)
      radius = @stroke_weight / 2.0
      total = @stroke_dash.sum
      ends = []
      left = (start / total).floor * total
      while left < finish
        @stroke_dash.each_slice(2) do |dash, gap|
          inset = [radius, dash / 2].min
          from, to = [left + inset, start].max, [left + dash - inset, finish].min
          ends << [from, to] if from <= to
          left += dash + gap
        end
      end
      ends
    end

    def extend_segment(first, last, radius)
      length = Math.hypot(last[0] - first[0], last[1] - first[1])
      unit = [(last[0] - first[0]) / length, (last[1] - first[1]) / length]
      [[first[0] - unit[0] * radius, first[1] - unit[1] * radius], [last[0] + unit[0] * radius, last[1] + unit[1] * radius]]
    end

    # Walks the pixels of one segment. lefts and rights hold what the brush covers in each row, in walking order.
    def trace_segment(rows, reaches, x, y, target_x, target_y)
      dx = (target_x - x).abs
      sx = x < target_x ? 1 : -1
      dy = -(target_y - y).abs
      sy = y < target_y ? 1 : -1
      error = dx + dy
      start = x
      row = y - sy * (reaches.length / 2)
      lefts = []
      rights = []
      step = 0
      while true
        finished = x == target_x && y == target_y
        twice = 2 * error
        if finished || twice <= dx
          near = start < x ? start : x
          far = start < x ? x : start
          index = step
          reaches.each do |reach|
            left = near - reach
            right = far + reach
            lefts[index] = left if (known = lefts[index]).nil? || left < known
            rights[index] = right if (known = rights[index]).nil? || right > known
            index += 1
          end
          break if finished

          step += 1
        end
        if twice >= dy then error += dy; x += sx end
        if twice <= dx then error += dx; y += sy; start = x end
      end
      lefts.each_with_index do |left, index|
        right = rights[index]
        rows[row] << (left < 0 ? 0 : left) * @width + (right < @width ? right : @width - 1) if row >= 0 && row < @height && right >= 0 && left < @width
        row += sy
      end
    end

    # How far the brush reaches to both sides in each of its rows.
    def brush_reaches(radius)
      return [0] if @stroke_weight <= 1

      (-radius.floor..radius.floor).map do |offset|
        (@stroke_join == :square ? radius : Math.sqrt([radius * radius - offset**2, 0].max)).floor
      end
    end

    def ellipse_outline(cx, cy, rx, ry)
      # Keeps the outline within a quarter pixel of the ellipse.
      count = [(Math::PI * Math.sqrt(2 * [rx, ry].max)).ceil, 32].max.clamp(nil, CURVE_POINTS)
      points = count.times.map { |index| angle = index * 2 * Math::PI / count; [cx + Math.cos(angle) * rx, cy + Math.sin(angle) * ry] }
      stroke_segments(points.each_cons(2).to_a << [points[-1], points[0]])
    end
  end

  module Runner
    class Headless
      def self.run(sketch, frames: nil)
        sketch.prepare!
        frames ||= sketch.gif_frames_remaining || 1
        images = Array.new(frames) { sketch.frame.dup }
        completed = true
        images
      ensure
        sketch.close(discard: !completed)
      end
    end

    class Window
      # How soon a sketch that waits for input notices a redraw from another thread, in seconds.
      IDLE_WAIT = 0.1
      private_constant :IDLE_WAIT

      def self.run(sketch, backend: :auto, frames: nil, output_dir: ".")
        require "rbgl"
        sketch.prepare!
        backend = backend.to_sym
        options = backend == :file ? { format: :ppm, max_frames: frames || 1, output_dir: output_dir } : {}
        window = RBGL::GUI::Window.new(width: sketch.width, height: sketch.height, title: sketch.title, backend: backend, **options)
        until window.should_close?
          sketch.apply_window_settings(window)
          next if sketch.idle? && window.respond_to?(:wait_events) && !window.wait_events(IDLE_WAIT)

          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          Array(window.poll_events_raw).each { |event| sketch.handle(sketch_event(event, sketch, window)) }
          window.set_pixels(fit(sketch.frame, window).bytes)
          delay = 1.0 / sketch.frame_rate - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
          sleep(delay) if delay.positive? && backend != :file
        end
        completed = true
      ensure
        window&.close
        sketch.close(discard: !completed)
      end

      def self.sketch_event(event, sketch, window)
        event = event.merge(key: :space) if event[:key] == :" "
        return event if same_size?(sketch, window) || !(event[:x] && event[:y])

        x, y, width, height = viewport(sketch, window)
        event.merge(x: (event[:x] - x) * sketch.width.to_f / width, y: (event[:y] - y) * sketch.height.to_f / height)
      end

      def self.fit(canvas, window)
        return canvas if same_size?(canvas, window)

        x, y, width, height = viewport(canvas, window)
        scaled = canvas.scale_nearest(width, height)
        return scaled if same_size?(scaled, window)

        Tessel::Image.new(window.width, window.height, fill: "#000000").blit(scaled, x, y, blend: :copy)
      end

      # The centered part of the window that shows the sketch without changing its proportions.
      def self.viewport(sketch, window)
        scale = [window.width.fdiv(sketch.width), window.height.fdiv(sketch.height)].min
        width, height = [sketch.width, sketch.height].map { |side| [(side * scale).round, 1].max }
        [(window.width - width) / 2, (window.height - height) / 2, width, height]
      end

      def self.same_size?(sketch, window) = sketch.width == window.width && sketch.height == window.height
      private_class_method :sketch_event, :fit, :viewport, :same_size?
    end

    class Web
      EVENTS = %i[mouse_press mouse_release mouse_move key_press key_release scroll blur resize].freeze

      def self.run(sketch, canvas: "#screen", pixelated: false)
        require "webvas"
        require "rbgl"
        sketch.prepare!
        backend = Webvas::Backend.new(width: sketch.width, height: sketch.height, canvas:, pixelated:)
        window = RBGL::GUI::Window.new(width: sketch.width, height: sketch.height, backend:)
        EVENTS.each { |type| window.on(type) { |event| sketch.handle(event.to_h) } }
        Webvas.run(window) { sketch_frame = sketch.frame; window.set_pixels(sketch_frame.bytes) }
      end
    end
  end

  module_function

  def run(width: 640, height: 480, seed: Random.new_seed, runner: :headless, canvas: "#screen", pixelated: false, &block)
    sketch = Sketch.new(width: width, height: height, seed: seed)
    sketch.instance_eval(&block)
    case runner.to_sym
    when :headless then Runner::Headless.run(sketch)
    when :window then Runner::Window.run(sketch)
    when :web then Runner::Web.run(sketch, canvas:, pixelated:)
    else raise ArgumentError, "unknown Gesso runner: #{runner}; use :headless, :window, or :web"
    end
    sketch
  end
end
