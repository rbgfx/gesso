# frozen_string_literal: true

module Gesso
  # Notes what a sketch draws as shapes of an SVG file, next to drawing it on the canvas. Pixels that a sketch changes
  # in another way are noted as a picture of the canvas.
  module SVG
    # Few programs know "plus-lighter", which is :add.
    BLEND_MODES = { blend: nil, multiply: "multiply", screen: "screen", lightest: "lighten", darkest: "darken", difference: "difference" }.freeze
    # Letters stand on whole pixels of a text this many times larger.
    TEXT_SCALE = 4
    # What a text draws in place of an image.
    Letters = Struct.new(:width, :height, :path, :scale, :color, :outline, :outline_width)
    # The distance of the controls of a Bezier curve that looks like a quarter of a circle.
    QUARTER = 0.5522847498
    private_constant :BLEND_MODES, :TEXT_SCALE, :Letters, :QUARTER

    def record_svg
      @svg_shapes = @svg_all = []
      @svg_definitions = {}
      @svg_paused = @svg_stale = false
    end

    def to_svg
      note_canvas
      lines = @svg_definitions.map { |_, (name, definition)| (definition.is_a?(Proc) ? definition.call : definition).sub(" ", %( id="#{name}" )) }
      size = %(width="#{@width}" height="#{@height}")
      [%(<svg xmlns="http://www.w3.org/2000/svg" #{size} viewBox="0 0 #{@width} #{@height}">), *(["<defs>", *lines, "</defs>"] if lines.any?), *@svg_shapes.flatten, "</svg>\n"].join("\n")
    end

    def save(path)
      File.extname(path).downcase == ".svg" ? File.write(path, to_svg).then { path } : super
    end

    def size(...)
      super.tap { record_svg }
    end

    # Covers everything before it.
    def background(*args)
      clear_shapes
      source = args.first
      if args.length == 1 && (source.is_a?(Sketch) || source.is_a?(Tessel::Image))
        source = source.canvas if source.is_a?(Sketch)
        note_image(source, [@width.fdiv(source.width), 0, 0, @height.fdiv(source.height), 0, 0], blend: false)
      else
        @svg_shapes << %(<rect width="100%" height="100%"#{svg_paint("fill", paint(*args), [1, 0, 0, 1, 0, 0])}/>)
      end
      super
    end

    def ellipse(x, y, width, height)
      note { note_ellipse(x, y, width, height) }
      alone { super }
    end

    def text(value, x, y, width = nil, outline_width: nil, **options)
      note do
        font, size, leading = @font, @font_size, @text_leading
        push do
          translate(x, y)
          scale(1.0 / TEXT_SCALE)
          require "glyphic"
          large = (size || (font && !bitmap?(font) ? 16 : Glyphic.default.line_height)) * TEXT_SCALE
          @font = @fonts[large] if font && !bitmap?(font)
          @font_size = large
          @text_leading = leading && leading * TEXT_SCALE
          @svg_only = true
          super(value, 0, 0, width && width * TEXT_SCALE, outline_width: outline_width && outline_width * TEXT_SCALE, **options)
        end
      ensure
        @font, @font_size, @text_leading = font, size, leading
        @svg_only = false
      end
      alone { super }
    end

    def image(source, x, y, width = nil, height = nil, *part)
      note do
        picture = source.is_a?(Sketch) ? source.canvas : source
        picture = prepared(picture, nil, nil, @tint, part) if @tint || part.length == 4
        drawn_width, drawn_height = width && height ? [width, height] : [picture.width, picture.height]
        left, top = @image_mode == :center ? [x - drawn_width / 2.0, y - drawn_height / 2.0] : [x, y]
        note_image(picture, svg_matrix([drawn_width.fdiv(picture.width), 0, 0, drawn_height.fdiv(picture.height), left, top]))
      end
      alone { super }
    end

    def clip(x, y, width, height)
      return super unless block_given?

      note_canvas
      corners = [transform([x, y]), transform([x + width, y + height])].transpose.map { |values| values.map(&:round).minmax }
      (left, right), (top, bottom) = corners
      name = svg_define([:clip, corners], "<clipPath ><rect x=\"#{left}\" y=\"#{top}\" width=\"#{right - left}\" height=\"#{bottom - top}\"/></clipPath>")
      shapes = @svg_shapes
      @svg_shapes = []
      begin
        super
        note_canvas
      ensure
        shapes << [%(<g clip-path="url(##{name})">), @svg_shapes, "</g>"]
        @svg_shapes = shapes
      end
    end

    %i[set update_pixels filter shader_background].each do |name|
      define_method(name) { |*args, **options, &block| super(*args, **options, &block).tap { @svg_stale = true } }
    end

    private

    # Yields if the shape has to be noted, before the canvas shows it.
    def note
      return if @svg_paused

      note_canvas
      BLEND_MODES.key?(@blend_mode) ? yield : @svg_stale = true
    end

    # Draws on the canvas without noting the parts of a shape as well.
    def alone
      paused, @svg_paused = @svg_paused, true
      yield
    ensure
      @svg_paused = paused
    end

    # Replaces all shapes by a picture of the canvas if it shows more than they do.
    def note_canvas
      return unless @svg_stale

      clear_shapes
      note_image(@canvas, [1, 0, 0, 1, 0, 0], blend: false)
    end

    def clear_shapes
      @svg_stale = false
      @svg_shapes.clear
      # The shapes around a clip still need theirs.
      @svg_definitions.clear if @svg_shapes.equal?(@svg_all)
    end

    def polygon(points, close: true, holes: [])
      note { note_path([points, *holes].map.with_index { |outline, index| svg_line(outline, close || index.positive?) }.join, fill: @fill_enabled) if points.length >= 3 }
      alone { super }
    end

    def plain_rect(x, y, right, bottom)
      note { note_path(svg_line([[x, y], [right, y], [right, bottom], [x, bottom]], true), fill: @fill_enabled) }
      alone { super }
    end

    def stroke_path(segments)
      note { note_path(segments.slice_when { |(_, last), (first, _)| last != first }.map { |part| svg_line([part.first.first, *part.map(&:last)], false) }.join, fill: false) }
      alone { super }
    end

    # Emoji, and all texts with an older version of Glyphic, are pictures.
    def rendered_text(font, value, scale, color, spacing, width = nil, outline = nil, edge = 0, vertical = false, margin = edge)
      return super unless @svg_only && Glyphic.const_defined?(:Contours)

      letters = Glyphic::Contours.new
      if vertical
        columns, rows = font.measure_vertical(value, height: width&.floor, line_spacing: spacing)
        font.draw_vertical(letters, columns + margin, margin, value, height: width && rows, line_spacing: spacing)
      else
        lines = width ? Glyphic::Layout.lines(value, font, width: width, wrap: :word).join("\n") : value
        columns, rows = font.measure(lines, line_spacing: spacing)
        font.draw_text_box(letters, x: margin, y: margin, width: columns, text: lines, wrap: nil, align: @text_align[0], line_spacing: spacing)
      end
      Letters.new(*[columns, rows].map { |length| ((length + margin * 2) * scale).round }, letters.svg_path, scale, color, outline, edge)
    rescue Glyphic::UnsupportedError
      super
    end

    def draw_image(source, x, y)
      return super unless @svg_only
      return note_letters(source, x, y) if source.is_a?(Letters)

      note_image(source, svg_matrix([1, 0, 0, 1, x, y]), rendering: "auto")
    end

    def note_letters(letters, x, y)
      return if letters.path.empty?

      place = %(transform="matrix(#{svg_matrix([letters.scale, 0, 0, letters.scale, x, y]).map { |value| svg_number(value, 6) }.join(" ")})"#{svg_blend}/>)
      if letters.outline
        color = svg_color("stroke", "stroke-opacity", Tessel::Color.pack(letters.outline).bytes)
        @svg_shapes << %(<path d="#{letters.path}" fill="none"#{color} stroke-width="#{letters.outline_width * 2}" stroke-linejoin="round" #{place})
      end
      @svg_shapes << %(<path d="#{letters.path}"#{svg_color("fill", "fill-opacity", Tessel::Color.pack(letters.color).bytes)} #{place})
    end

    def note_ellipse(x, y, width, height)
      width, height = width * 2.0, height * 2.0 if @ellipse_mode == :radius
      x, y = x - width / 2.0, y - height / 2.0 unless @ellipse_mode == :corner
      return unless width.positive? && height.positive?

      rx, ry = width / 2.0, height / 2.0
      place = ->(across, down) { svg_point([x + rx + across * rx, y + ry + down * ry]) }
      curves = [[1, 0], [0, 1], [-1, 0], [0, -1]].map do |across, down|
        "C#{place.call(across - down * QUARTER, down + across * QUARTER)} #{place.call(across * QUARTER - down, down * QUARTER + across)} #{place.call(-down, across)}"
      end
      note_path("M#{place.call(1, 0)}#{curves.join}Z", fill: @fill_enabled)
    end

    def note_path(line, fill:)
      return unless fill || @stroke_enabled

      style = fill ? svg_paint("fill", @fill, @matrix) : %( fill="none")
      style += %( fill-rule="evenodd") if fill && line.count("M") > 1
      @svg_shapes << "<path d=\"#{line}\"#{style}#{svg_stroke if @stroke_enabled}#{svg_blend}/>"
    end

    # Pictures that are drawn many times are in the file only once. Many never get there, because a background
    # covers them, so their encoding waits for the file.
    def note_image(source, matrix, blend: true, rendering: "pixelated")
      return if source.width.zero? || source.height.zero?

      width, height, bytes = source.width, source.height, source.bytes
      encode = -> { [Tessel::PNG.encode(Tessel::Image.from_rgba(width, height, bytes))].pack("m0") }
      name = svg_define([:image, width, height, bytes, rendering], -> { %(<image width="#{width}" height="#{height}" style="image-rendering:#{rendering}" href="data:image/png;base64,#{encode.call}"/>) })
      @svg_shapes << "<use href=\"##{name}\" transform=\"matrix(#{matrix.map { |value| svg_number(value, 6) }.join(" ")})\"#{svg_blend if blend}/>"
    end

    def svg_define(key, definition)
      @svg_definitions[key] ||= ["d#{@svg_definitions.length + 1}", definition]
      @svg_definitions[key].first
    end

    def svg_paint(name, paint, matrix)
      if paint.blend == :gradient
        kind, *numbers, colors = paint.key
        names = kind == :linear ? %w[x1 y1 x2 y2] : %w[cx cy r]
        stops = colors.each_with_index.map { |color, index| %(<stop offset="#{svg_number(index.fdiv(colors.length - 1), 6)}"#{svg_color("stop-color", "stop-opacity", color)}/>) }
        place = names.zip(numbers).map { |attribute, value| %(#{attribute}="#{svg_number(value)}") }.join(" ")
        id = svg_define([:gradient, paint.key, matrix], %(<#{kind}Gradient gradientUnits="userSpaceOnUse" #{place} gradientTransform="matrix(#{matrix.map { |value| svg_number(value, 6) }.join(" ")})">#{stops.join}</#{kind}Gradient>))
        return %( #{name}="url(##{id})")
      end
      svg_color(name, "#{name}-opacity", paint.to_bytes)
    end

    def svg_color(name, opacity, bytes)
      %( #{name}="#{format("#%02x%02x%02x", *bytes.first(3))}"#{%( #{opacity}="#{svg_number(bytes[3] / 255.0)}") if bytes[3] < 255})
    end

    def svg_stroke
      style = [svg_paint("stroke", @stroke, @matrix), %( stroke-width="#{svg_number(@stroke_weight)}" stroke-linecap="#{@stroke_cap}" stroke-linejoin="#{@stroke_join == :round ? "round" : "miter"}")]
      if @stroke_dash
        # The ends of the brush belong to a dash here, and SVG adds them.
        dashes, gaps = @stroke_dash.each_slice(2).to_a.transpose
        ends = dashes.map { |dash| [@stroke_weight, dash].min / 2 }
        lengths = dashes.each_index.flat_map { |index| [dashes[index] - ends[index] * 2, gaps[index] + ends[index] + ends[(index + 1) % ends.length]] }
        style << %( stroke-dasharray="#{lengths.map { |length| svg_number(length) }.join(" ")}" stroke-dashoffset="#{svg_number(-ends.first)}")
      end
      style.join
    end

    def svg_blend = BLEND_MODES[@blend_mode] && %( style="mix-blend-mode:#{BLEND_MODES[@blend_mode]}")

    def svg_line(points, close) = "M#{points.map { |point| svg_point(point) }.join("L")}#{"Z" if close}"

    def svg_point(point) = transform(point).map { |value| svg_number(value) }.join(" ")

    # The matrix of a picture inside of the matrix of the sketch.
    def svg_matrix(inner)
      whole = @matrix
      multiply_matrix(inner)
      @matrix
    ensure
      @matrix = whole
    end

    def svg_number(value, digits = 3)
      rounded = value.to_f.round(digits)
      rounded == rounded.to_i ? rounded.to_i : rounded
    end
  end
  private_constant :SVG
end
