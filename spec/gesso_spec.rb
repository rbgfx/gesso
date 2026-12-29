# frozen_string_literal: true

require "open3"
require "tmpdir"
require "flipbook"
require "rbgl"

RSpec.describe Gesso do
  it "filters what is drawn so far, or only a part of it" do
    sketch = Gesso::Sketch.new(width: 4, height: 2)
    sketch.background 200, 100, 0
    sketch.clip(0, 0, 2, 2) { sketch.filter :invert }
    expect([sketch.get(0, 0), sketch.get(2, 0)]).to eq([[55, 155, 255, 255], [200, 100, 0, 255]])

    sketch.filter :pixelate, 4
    sketch.filter "tint", "#000000", amount: 0.5
    expect(sketch.canvas.bytes.unpack("N*").uniq.length).to eq(1)
    sketch.set(0, 0, "#ffffff")
    expect(sketch.get(0, 0)).to eq([255, 255, 255, 255])

    expect { sketch.filter :rotate, 90 }.to raise_error(ArgumentError, "rotate changes the size of the canvas")
    expect { sketch.filter :system }.to raise_error(ArgumentError, "unknown filter: system")
    expect([sketch.canvas.width, sketch.canvas.height]).to eq([4, 2])
  end

  it "has a version number" do
    expect(Gesso::VERSION).not_to be nil
  end

  it "loads a photo upright" do
    skip "needs Tessel 0.4" unless Tessel::Image.method_defined?(:upright)

    Dir.mktmpdir do |directory|
      # A red and a blue pixel side by side, which the Exif data turns by 90 degrees.
      png = Tessel::PNG.encode(Tessel::Image.from_rgba(2, 1, [255, 0, 0, 255, 0, 0, 255, 255].pack("C*")))
      exif = "MM\0*".b + [8, 1, 0x112, 3, 1, 6, 0].pack("NnnnNnn")
      chunk = [exif.bytesize].pack("N") + "eXIf" + exif + [Zlib.crc32("eXIf".b + exif)].pack("N")
      path = File.join(directory, "photo.png")
      File.binwrite(path, png.byteslice(0, 33) + chunk + png.byteslice(33..))

      photo = nil
      Gesso.run(width: 1, height: 1) { photo = load_image(path) }
      expect([photo.width, photo.height, photo[0, 0]]).to eq([1, 2, [255, 0, 0, 255]])
    end
  end

  it "runs a headless sketch and draws shapes" do
    sketch = Gesso.run(width: 20, height: 20) do
      setup { background 0 }
      draw do
        fill 255, 0, 0
        rect 2, 2, 5, 5
      end
    end

    expect(sketch.canvas[3, 3]).to eq([255, 0, 0, 255])
    expect(sketch.frame_count).to eq(1)
  end

  it "keeps the transform stack balanced" do
    sketch = Gesso::Sketch.new(width: 10, height: 10)
    expect { sketch.pop }.to raise_error(RuntimeError)
  end

  it "returns independent headless frames and accepts hex colors" do
    sketch = Gesso::Sketch.new(width: 2, height: 1)
    sketch.draw { sketch.background(sketch.frame_count.zero? ? "#ff0000" : "#0000ff") }
    frames = Gesso::Runner::Headless.run(sketch, frames: 2)
    expect(frames.map { |image| image[0, 0] }).to eq([[255, 0, 0, 255], [0, 0, 255, 255]])
  end

  it "records the requested headless frames as a GIF" do
    Dir.mktmpdir do |directory|
      output = File.join(directory, "sketch.gif")
      sketch = Gesso.run(width: 2, height: 1) do
        setup { save_gif(output, frames: 3, fps: 10) }
        draw { background(frame_count.even? ? "#ff0000" : "#0000ff") }
      end

      frames = Flipbook.read(output)
      expect(frames.length).to eq(3)
      expect(frames.map { |frame| frame[0, 0] }).to eq([[255, 0, 0, 255], [0, 0, 255, 255], [255, 0, 0, 255]])
      expect(sketch.gif_frames_remaining).to be_nil
    end
  end

  it "keeps an existing GIF when a recording fails before its requested frames" do
    Dir.mktmpdir do |directory|
      output = File.join(directory, "sketch.gif")
      File.binwrite(output, "original")
      sketch = Gesso::Sketch.new(width: 2, height: 1)
      sketch.setup { sketch.save_gif(output, frames: 3, fps: 10) }
      sketch.draw do
        raise "drawing failed" if sketch.frame_count == 1

        sketch.background("#ff0000")
      end

      expect { Gesso::Runner::Headless.run(sketch, frames: 3) }.to raise_error("drawing failed")
      expect(File.binread(output)).to eq("original")
      expect(Dir.children(directory)).to eq(["sketch.gif"])
    end
  end

  it "transforms rectangle strokes exactly once" do
    sketch = Gesso::Sketch.new(width: 8, height: 8)
    sketch.no_fill
    sketch.stroke("#ff0000")
    sketch.translate(2, 0)
    sketch.rect(1, 1, 2, 2)
    expect(sketch.canvas[3, 1]).to eq([255, 0, 0, 255])
    expect(sketch.canvas[7, 1]).to eq([0, 0, 0, 0])
  end

  it "keeps what it recorded when the window closes early, but not when the sketch fails" do
    Dir.mktmpdir do |directory|
      record = lambda do |name, fails|
        sketch = Gesso::Sketch.new(width: 2, height: 1)
        sketch.setup { sketch.save_gif(File.join(directory, name), frames: 9, fps: 10) }
        sketch.draw { fails && sketch.frame_count == 1 ? raise("drawing failed") : sketch.background(sketch.frame_count * 100) }
        Gesso::Runner::Window.run(sketch, backend: :file, frames: 3, output_dir: File.join(directory, "frames"))
      end
      record["closed.gif", false]

      expect(Flipbook.read(File.join(directory, "closed.gif")).length).to eq(3)
      expect { record["failed.gif", true] }.to raise_error("drawing failed")
      expect(Dir.children(directory).sort).to eq(%w[closed.gif frames])
    end
  end

  it "presents a sketch through rbgl's file backend" do
    sketch = Gesso::Sketch.new(width: 2, height: 2)
    sketch.draw { sketch.background("#123456") }
    Dir.mktmpdir do |dir|
      Gesso::Runner::Window.run(sketch, backend: :file, frames: 2, output_dir: dir)
      expect(Dir[File.join(dir, "*.ppm")].length).to eq(2)
      expect(File.read(File.join(dir, "frame_00001.ppm"))).to include("18 52 86")
    end
  end

  it "runs a browser sketch through webvas' requestAnimationFrame loop" do
    require "rbgl"
    backend_class = Class.new(RBGL::GUI::Backend) do
      attr_reader :presented

      def initialize(width:, height:, **options)
        super(width, height)
        @events = [RBGL::GUI::Event.new(:mouse_press, x: 1, y: 1)]
      end

      def poll_events = [@events.shift].compact
      def present(_framebuffer) = (@presented = @pixels; true)
      def set_pixels(buffer, _width, _height) = (@pixels = buffer; true)
      def should_close? = false
      def close = nil
    end
    webvas = Module.new
    webvas.const_set(:Backend, backend_class)
    captured_window = nil
    webvas.define_singleton_method(:run) do |window, &callback|
      captured_window = window
      window.step(0.0, &callback)
    end
    stub_const("Webvas", webvas)
    $LOADED_FEATURES << "webvas.rb"

    mouse_presses = 0
    sketch = Gesso.run(width: 9, height: 9, runner: :web) do
      setup { size 4, 3 }
      mouse_pressed { mouse_presses += 1 }
      background "#123456"
    end

    expect(sketch.frame_count).to eq(1)
    expect(mouse_presses).to eq(1)
    expect(captured_window.backend.presented).to eq(sketch.canvas.bytes)
    expect([captured_window.width, captured_window.height]).to eq([4, 3])
  ensure
    $LOADED_FEATURES.delete("webvas.rb")
  end

  it "runs setup before a window or headless frame is created" do
    sketch = Gesso::Sketch.new
    sketch.setup { sketch.size(7, 5) }

    expect(sketch.prepare!).to equal(sketch)
    expect([sketch.width, sketch.height]).to eq([7, 5])
    expect(Gesso::Runner::Headless.run(sketch, frames: 1).first.width).to eq(7)
    expect(sketch.frame_count).to eq(1)
  end

  it "overlays a twiddle panel and forwards pointer input between frames" do
    sketch = Gesso::Sketch.new(width: 180, height: 90)
    clicked = []
    sketch.draw { sketch.background("#000000") }
    sketch.gui { |ui| ui.window("Controls") { clicked << ui.button("Go") } }
    sketch.frame
    expect(sketch.canvas[12, 12]).not_to eq([0, 0, 0, 255])
    sketch.handle(type: :mouse_press, x: 20, y: 40)
    sketch.frame
    sketch.handle(type: :mouse_release, x: 20, y: 40)
    sketch.frame
    expect(clicked).to eq([false, false, true])
  end

  it "keeps clicks, drags, and typing on a gui panel away from the sketch" do
    sketch = Gesso::Sketch.new(width: 320, height: 240)
    log = []
    %i[mouse_pressed mouse_released mouse_dragged key_pressed].each { |name| sketch.public_send(name) { log << name } }
    sketch.gui { |ui| ui.window("Controls", width: 120, height: 90) { ui.button("Go"); ui.input_text("name", "") } }
    send = lambda do |*event|
      sketch.handle(%i[type x y button].zip(event).to_h.compact)
      sketch.frame
      log.slice!(0..)
    end

    expect([send[:mouse_move, 30, 50], send[:mouse_press, 30, 50, 1], send[:mouse_move, 300, 200], send[:mouse_release, 300, 200, 1]].flatten).to be_empty
    expect(send[:mouse_press, 300, 200, 1]).to eq([:mouse_pressed])
    expect(sketch.mouse_pressed?).to be(true)
    expect([send[:mouse_move, 30, 50], send[:mouse_release, 30, 50, 1]]).to eq([[:mouse_dragged], [:mouse_released]])

    expect(sketch.handle(type: :key_press, key: :a) && log.slice!(0..)).to eq([:key_pressed])
    sketch.handle(type: :key_release, key: :a)
    send[:mouse_move, 30, 74]
    send[:mouse_press, 30, 74, 1]
    sketch.handle(type: :key_press, key: :a)
    expect(log).to be_empty
    expect(sketch.key_pressed?).to be(false)
  end

  it "shares the clipboard of the window with a gui panel only if the window and twiddle can" do
    require "twiddle"
    window_class = Struct.new(:clipboard_text, :available) do
      def clipboard_available? = available
    end
    context_class = Class.new do
      class << self
        attr_accessor :clipboards
      end

      def frame(events:) = nil
      def render(canvas) = nil
    end
    current = Class.new(context_class) { define_method(:initialize) { |font: nil, clipboard: :own| self.class.clipboards << clipboard } }
    released = Class.new(context_class) { define_method(:initialize) { |font: nil| self.class.clipboards << :own } }
    window = window_class.new("shared", true)

    shared = [[current, window], [current, window_class.new("shared", false)], [current, Object.new], [released, window]].map do |context, target|
      stub_const("Twiddle::Context", context)
      context.clipboards = []
      sketch = Gesso::Sketch.new(width: 2, height: 2)
      sketch.gui {}
      sketch.apply_window_settings(target)
      2.times { sketch.frame }
      context.clipboards
    end
    expect(shared).to eq([[window], [:own], [:own], [:own]])
  end

  it "leaves a second button to where the first one went down" do
    sketch = Gesso::Sketch.new(width: 200, height: 100)
    seen = []
    sketch.mouse_pressed { seen << [:press, sketch.mouse_button] }
    sketch.mouse_released { seen << [:release, sketch.mouse_button] }
    sketch.gui { |ui| ui.window("Controls", x: 100, y: 0, width: 80, height: 80) { ui.button("Go") } }
    send = lambda do |type, x = nil, button = nil|
      sketch.handle({ type: type, x: x, y: 40, button: button }.compact)
      sketch.frame
      seen.slice!(0..)
    end
    sketch.frame

    expect([send[:mouse_press, 20, 1], send[:mouse_press, 120, 3], send[:mouse_release, 120, 1], send[:mouse_release, 120, 3]]).to eq([[[:press, 1]], [[:press, 3]], [[:release, 1]], [[:release, 3]]])
    expect([send[:mouse_press, 120, 1], send[:mouse_press, 20, 3], send[:mouse_release, 20, 3]]).to all(be_empty)
    # A window without focus may never tell that the button went up.
    send[:mouse_press, 120, 1]
    send[:blur]
    expect(send[:mouse_press, 20, 1]).to eq([[:press, 1]])
  end

  it "names the button of the last press or release on the sketch" do
    sketch = Gesso::Sketch.new(width: 200, height: 100)
    seen = []
    sketch.mouse_pressed { seen << sketch.mouse_button }
    sketch.mouse_released { seen << sketch.mouse_button }
    sketch.gui { |ui| ui.window("Controls", x: 100, y: 0, width: 80, height: 80) { ui.button("Go") } }
    send = lambda do |x, **button|
      %i[mouse_move mouse_press mouse_release].each do |type|
        sketch.handle(type: type, x: x, y: 40, **button)
        sketch.frame
      end
      sketch.mouse_button
    end

    expect(sketch.mouse_button).to be_nil
    expect(send[20, button: 1, button_name: :right]).to eq(:right)
    expect(send[120, button: 0, button_name: :left]).to eq(:right)
    expect(send[20, button: 5]).to eq(:right)
    expect(send[20, button: 3]).to eq(3)
    expect(seen).to eq([:right, :right, 3, 3])
  end

  it "finishes fractional ellipse strokes after rounding their endpoints" do
    sketch = Gesso::Sketch.new(width: 32, height: 32)
    sketch.circle(16.3, 15.7, 8.2)
    expect(sketch.canvas[16, 8][3]).to eq(255)
  end

  it "dispatches drag events and rejects invalid timing" do
    sketch = Gesso::Sketch.new(width: 4, height: 4)
    dragged = 0
    sketch.mouse_dragged { dragged += 1 }
    sketch.handle(type: :mouse_press, x: 1, y: 1)
    sketch.handle(type: :mouse_move, x: 2, y: 2)

    expect(dragged).to eq(1)
    expect { sketch.frame_rate(0) }.to raise_error(ArgumentError)
    expect { sketch.frame_rate(Float::INFINITY) }.to raise_error(ArgumentError)
    expect { sketch.size(0, 4) }.to raise_error(ArgumentError)
  end

  it "provides deterministic bounded noise" do
    sketch = Gesso::Sketch.new(seed: 7)
    first = sketch.noise(1.25, 2.5, 3.75)
    expect(first).to be_between(0.0, 1.0)
    expect(sketch.noise(1.25, 2.5, 3.75)).to eq(first)
    sketch.noise_seed(8)
    expect(sketch.noise(1.25, 2.5, 3.75)).not_to eq(first)
  end

  it "adds octaves to noise" do
    sketch = Gesso::Sketch.new(seed: 7)
    first, second = sketch.noise(1.25, 2.5, 3.75), sketch.noise(2.5, 5, 7.5)
    sketch.noise_detail(2, 0.25)
    expect(sketch.noise(1.25, 2.5, 3.75)).to be_within(1e-12).of((first + second * 0.25) / 1.25)
    expect(sketch.create_graphics(2, 2).noise(1.25, 2.5, 3.75)).to eq(sketch.noise(1.25, 2.5, 3.75))
    sketch.noise_detail(6)
    expect(Array.new(500) { |x| sketch.noise(x * 0.13, 4) }).to all(be_between(0, 1))
    [[0], [17], [3, 1.5], [3, -0.1]].each { |arguments| expect { sketch.noise_detail(*arguments) }.to raise_error(ArgumentError, /1 to 16 octaves/) }
  end

  it "multiplies the transform with a matrix" do
    sketch, expected = Array.new(2) { Gesso::Sketch.new(width: 30, height: 30).tap { |canvas| canvas.translate(12, 4) } }
    sketch.apply_matrix(Math.cos(0.4), Math.sin(0.4), -Math.sin(0.4), Math.cos(0.4), 3, 5)
    expected.translate(3, 5)
    expected.rotate(0.4)
    [sketch, expected].each { |canvas| canvas.rect(0, 0, 10, 8) }
    expect(sketch.canvas.bytes).to eq(expected.canvas.bytes)
  end

  it "varies noise between positions for seeds of every size" do
    levels = [nil, 7, -7, 2**64, 2**2000].map do |seed|
      sketch = seed ? Gesso::Sketch.new(seed: seed) : Gesso::Sketch.new
      Array.new(10) { |x| sketch.noise(x) }
    end

    expect(levels.map { |values| values.uniq.length }).to all(eq(10))
    expect(levels[1].first).to be_within(1e-9).of(0.28352720936527476)
  end

  it "supports RGB and HSB color ranges" do
    sketch = Gesso::Sketch.new(width: 1, height: 1)
    sketch.color_mode(:hsb, 360, 100, 100)
    sketch.background(0, 100, 100)
    expect(sketch.canvas[0, 0]).to eq([255, 0, 0, 255])
    sketch.background(120, 100, 100)
    expect(sketch.canvas[0, 0]).to eq([0, 255, 0, 255])
    sketch.color_mode(:rgb, 1, 1, 1, 1)
    sketch.background(0.5, 0.25, 1.0, 0.5)
    expect(sketch.canvas[0, 0]).to eq([128, 64, 255, 128])
    sketch.color_mode(:rgb, 255)
    sketch.background(32, 128)
    expect(sketch.canvas[0, 0]).to eq([32, 32, 32, 128])
    expect { sketch.color_mode(:cmyk) }.to raise_error(ArgumentError)
    expect { sketch.color_mode(:rgb, 0) }.to raise_error(ArgumentError)
    expect { sketch.color_mode(:rgb, Float::INFINITY) }.to raise_error(ArgumentError)
  end

  it "enlarges the pixels of an image evenly, also after quarter turns" do
    image = Tessel::Image.from_rgba(8, 8, Array.new(64) { |index| [index % 8 + 1, index / 8 + 1, 0, 255] }.flatten.pack("C*"))
    4.times do |quarters|
      sketch = Gesso::Sketch.new(width: 20, height: 20)
      sketch.translate(10, 10)
      sketch.rotate(Math::PI / 2 * quarters)
      sketch.scale(1.5)
      sketch.image(image, -4, -4)
      rows = Array.new(12) { |y| Array.new(12) { |x| sketch.canvas[x + 4, y + 4].first(2) } }
      # Each pixel takes one place or two in turn, so all pairs of neighbors fill three.
      [rows, rows.transpose].each do |lines|
        widths = lines.map { |line| line.chunk_while { |left, right| left == right }.map(&:length) }
        expect(widths.uniq).to eq([widths.first])
        expect(widths.first.each_cons(2).map(&:sum).uniq).to eq([3])
      end
    end
  end

  it "places and turns images around their center" do
    sketch = Gesso::Sketch.new(width: 9, height: 9)
    picture = Tessel::Image.from_rgba(4, 2, ([[255, 0, 0, 255]] * 8).flatten.pack("C*"))
    painted = lambda do
      9.times.to_a.product(9.times.to_a).select { |x, y| sketch.canvas[x, y] == [255, 0, 0, 255] }.transpose.map(&:minmax)
    end
    sketch.background(0)
    sketch.image_mode(:center)
    sketch.image(picture, 4, 4)
    expect(painted.call).to eq([[2, 5], [3, 4]])

    sketch.background(0)
    sketch.translate(4, 4)
    sketch.rotate(Math::PI / 2)
    sketch.image(picture, 0, 0)
    expect(painted.call).to eq([[3, 4], [2, 5]])

    sketch.background(0)
    sketch.reset_matrix
    sketch.image(picture, 4, 4, 2, 4)
    expect(painted.call).to eq([[3, 4], [2, 5]])
    expect { sketch.image_mode(:radius) }.to raise_error(ArgumentError, /:corner or :center/)
  end

  it "shears shapes along one axis" do
    { shear_x: [[5, 5], [1, 5]], shear_y: [[5, 5], [5, 1]] }.each do |shear, (inside, outside)|
      sketch = Gesso::Sketch.new(width: 8, height: 8)
      sketch.background(0)
      sketch.no_stroke
      sketch.fill(255)
      sketch.public_send(shear, Math::PI / 4)
      sketch.rect(0, 0, *(shear == :shear_x ? [2, 8] : [8, 2]))
      expect(sketch.canvas[*inside]).to eq([255, 255, 255, 255])
      expect(sketch.canvas[*outside]).to eq([0, 0, 0, 255])
    end
  end

  it "spreads random numbers around a mean" do
    sketch = Gesso::Sketch.new(seed: 1)
    values = Array.new(20_000) { sketch.random_gaussian(50, 10) }
    expect(values.sum / values.size).to be_within(0.5).of(50)
    expect(values.count { |value| (40..60).cover?(value) }.fdiv(values.size)).to be_within(0.02).of(0.683)

    sketch.random_seed(3)
    first = sketch.random_gaussian
    sketch.random_seed(3)
    expect(sketch.random_gaussian).to eq(first)
  end

  it "supports rectangle and ellipse coordinate modes" do
    sketch = Gesso::Sketch.new(width: 10, height: 10)
    sketch.no_stroke
    sketch.fill(255, 0, 0)
    sketch.rect_mode(:center)
    sketch.rect(5, 5, 4, 4)
    expect(sketch.canvas[3, 3]).to eq([255, 0, 0, 255])
    sketch.background(0)
    sketch.ellipse_mode(:radius)
    sketch.ellipse(5, 5, 2, 1)
    expect(sketch.canvas[5, 5]).to eq([255, 0, 0, 255])
    expect { sketch.rect_mode(:radius) }.to raise_error(ArgumentError)
    expect { sketch.ellipse_mode(:corner) }.not_to raise_error
  end

  it "draws rectangles like polygons with the same corners" do
    values = Random.new(3)
    200.times do
      left, top, right, bottom = Array.new(4) { values.rand(-60..180) / 4.0 }
      drawn, expected = Array.new(2) { Gesso::Sketch.new(width: 32, height: 24) }
      [drawn, expected].each do |sketch|
        sketch.scale(-1, 0.5) if left > 30
        sketch.translate(-20.25, 3)
        sketch.fill(200, 40, 40)
        sketch.no_stroke if top > 30
        sketch.no_fill if bottom > 35
      end
      drawn.rect(left, top, right - left, bottom - top)
      expected.quad(left, top, right, top, right, bottom, left, bottom)
      expect(drawn.canvas.bytes == expected.canvas.bytes).to be(true), "differs for #{[left, top, right, bottom]}"
    end
  end

  it "rounds the corners of rectangles" do
    sketch = Gesso::Sketch.new(width: 40, height: 30)
    sketch.no_stroke
    sketch.fill 255, 0, 0
    filled = ->((x, y)) { sketch.get(x, y)[3] == 255 }
    sketch.rect 5, 5, 20, 10, 4
    expect([[5, 5], [24, 5], [24, 14], [5, 14]].map(&filled)).to all(be(false))
    expect([[9, 5], [5, 9], [24, 10], [15, 14], [6, 7]].map(&filled)).to all(be(true))

    sketch.canvas.clear([0, 0, 0, 0])
    sketch.square 10, 5, 20, 100
    expect([[11, 6], [28, 23], [20, 5], [20, 24], [10, 15]].map(&filled)).to eq([false, false, true, true, true])
  end

  it "applies stroke weight and honors no_stroke for points" do
    sketch = Gesso::Sketch.new(width: 12, height: 12)
    sketch.no_fill
    sketch.stroke("#ff0000")
    sketch.stroke_weight(3)
    sketch.line(2, 6, 9, 6)
    expect(sketch.canvas[5, 7]).to eq([255, 0, 0, 255])
    expect(sketch.canvas[5, 5]).to eq([255, 0, 0, 255])

    sketch.background(0)
    sketch.no_stroke
    sketch.point(5, 5)
    expect(sketch.canvas[5, 5]).to eq([0, 0, 0, 255])
  end

  it "blends a translucent stroke once per pixel" do
    [1, 5].each do |weight|
      sketch = Gesso::Sketch.new(width: 20, height: 20)
      sketch.background(255)
      sketch.no_fill
      sketch.stroke(255, 0, 0, 128)
      sketch.stroke_weight(weight)
      sketch.rect(5, 5, 9, 9)

      expect(sketch.canvas.bytes.unpack("N*").uniq).to contain_exactly(0xffffffff, 0xff7f7fff)
    end
  end

  it "accepts every channel value" do
    sketch = Gesso::Sketch.new(width: 4, height: 4)
    sketch.background(35)
    sketch.fill(35, 1, 2)
    sketch.stroke(35, 3, 4)
    sketch.rect(0, 0, 3, 3)

    expect(sketch.canvas[3, 0]).to eq([35, 3, 4, 255])
    expect(sketch.canvas[1, 1]).to eq([35, 1, 2, 255])
  end

  it "blends translucent shapes over few or many colors and past the canvas edge" do
    [[[10, 20, 30, 255]], (0...1024).map { |index| [index % 256, index / 4, 90, 255] }].each do |colors|
      sketch = Gesso::Sketch.new(width: 32, height: 32)
      sketch.no_stroke
      1024.times { |index| sketch.set(index % 32, index / 32, colors[index % colors.length]) }
      before = sketch.canvas.dup
      sketch.fill 200, 100, 50, 128
      sketch.circle 28, 16, 10
      mask = Gesso::Sketch.new(width: 32, height: 32).tap { |opaque| opaque.no_stroke; opaque.circle 28, 16, 10 }.canvas

      1024.times do |index|
        x, y = index % 32, index / 32
        before.fill_rect(x, y, 1, 1, [200, 100, 50, 128], blend: :alpha) if mask[x, y][3] == 255
      end
      expect(sketch.canvas.bytes == before.bytes).to be(true)
    end
  end

  it "leaves color arrays unchanged" do
    sketch = Gesso::Sketch.new(width: 1, height: 1)
    color = [1, 2, 3, 4]
    2.times { sketch.background(color) }
    sketch.background("#010203", 4)

    expect(color).to eq([1, 2, 3, 4])
    expect(sketch.canvas[0, 0]).to eq([1, 2, 3, 4])
  end

  it "returns the lower bound for an empty random range" do
    sketch = Gesso::Sketch.new
    expect([sketch.random(0), sketch.random(5, 5), sketch.random(5, 2)]).to eq([0.0, 5.0, 5.0])
  end

  it "starts every frame with a fresh transform" do
    sketch = Gesso::Sketch.new(width: 12, height: 4)
    sketch.draw do
      sketch.background(0)
      sketch.push
      sketch.translate(4, 0)
      sketch.no_stroke
      sketch.fill(255)
      sketch.rect(0, 0, 2, 2)
    end
    3.times { sketch.frame }

    expect(sketch.canvas[4, 0]).to eq([255, 255, 255, 255])
    expect { sketch.pop; sketch.pop }.to raise_error(RuntimeError)
  end

  it "reports the previous frame's mouse position while drawing" do
    sketch = Gesso::Sketch.new(width: 4, height: 4)
    positions = []
    sketch.draw { positions << [sketch.pmouse_x, sketch.mouse_x] }
    sketch.handle(type: :mouse_press, x: 1, y: 1)
    sketch.frame
    [2, 3].each { |x| sketch.handle(type: :mouse_move, x: x, y: 1) }
    2.times { sketch.frame }

    expect(positions).to eq([[0, 1], [1, 3], [3, 3]])
  end

  it "applies transforms to images and text" do
    source = Tessel::Image.from_rgba(2, 1, [255, 0, 0, 255, 0, 0, 255, 255].pack("C*"))
    sketch = Gesso::Sketch.new(width: 8, height: 8)
    sketch.translate(4, 2)
    sketch.image(source, 0, 0)
    expect([sketch.canvas[4, 2], sketch.canvas[5, 2]]).to eq([[255, 0, 0, 255], [0, 0, 255, 255]])

    sketch.background(0)
    sketch.rotate(Math::PI / 2)
    sketch.scale(2)
    sketch.image(source, 0, 0)
    expect([[2, 2], [3, 3], [2, 4], [3, 5]].map { |point| sketch.canvas[*point] }).to eq([[255, 0, 0, 255]] * 2 + [[0, 0, 255, 255]] * 2)

    plain, moved = [0, 3].map do |offset|
      text = Gesso::Sketch.new(width: 12, height: 12)
      text.translate(offset, offset)
      text.text("L", 0, 0)
      text.canvas
    end
    expect(moved.crop(3, 3, 8, 8).bytes).to eq(plain.crop(0, 0, 8, 8).bytes)
  end

  it "tints images by multiplying their channels" do
    source = Tessel::Image.from_rgba(3, 1, [255, 200, 100, 255, 255, 255, 255, 128, 9, 9, 9, 0].pack("C*"))
    original = source.bytes
    drawn = lambda do |*tint|
      sketch = Gesso::Sketch.new(width: 3, height: 1)
      sketch.tint(*tint)
      sketch.image(source, 0, 0)
      sketch.canvas.bytes.unpack("C*").each_slice(4).to_a
    end

    expect(drawn.call(255, 128, 0)).to eq([[255, 100, 0, 255], [255, 128, 0, 128], [0, 0, 0, 0]])
    expect(drawn.call(255, 51)).to eq([[255, 200, 100, 51], [255, 255, 255, 26], [0, 0, 0, 0]])
    expect(drawn.call("#0000ff")).to eq([[0, 0, 100, 255], [0, 0, 255, 128], [0, 0, 0, 0]])
    expect(drawn.call(255).flatten.pack("C*")).to eq(original.byteslice(0, 8) + "\0" * 4)
    expect(drawn.call(255, 0).flatten).to all(eq(0))
    expect(source.bytes).to eq(original)
  end

  it "draws a scaled or tinted image again after it changed" do
    source = Tessel::Image.new(2, 2, fill: [200, 100, 50, 255])
    sketch = Gesso::Sketch.new(width: 4, height: 4)
    drawn = lambda do |*tint, size: nil|
      sketch.background(0)
      tint.empty? ? sketch.no_tint : sketch.tint(*tint)
      sketch.image(source, 0, 0, *size)
      [sketch.canvas[0, 0], sketch.canvas[3, 3]]
    end

    2.times { expect(drawn.call(255, 0, 0)).to eq([[200, 0, 0, 255], [0, 0, 0, 255]]) }
    expect(drawn.call(255, 0, 0, size: [4, 4])).to eq([[200, 0, 0, 255]] * 2)
    expect(drawn.call(0, 255, 0, size: [4, 4])).to eq([[0, 100, 0, 255]] * 2)
    2.times { expect(drawn.call(size: [4, 4])).to eq([[200, 100, 50, 255]] * 2) }
    source[0, 0] = [10, 20, 30, 255]
    expect(drawn.call(size: [4, 4])).to eq([[10, 20, 30, 255], [200, 100, 50, 255]])
    expect(drawn.call(255, 0, 0)).to eq([[10, 0, 0, 255], [0, 0, 0, 255]])
  end

  it "tints scaled and rotated images until no_tint, but not text" do
    source = Tessel::Image.new(1, 1, fill: "#ffffff")
    sketch = Gesso::Sketch.new(width: 40, height: 20)
    sketch.color_mode(:hsb, 360, 100, 100)
    sketch.tint(120, 100, 100)
    sketch.image(source, 0, 0, 4, 4)
    sketch.push
    sketch.translate(20, 0)
    sketch.rotate(Math::PI / 2)
    sketch.image(source, 0, 0, 4, 4)
    sketch.pop
    expect([sketch.canvas[3, 3], sketch.canvas[17, 2]]).to eq([[0, 255, 0, 255]] * 2)

    sketch.text_align(:left, :bottom)
    sketch.text("#", 0, 20)
    expect(sketch.canvas.crop(0, 5, 40, 15).bytes.unpack("N*").uniq).to include(0xffffffff)

    sketch.no_tint
    sketch.image(source, 0, 0)
    expect(sketch.canvas[0, 0]).to eq([255, 255, 255, 255])
  end

  it "limits every kind of drawing to the rectangle of clip" do
    drawings = {
      background: ->(sketch) { sketch.background(255) },
      rect: ->(sketch) { sketch.rect(0, 0, 40, 30) },
      circle: ->(sketch) { sketch.circle(20, 15, 40) },
      smooth: ->(sketch) { sketch.smooth && sketch.circle(20, 15, 40) },
      line: ->(sketch) { sketch.stroke_weight(60) && sketch.line(0, 15, 40, 15) },
      multiply: ->(sketch) { sketch.blend_mode(:multiply) && sketch.rect(0, 0, 40, 30) },
      image: ->(sketch) { sketch.image(Tessel::Image.new(40, 30, fill: "#ffffff"), 0, 0) },
      pixels: ->(sketch) { sketch.load_pixels.fill(255) && sketch.update_pixels }
    }
    inside = [*0...30].product([*0...40]).map { |y, x| (10...22).cover?(x) && (5...12).cover?(y) }
    drawings.each do |name, drawing|
      sketch = Gesso::Sketch.new(width: 40, height: 30)
      sketch.background("#102030")
      before = sketch.canvas.bytes.unpack("N*")
      sketch.fill("#804020")
      sketch.stroke("#804020")
      sketch.clip(10, 5, 12, 7) { drawing.call(sketch) }

      expect(sketch.canvas.bytes.unpack("N*").zip(before).map { |now, old| now != old }).to eq(inside), name.to_s
    end
  end

  it "nests clips, follows scale and quarter turns, and ends a clip after an error" do
    sketch = Gesso::Sketch.new(width: 20, height: 20)
    area = lambda do
      white = [*0...20].product([*0...20]).select { |y, x| sketch.canvas[x, y] == [255, 255, 255, 255] }
      sketch.background(0)
      [*white.map(&:last).minmax, *white.map(&:first).minmax, white.length]
    end
    white = -> { sketch.background(255) }

    expect(sketch.clip(2, 2, 10, 10) { sketch.clip(8, 6, 10, 10, &white); :result }).to eq(:result)
    expect(area.call).to eq([8, 11, 6, 11, 24])
    sketch.clip(15, 18, -5, 50, &white)
    expect(area.call).to eq([10, 14, 18, 19, 10])
    sketch.clip(30, 30, 5, 5, &white)
    expect(area.call.last).to eq(0)

    sketch.scale(2)
    sketch.translate(5, 1)
    sketch.rotate(Math::PI / 2)
    sketch.clip(0, 0, 3, 2, &white)
    expect(area.call).to eq([6, 9, 2, 7, 24])

    sketch.rotate(0.3)
    expect { sketch.clip(0, 0, 3, 2, &white) }.to raise_error(ArgumentError, /not turned or sheared/)
    expect { sketch.clip(0, 0, 3, 2) }.to raise_error(ArgumentError, /block/)
    sketch.reset_matrix
    expect { sketch.clip(0, 0, 3, 2) { raise "stop" } }.to raise_error("stop")
    white.call
    expect(area.call.last).to eq(400)
  end

  it "draws layers from create_graphics that keep their own pixels and styles" do
    sketch = Gesso::Sketch.new(width: 8, height: 8)
    sketch.background("#0000ff")
    layer = sketch.create_graphics(4, 4)
    layer.no_stroke
    layer.fill("#ff0000")
    layer.rect(0, 0, 2, 4)
    sketch.image(layer, 2, 2)

    expect([layer.width, layer.height]).to eq([4, 4])
    expect([[1, 2], [2, 2], [4, 2]].map { |x, y| sketch.canvas[x, y] }).to eq([[0, 0, 255, 255], [255, 0, 0, 255], [0, 0, 255, 255]])

    layer.background(0, 0)
    sketch.tint(255, 128)
    sketch.image(layer, 4, 4)
    sketch.no_stroke
    sketch.rect(6, 6, 2, 2)
    expect([sketch.canvas[4, 4], sketch.canvas[7, 7]]).to eq([[0, 0, 255, 255], [255, 255, 255, 255]])
    expect(sketch.create_graphics(2, 2) { |new_layer| new_layer.background("#f00") }.canvas[1, 1]).to eq([255, 0, 0, 255])
    expect { sketch.create_graphics(0, 4) }.to raise_error(ArgumentError, "size must be positive")
  end

  describe "dashes" do
    let(:sketch) { described_class::Sketch.new(width: 40, height: 20) }

    # The first and last column of each dash in a row.
    def dashes_in(row)
      sketch.canvas.width.times.select { |x| sketch.canvas[x, row] == [0, 0, 0, 255] }.slice_when { |left, right| right > left + 1 }.map { |run| [run.first, run.last] }
    end

    [1, 3].each do |weight|
      it "are as long as they say with a weight of #{weight}" do
        sketch.background 255
        sketch.stroke_weight weight
        sketch.stroke_dash 6, 4
        sketch.line 2, 10, 32, 10

        lengths = dashes_in(10).map { |left, right| right - left + 1 }
        expect(dashes_in(10).map(&:first).each_cons(2).map { |left, right| right - left }).to all(eq(10))
        expect(lengths.first(3)).to all(be_between(5, 7))
      end
    end

    it "move back along the path by an offset" do
      firsts = [0, 3, 10_003, -7].map do |offset|
        sketch.background 255
        sketch.stroke_dash 6, 4, offset: offset
        sketch.line 2, 10, 32, 10
        dashes_in(10).map(&:first)
      end
      expect(firsts[1][1, 2]).to eq(firsts[0][1, 2].map { |left| left - 3 })
      expect(firsts[2..]).to all(eq(firsts[1]))
      expect { sketch.stroke_dash 6, 4, offset: Float::NAN }.to raise_error(ArgumentError, "stroke_dash offset must be finite")

      sketch.record_svg
      sketch.stroke_weight 1
      sketch.stroke_dash 6, 4, offset: 3
      sketch.line 2, 10, 32, 10
      expect(sketch.to_svg).to include('stroke-dasharray="5 5" stroke-dashoffset="2.5"')
    end

    it "go on around a corner, and end with stroke_dash without lengths" do
      sketch.background 255
      sketch.no_fill
      sketch.stroke_dash 5
      sketch.rect 1, 1, 12, 12
      painted = (1..13).count { |y| sketch.canvas[13, y] == [0, 0, 0, 255] }
      expect(painted).to be_between(4, 9)

      sketch.stroke_dash
      sketch.rect 1, 1, 12, 12
      expect((1..13).count { |y| sketch.canvas[13, y] == [0, 0, 0, 255] }).to eq(13)
      expect { sketch.stroke_dash 3, 0 }.to raise_error(ArgumentError, "stroke_dash needs positive lengths")
    end
  end

  it "draws a part of an image" do
    sketch = described_class::Sketch.new(width: 8, height: 4)
    sheet = Tessel::Image.new(4, 2, fill: "#ff0000").fill_rect(2, 0, 2, 2, "#0000ff")
    sketch.image sheet, 0, 0, 4, 4, 2, 0, 2, 2
    sketch.image sheet, 5, 1, nil, nil, 1, 0, 2, 1

    expect([sketch.canvas[0, 0], sketch.canvas[3, 3], sketch.canvas[4, 0]]).to eq([[0, 0, 255, 255], [0, 0, 255, 255], [0, 0, 0, 0]])
    expect([sketch.canvas[5, 1], sketch.canvas[6, 1], sketch.canvas[5, 2]]).to eq([[255, 0, 0, 255], [0, 0, 255, 255], [0, 0, 0, 0]])
    expect { sketch.image sheet, 0, 0, 4, 4, 2 }.to raise_error(ArgumentError, /left, top, width, and height/)
  end

  it "takes an image as the background, and the name of a color as a symbol" do
    sketch = described_class::Sketch.new(width: 4, height: 4)
    sketch.background Tessel::Image.new(2, 2, fill: "#102030")
    expect(sketch.canvas.bytes).to eq(Tessel::Image.new(4, 4, fill: "#102030").bytes)
    sketch.background sketch.create_graphics(4, 4) { |layer| layer.background :red }
    expect(sketch.canvas[3, 3]).to eq([255, 0, 0, 255])
    sketch.background :red, 100
    expect(sketch.canvas[0, 0]).to eq([255, 0, 0, 100])
  end

  it "rounds each corner of a rectangle with its own radius" do
    sketch = described_class::Sketch.new(width: 20, height: 20)
    sketch.no_stroke
    sketch.rect 0, 0, 20, 20, 8, 0, 8, 0
    expect([[0, 0], [19, 0], [19, 19], [0, 19]].map { |x, y| sketch.canvas[x, y].last }).to eq([0, 255, 0, 255])
    same = [[6], [6, 6, 6, 6]].map do |radii|
      described_class::Sketch.new(width: 20, height: 20).tap { |copy| copy.rect(1, 1, 17, 15, *radii) }.canvas.bytes
    end
    expect(same.uniq.length).to eq(1)
    expect { sketch.rect 0, 0, 9, 9, 1, 2 }.to raise_error(ArgumentError, /four corners/)
  end

  describe "smooth" do
    # Returns how many pixels the white shape covers.
    def area(&block)
      sketch = Gesso::Sketch.new(width: 60, height: 60)
      sketch.background(0)
      sketch.fill(255)
      sketch.stroke(255)
      sketch.smooth
      sketch.instance_eval(&block)
      sketch.canvas.bytes.bytes.each_slice(4).sum { |red, *| red } / 255.0
    end

    it "covers the exact area of shapes and lines, also when they are rotated or cut off" do
      expect(area { no_stroke; circle 30, 30, 20 }).to be_within(12).of(Math::PI * 400)
      expect(area { no_stroke; circle 0, 0, 20 }).to be_within(4).of(Math::PI * 100)
      expect(area { no_stroke; rect 10.25, 10.5, 20.5, 10.25 }).to be_within(0.5).of(210.125)
      expect(area { no_stroke; translate 30, 30; rotate 0.4; rect(-10, -15, 20, 30) }).to be_within(1).of(600)
      expect(area { stroke_weight 5; line 15, 20, 45, 40 }).to be_within(1).of(Math.hypot(30, 20) * 5 + Math::PI * 6.25)
      expect(area { stroke_weight 5; stroke_cap :square; line 45, 20, 15, 40 }).to be_within(1).of(Math.hypot(30, 20) * 5 + 25)
      expect(area { stroke_weight 8; point 30, 30 }).to be_within(1).of(Math::PI * 16)
      expect(area { no_stroke; circle 200, 30, 20; line(-50, -50, -20, -10) }).to eq(0)
    end

    it "covers each pixel of a translucent outline once" do
      expect(area { no_fill; stroke 255, 128; stroke_weight 4; circle 30, 30, 20 }).to be_within(3).of(Math::PI * 160 * 128 / 255)
    end

    it "keeps straight thin lines sharp and works with the other blend modes and on layers" do
      draw = lambda do |sketch, smooth|
        sketch.smooth(smooth)
        sketch.stroke(255, 0, 0)
        sketch.rect(10, 10, 20, 20)
        sketch.line(5, 40, 50, 40)
      end
      images = [false, true].map { |smooth| Gesso::Sketch.new(width: 60, height: 60).tap { |sketch| draw.call(sketch, smooth) }.canvas }
      # The round ends of the line fade out.
      images.each { |image| [5, 50].each { |x| image[x, 40] = [0, 0, 0, 0] } }
      expect(images.last.bytes).to eq(images.first.bytes)

      expect(area { blend_mode :add; no_stroke; fill 100; 2.times { circle 30, 30, 20 } }).to be_within(12).of(Math::PI * 400 * 200 / 255)
      layer = Gesso::Sketch.new.create_graphics(60, 60).tap { |graphics| graphics.smooth; graphics.no_stroke; graphics.fill(200, 100, 50); graphics.circle(30, 30, 20) }
      pixels = layer.canvas.bytes.bytes.each_slice(4).select { |pixel| pixel[3].positive? }
      expect(pixels.map { |pixel| pixel.first(3) }.uniq).to eq([[200, 100, 50]])
      expect(pixels.map(&:last).uniq.length).to be > 10
    end

    it "goes back to hard edges with no_smooth" do
      expect(area { no_smooth; no_stroke; circle 30, 30, 20 } % 1).to eq(0)
    end
  end

  describe "blend_mode" do
    def painted(mode, color, background)
      sketch = Gesso::Sketch.new(width: 12, height: 12)
      sketch.background(background)
      sketch.blend_mode(mode)
      sketch.no_stroke
      sketch.fill(color)
      sketch.rect(0, 0, 4, 4)
      sketch.get(1, 1)
    end

    it "mixes a color with the canvas in every mode" do
      opaque = %i[blend add subtract multiply screen lightest darkest difference].to_h { |mode| [mode, painted(mode, [200, 100, 0], [100, 50, 40])] }
      expect(opaque).to eq(
        blend: [200, 100, 0, 255], add: [255, 150, 40, 255], subtract: [0, 0, 40, 255], multiply: [78, 20, 0, 255],
        screen: [222, 130, 40, 255], lightest: [200, 100, 40, 255], darkest: [100, 50, 0, 255], difference: [100, 50, 40, 255]
      )
      faint = %i[add subtract multiply screen lightest darkest difference].to_h { |mode| [mode, painted(mode, [200, 100, 0, 51], [100, 50, 40])] }
      expect(faint).to eq(
        add: [140, 70, 40, 255], subtract: [60, 30, 40, 255], multiply: [96, 44, 32, 255],
        screen: [124, 66, 40, 255], lightest: [120, 60, 40, 255], darkest: [100, 50, 32, 255], difference: [100, 50, 40, 255]
      )
    end

    it "takes opacity away and keeps the color with :remove" do
      [[4, 4], [40, 30]].each do |size|
        layer = Gesso::Sketch.new(width: size.first, height: size.last)
        layer.background(200, 100, 50)
        layer.no_stroke
        layer.blend_mode(:remove)
        layer.fill(9, 9, 9, 55)
        layer.rect(0, 0, size.first, 2)
        expect(layer.canvas[1, 1]).to eq([200, 100, 50, 200])
        layer.fill(9)
        layer.rect(0, 0, size.first, 1)
        layer.image(Tessel::Image.from_rgba(1, 1, [1, 2, 3, 255].pack("C4")), 2, 1)
        expect([layer.canvas[1, 0], layer.canvas[1, 1], layer.canvas[2, 1], layer.canvas[1, 3]]).to eq([[0, 0, 0, 0], [200, 100, 50, 200], [0, 0, 0, 0], [200, 100, 50, 255]])
      end
    end

    it "mixes large shapes like single pixels" do
      noise = Random.new(3).bytes(30 * 20 * 4)
      [false, true].each do |translucent|
        3.step(noise.bytesize - 1, 4) { |place| noise.setbyte(place, 255) } unless translucent
        noise.setbyte(403, 9) if translucent
        %i[add subtract multiply screen lightest darkest difference].each do |mode|
          whole, single = Array.new(2) do
            Gesso::Sketch.new(width: 30, height: 20).tap do |sketch|
              sketch.image(Tessel::Image.from_rgba(30, 20, noise), 0, 0)
              sketch.blend_mode(mode)
              sketch.no_stroke
              sketch.fill(200, 92, 45, 170)
            end
          end
          whole.rect(0, 0, 30, 20)
          20.times { |y| 30.times { |x| single.rect(x, y, 1, 1) } }
          expect(whole.canvas.bytes == single.canvas.bytes).to be(true), mode.inspect
        end
      end
    end

    it "draws unchanged colors on the empty parts of a layer and adds up light there" do
      layer = Gesso::Sketch.new(width: 40, height: 40).create_graphics(8, 8)
      layer.no_stroke
      layer.blend_mode(:add)
      layer.fill(255, 0, 100, 100)
      layer.rect(0, 0, 8, 4)
      expect([layer.get(0, 0), layer.get(0, 5)]).to eq([[255, 0, 100, 100], [0, 0, 0, 0]])
      layer.rect(0, 0, 8, 4)
      expect(layer.get(0, 0)).to eq([255, 0, 100, 200])
      layer.rect(0, 0, 8, 4)
      expect(layer.get(0, 0)).to eq([255, 0, 118, 255])

      layer.background(100, 100, 100, 128)
      layer.blend_mode(:multiply)
      layer.fill(0, 255, 0)
      layer.rect(0, 0, 8, 4)
      expect(layer.get(0, 0)).to eq([0, 177, 0, 255])
    end

    it "applies to strokes, images, layers, and text, but not to background" do
      sketch = Gesso::Sketch.new(width: 40, height: 40)
      sketch.background(10, 20, 30)
      sketch.blend_mode(:add)
      sketch.stroke(1, 1, 1)
      sketch.no_fill
      sketch.stroke_weight(3)
      sketch.begin_shape
      [[5, 5], [30, 5], [30, 30], [5, 5]].each { |x, y| sketch.vertex(x, y) }
      sketch.end_shape
      expect(sketch.canvas.bytes.unpack("N*").uniq).to contain_exactly(0x0a141eff, 0x0b151fff)

      sketch.background(10, 20, 30)
      layer = sketch.create_graphics(4, 4)
      layer.background(100, 0, 0)
      layer.set(3, 3, [0, 0, 0, 0])
      sketch.image(layer, -2, 38)
      sketch.image(layer, 60, 0)
      sketch.translate(20, 20)
      sketch.rotate(Math::PI / 2)
      sketch.image(layer, 0, 0)
      expect([[0, 38], [1, 39], [2, 38], [19, 20], [16, 23]].map { |x, y| sketch.get(x, y)[0] }).to eq([110, 110, 10, 110, 10])
    end

    it "places text like the normal mode" do
      covered = %i[blend add].map do |mode|
        sketch = Gesso::Sketch.new(width: 60, height: 30)
        sketch.background(0)
        sketch.blend_mode(mode)
        sketch.fill(90)
        sketch.translate(1.5, 0)
        sketch.text("Ay", 3.7, 4.6)
        sketch.text("clipped", -5, 20)
        sketch.canvas.bytes
      end
      expect(covered[0]).to eq(covered[1])
      expect(covered[0].bytes).to include(90)
    end

    it "keeps the mode between frames and names the modes in its error" do
      sketch = Gesso::Sketch.new(width: 4, height: 4)
      sketch.setup { sketch.background(0); sketch.no_stroke; sketch.fill(20); sketch.blend_mode("add") }
      sketch.draw { sketch.rect(0, 0, 4, 4) }
      3.times { sketch.frame }
      expect(sketch.get(0, 0)).to eq([60, 60, 60, 255])
      expect { sketch.blend_mode(:glow) }.to raise_error(ArgumentError, /:blend, :add, .*:difference/)
    end
  end

  it "changes the canvas through pixels" do
    sketch = Gesso::Sketch.new(width: 2, height: 2)
    sketch.background("#102030")
    pixels = sketch.load_pixels
    expect(pixels).to eq([16, 32, 48, 255] * 4)

    sketch.pixels[4, 4] = [300, -20, 9.7, 255]
    expect(sketch.get(1, 0)).to eq([16, 32, 48, 255])
    sketch.update_pixels
    expect([sketch.get(1, 0), sketch.get(0, 1)]).to eq([[255, 0, 9, 255], [16, 32, 48, 255]])

    sketch.no_stroke
    sketch.fill("#ffffff")
    sketch.rect(0, 1, 1, 1)
    expect(sketch.load_pixels[8, 4]).to eq([255] * 4)
    sketch.size(3, 1)
    expect(sketch.pixels.length).to eq(12)
    sketch.pixels << 0
    expect { sketch.update_pixels }.to raise_error(ArgumentError, /12/)
  end

  it "leaves no gap between triangles that share an edge" do
    sketch = Gesso::Sketch.new(width: 11, height: 11)
    sketch.no_stroke
    sketch.fill(255, 0, 0)
    sketch.triangle(0, 0, 11, 11, 0, 11)
    sketch.triangle(0, 0, 11, 0, 11, 11)

    expect(sketch.canvas.bytes.unpack("N*").uniq).to eq([0xff0000ff])
  end

  it "leaves no gap between the slices of a pie" do
    [30, 32].each do |radius|
      sketch = Gesso::Sketch.new(width: 64, height: 64)
      sketch.no_stroke
      24.times { |index| sketch.arc(32, 32, radius * 2, radius * 2, sketch.radians(index * 15), sketch.radians(index * 15 + 15), :pie) }
      whole = Gesso::Sketch.new(width: 64, height: 64)
      whole.no_stroke
      whole.circle(32, 32, radius - 2)

      gaps = whole.canvas.bytes.unpack("N*").zip(sketch.canvas.bytes.unpack("N*")).count { |inside, painted| inside != 0 && painted.zero? }
      expect(gaps).to eq(0)
    end
  end

  it "writes columns of text from the side that text_align names" do
    skip "needs Glyphic 0.8" unless Glyphic.default.respond_to?(:render_vertical)

    edges = lambda do |align, *arguments, **options|
      sketch = Gesso::Sketch.new(width: 100, height: 100)
      sketch.text_align(align)
      sketch.text("AB\nAB", 50, 20, *arguments, vertical: true, **options)
      painted = sketch.canvas.bytes.unpack("N*").each_index.reject { |index| sketch.canvas.bytes.getbyte(index * 4 + 3).zero? }
      [painted.map { |index| index % 100 }.minmax, painted.map { |index| index / 100 }.minmax].flatten
    end
    left, right = edges.call(:left), edges.call(:right)
    expect([left[0], right[1]]).to match([be_between(50, 54), be_between(44, 49)])
    expect(left[2]).to be_between(20, 22)
    # A height of one letter breaks each column into two.
    expect(edges.call(:left, 8)[1]).to be > left[1]
    expect(edges.call(:left, outline: "#f00")).to match([left[0] - 1, left[1] + 1, left[2] - 1, left[3] + 1])
  end

  it "keeps marks that are higher than the line in centered text" do
    require "glyphic"
    tall = Glyphic::Glyph.new(advance: 3, bearing_x: 0, bearing_y: 10, width: 3, height: 10, alpha: "\xFF".b * 30)
    allow(Glyphic).to receive(:load).and_return(Glyphic::TrueType::Font.allocate.tap { |font| Glyphic::Font.instance_method(:initialize).bind_call(font, { 0xC5 => tall }, line_height: 10, ascent: 8) })
    allow_any_instance_of(Glyphic::TrueType::Font).to receive_messages(glyph: tall, glyph?: true, kerning: 0)
    sketch = Gesso::Sketch.new(width: 20, height: 20)
    sketch.text_font "tall.ttf", size: 10
    sketch.fill 255
    sketch.text_align :center
    sketch.text "\u00C5", 10, 5

    expect((0...20).select { |y| sketch.get(10, y)[3].positive? }).to eq([*3..12])
  end

  it "returns the outlines of the letters where text draws them" do
    require "glyphic"
    sketch = Gesso::Sketch.new(width: 100, height: 100)
    unless Glyphic.const_defined?(:Contours)
      expect { sketch.text_contours("A", 0, 0) }.to raise_error(Gesso::Error, /Glyphic 0\.8\.0/)
      next
    end

    sketch.no_stroke
    [%i[left top], %i[center center], %i[right bottom], %i[left baseline]].each do |align|
      sketch.text_align(*align)
      sketch.text_size 21
      sketch.background 0
      sketch.fill 255
      sketch.text "Hi\nj", 50, 50
      drawn = [*0...100].product([*0...100]).select { |x, y| sketch.get(x, y)[0].positive? }.transpose.map(&:minmax)
      ends = sketch.text_contours("Hi\nj", 50, 50).flatten(1).transpose.map(&:minmax)
      expect(ends.flatten).to match(drawn.flat_map { |first, last| [be_within(1).of(first), be_within(1).of(last + 1)] })
    end

    sketch.text_align
    outline = sketch.text_contours("l", 0, 0, spacing: 2).first
    distances = outline.zip(outline.rotate).map { |from, to| Math.hypot(to[0] - from[0], to[1] - from[1]) }
    expect(distances).to all(be_between(1.3, 2.3))
    expect { sketch.text_contours("l", 0, 0, spacing: 0) }.to raise_error(ArgumentError, /spacing/)
  end

  it "stops an arc after one turn" do
    draw = lambda do |stop|
      sketch = Gesso::Sketch.new(width: 40, height: 40).tap(&:smooth)
      sketch.arc 20, 20, 30, 30, 0, stop
      sketch.canvas
    end
    turn = draw.call(2 * Math::PI)
    expect([7, 700, 1_000_000].map { |stop| draw.call(stop) }).to all(eq(turn))
    expect(turn[20, 20]).to eq([255, 255, 255, 255])
    expect(draw.call(3)).not_to eq(turn)
  end

  it "draws objects with to_image, and has to_image itself" do
    red = Tessel::Image.new(2, 2, fill: "#ff0000")
    chart = Struct.new(:to_image).new(red)
    sketch = Gesso::Sketch.new(width: 4, height: 4)
    sketch.image chart, 1, 1
    expect([sketch.get(0, 0), sketch.get(1, 1)]).to eq([[0, 0, 0, 0], [255, 0, 0, 255]])
    copy = sketch.to_image
    sketch.background chart
    expect([sketch.get(0, 0), copy[0, 0]]).to eq([[255, 0, 0, 255], [0, 0, 0, 0]])

    other = Gesso::Sketch.new(width: 4, height: 4).tap(&:record_svg)
    other.background chart
    expect(other.canvas).to eq(sketch.canvas)
    expect(other.to_svg).to include("<image")
  end

  it "explains mistakes in shapes, pictures, filters, and files" do
    sketch = Gesso::Sketch.new(width: 4, height: 4)
    expect { sketch.vertex 1, 2 }.to raise_error(RuntimeError, "vertex requires begin_shape")
    expect { sketch.curve_vertex 1, 2 }.to raise_error(RuntimeError, "curve_vertex requires begin_shape")
    expect { sketch.quadratic_vertex 1, 2, 3, 4 }.to raise_error(RuntimeError, /requires a vertex/)
    expect { sketch.end_shape }.to raise_error(RuntimeError, "end_shape requires begin_shape")
    expect { sketch.image "a.png", 0, 0 }.to raise_error(TypeError, /load_image.*got "a\.png"/)
    expect { sketch.filter :blur }.to raise_error(ArgumentError, /wrong number of arguments/)
    expect { sketch.save "a.gif" }.to raise_error(ArgumentError, /save_gif/)
    sketch.record_svg
    expect { sketch.image nil, 0, 0 }.to raise_error(TypeError, /load_image/)
  end

  it "draws a shape of contours only" do
    sketch = Gesso::Sketch.new(width: 12, height: 12)
    sketch.no_stroke
    sketch.fill 255
    sketch.begin_shape
    [[1, 11], [4, 8]].each do |low, high|
      sketch.begin_contour
      [[low, low], [high, low], [high, high], [low, high]].each { |x, y| sketch.vertex x, y }
      sketch.end_contour
    end
    sketch.end_shape

    expect([[2, 2], [5, 5], [9, 9], [11, 11]].map { |x, y| sketch.get(x, y)[3] }).to eq([255, 0, 255, 0])
  end

  describe "SVG files" do
    let(:sketch) { Gesso::Sketch.new(width: 60, height: 40, seed: 1).tap(&:record_svg) }

    def shapes = sketch.to_svg.lines(chomp: true).grep(/\A<(?!\/|svg|defs)/)

    it "notes shapes with their places, colors, and strokes" do
      sketch.background "#fff"
      sketch.translate 10, 5
      sketch.scale 2
      sketch.fill "#ff000080"
      sketch.rect 0, 0, 10, 5
      sketch.no_stroke
      sketch.blend_mode :multiply
      sketch.circle 5, 5, 2
      sketch.stroke "#00f"
      sketch.stroke_weight 4
      sketch.stroke_dash 10, 6
      sketch.blend_mode :blend
      sketch.line 0, 0, 10, 0

      expect(shapes).to match([
        '<rect width="100%" height="100%" fill="#ffffff"/>',
        '<path d="M10 5L30 5L30 15L10 15Z" fill="#ff0000" fill-opacity="0.502" stroke="#000000" stroke-width="1" stroke-linecap="round" stroke-linejoin="round"/>',
        start_with('<path d="M24 15C24 17.209 22.209 19 20 19C') & end_with('Z" fill="#ff0000" fill-opacity="0.502" style="mix-blend-mode:multiply"/>'),
        '<path d="M10 5L30 5" fill="none" stroke="#0000ff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" stroke-dasharray="6 10" stroke-dashoffset="-2"/>'
      ])
    end

    it "draws the same canvas as without a record" do
      draw = lambda do |target|
        target.background target.linear_gradient(0, 0, 60, 0, "#fff", "#f80")
        target.text "Abc", 2, 2
        target.push { target.rotate(0.2); target.image Tessel::Image.new(4, 4, fill: "#0af"), 20, 4, 12, 12 }
        target.image_mode :center
        target.image Tessel::Image.new(4, 4, fill: "#a0f"), 50, 30, 12, 12
        target.clip(30, 10, 20, 20) { target.ellipse 25, 5, 20, 20 }
        target.blend_mode :subtract
        target.arc 40, 30, 20, 20, 0, 3, :pie
      end
      plain = Gesso::Sketch.new(width: 60, height: 40, seed: 1).tap(&draw)
      draw.call(sketch)

      expect(sketch.canvas.bytes).to eq(plain.canvas.bytes)
    end

    it "keeps pictures once and clips what a block draws" do
      picture = Tessel::Image.new(4, 4, fill: "#0af")
      sketch.image picture, 1, 2
      sketch.image picture, 10, 2, 8, 8
      sketch.clip(30, 10, 20, 20) { sketch.point 31, 11 }

      expect(sketch.to_svg.scan("<image").length).to eq(1)
      expect(shapes.grep(/<use/)).to match([include('matrix(1 0 0 1 1 2)'), include('matrix(2 0 0 2 10 2)')])
      expect(sketch.to_svg).to match(%r{<clipPath id="(d\d)" ><rect x="30" y="10" width="20" height="20"/></clipPath>.*<g clip-path="url\(#\1\)">\n<path d="M31 11L31 11"[^\n]*\n</g>}m)
    end

    it "draws a picture with only a width, and an emoji, at the place of the canvas" do
      require "glyphic"
      sketch.image Tessel::Image.new(4, 4, fill: "#0af"), 5, 6, 30
      emoji = Glyphic::Glyph.new(advance: 6, bearing_x: 1, bearing_y: 5, width: 4, height: 5, alpha: "\xFF".b * 20, image: Tessel::Image.new(4, 5, fill: "#f00"))
      allow(Glyphic).to receive(:load).and_return(Glyphic::Font.new({ 65 => emoji }, line_height: 8, ascent: 7))
      sketch.text_font "emoji.ttf"
      sketch.text_align :left, :top
      sketch.text "A", 20, 10
      uses = sketch.to_svg.scan(/<use[^>]*matrix\(([^)]*)\)/).flatten.map { |matrix| matrix.split.map(&:to_f) }

      expect(uses.first).to eq([1, 0, 0, 1, 5, 6])
      width, slope, slant, height, left, top = uses.last
      expect([slope, slant]).to eq([0, 0])
      pictures = sketch.to_svg.scan(/<image id="d\d" width="(\d+)" height="(\d+)"/).map { |sides| sides.map(&:to_i) }
      # The canvas has the same red pixels as the record.
      red = 40.times.flat_map { |y| 60.times.filter_map { |x| [x, y] if sketch.canvas[x, y] == [255, 0, 0, 255] } }
      picture = Tessel.decode(sketch.to_svg.scan(/base64,([^"]+)/).last.first.unpack1("m0"))
      covered = pictures.last[1].times.flat_map { |y| pictures.last[0].times.filter_map { |x| [left + (x * width), top + (y * height)] if picture[x, y][3] > 0 } }
      expect(covered.transpose.map { |places| places.minmax.map(&:floor) }).to eq(red.transpose.map(&:minmax))
    end

    it "replaces what is there by a picture when pixels change, and by nothing at a new background" do
      sketch.circle 20, 20, 5
      sketch.set 1, 1, "#f00"
      sketch.line 0, 0, 5, 5
      expect(shapes.map { |shape| shape[/\A<\w+/] }).to eq(["<image", "<use", "<path"])
      picture = Tessel.decode(sketch.to_svg[/base64,([^"]+)/, 1].unpack1("m0"))
      expect([picture[1, 1], picture[20, 20], picture[3, 3]]).to eq([[255, 0, 0, 255], [255, 255, 255, 255], [0, 0, 0, 0]])

      sketch.background 0
      expect(shapes).to eq(['<rect width="100%" height="100%" fill="#000000"/>'])
    end

    it "writes letters as outlines where Glyphic can" do
      require "glyphic"
      sketch.fill "#f00"
      sketch.text_align :center
      sketch.text "I", 30, 4, outline: "#00f"
      sketch.text " ", 0, 0

      if Glyphic.const_defined?(:Contours)
        expect(shapes).to match([
          match(/\A<path d="M[^"]+Z" fill="none" stroke="#0000ff" stroke-width="\d+" stroke-linejoin="round" transform="matrix/),
          match(/\A<path d="M[^"]+Z" fill="#ff0000" transform="matrix/)
        ])
      else
        expect(shapes.map { |shape| shape[/\A<\w+/] }).to include("<image", "<use")
      end
    end

    # The left, top, right, and bottom end and the area of what the paths of the file fill.
    def filled_by_paths
      contours = shapes.grep(/<path/).flat_map do |shape|
        a, b, c, d, e, f = shape[/transform="matrix\(([^)]+)/, 1]&.split&.map(&:to_f) || [1, 0, 0, 1, 0, 0]
        shape[/ d="([^"]+)/, 1].scan(/M[^M]+/).map do |contour|
          contour.scan(/([MLQCHV])([^A-Z]+)/).each_with_object([]) do |(command, numbers), points|
            numbers = numbers.scan(/-?[\d.]+/).map(&:to_f)
            numbers = [numbers, points.last[1]].flatten if command == "H"
            numbers = [points.last[0], numbers].flatten if command == "V"
            next points.concat(numbers.each_slice(2).to_a) if %w[M L H V].include?(command)

            numbers.each_slice(command == "Q" ? 4 : 6) do |part|
              controls = [points.last, *part.each_slice(2)]
              (1..8).each do |step|
                line = controls
                line = line.each_cons(2).map { |from, to| from.zip(to).map { |one, other| one + (other - one) * step / 8.0 } } while line.length > 1
                points << line.first
              end
            end
          end.map { |x, y| [a * x + c * y + e, b * x + d * y + f] }
        end
      end
      xs, ys = contours.flatten(1).transpose
      [xs.min, ys.min, xs.max, ys.max, contours.sum { |points| points.zip(points.rotate).sum { |(x, y), (next_x, next_y)| x * next_y - next_x * y } / 2 }.abs]
    end

    def filled_on_canvas
      alphas = sketch.canvas.bytes.unpack("x3C" + "x3C" * (sketch.width * sketch.height - 1))
      xs, ys = alphas.each_index.select { |index| alphas[index] > 100 }.map { |index| index.divmod(sketch.width).reverse }.transpose
      [xs.min, ys.min, xs.max + 1, ys.max + 1, alphas.sum / 255.0]
    end

    {
      "a circle" => ->(sketch) { sketch.circle 30, 20, 15 },
      "an ellipse from its corner" => ->(sketch) { sketch.ellipse_mode(:corner).then { sketch.ellipse 5, 3, 40, 20 } },
      "an ellipse by its radius" => ->(sketch) { sketch.ellipse_mode(:radius).then { sketch.ellipse 30, 20, 25, 10 } },
      "a turned rectangle" => ->(sketch) { sketch.push { sketch.translate(30, 5).then { sketch.rotate 0.5 }.then { sketch.rect 0, 0, 20, 15 } } },
      "text" => ->(sketch) { sketch.text "Hbx", 3, 5 },
      "large text" => ->(sketch) { sketch.text_size(30).then { sketch.text "Hb", 3, 2 } },
      "text with a distance of its lines" => ->(sketch) { sketch.text_leading(20).then { sketch.text "HH\nHH", 3, 2 } },
      "text on the right" => ->(sketch) { sketch.text_align(:right).then { sketch.text "HHHH\nH", 55, 2 } },
      "text in the middle" => ->(sketch) { sketch.text_align(:center, :center).then { sketch.text "HHH\nH", 30, 20 } },
      "text with a width" => ->(sketch) { sketch.text "HH HH HH", 3, 2, 30 },
      "vertical text" => ->(sketch) { sketch.text "HHH", 30, 2, vertical: true },
      "text in columns of a height" => ->(sketch) { sketch.text "HH HH", 30, 2, 26, vertical: true }
    }.each do |name, draw|
      it "fills the same place and area as on the canvas with #{name}" do
        require "glyphic"
        skip "needs Glyphic 0.8" if name.include?("text") && !Glyphic.const_defined?(:Contours)
        sketch.no_stroke
        sketch.fill 0
        draw.call(sketch)
        *places, area = filled_by_paths
        *expected, pixels = filled_on_canvas

        # Small letters stand on whole pixels of the canvas.
        places.zip(expected).each { |place, other| expect(place).to be_within(1.5).of(other), "#{places} instead of #{expected}" }
        expect(area).to be_within(0.25 * pixels).of(pixels)
      end
    end

    it "writes gradients with their places and colors" do
      sketch.no_stroke
      sketch.fill sketch.linear_gradient(5, 6, 45, 7, "#f00", "#00ff0080", "#00f")
      sketch.rect 0, 0, 50, 30
      sketch.fill sketch.radial_gradient(20, 10, 8, "#fff", "#000")
      sketch.rect 0, 0, 50, 30

      linear, radial = sketch.to_svg.scan(/<(?:linear|radial)Gradient.*/)
      expect(linear).to include('x1="5" y1="6" x2="45" y2="7"', '<stop offset="0" stop-color="#ff0000"/>', '<stop offset="0.5" stop-color="#00ff00" stop-opacity="0.502"/>', '<stop offset="1" stop-color="#0000ff"/>')
      expect(radial).to include('cx="20" cy="10" r="8"')
      expect(shapes.filter_map { |shape| shape[/fill="url\(#(\w+)\)"/, 1] }).to eq([linear, radial].map { |gradient| gradient[/id="(\w+)"/, 1] })
    end

    it "places a picture by its mode, and writes a part of it or a tint into the file" do
      picture = Tessel::Image.new(4, 2, fill: "#fff").fill_rect(2, 0, 2, 2, "#0f0")
      sketch.image_mode :center
      sketch.image picture, 30, 20
      sketch.image picture, 30, 20, 8, 8
      sketch.image_mode :corner
      sketch.tint "#f00"
      sketch.image picture, 1, 2
      sketch.no_tint
      sketch.image picture, 1, 2, 4, 4, 2, 0, 2, 2
      sketch.image Tessel::Image.new(0, 3), 1, 2

      expect(shapes.grep(/<use/).map { |shape| shape[/matrix\(([^)]+)/, 1] }).to eq(["1 0 0 1 28 19", "2 0 0 4 26 16", "1 0 0 1 1 2", "2 0 0 2 1 2"])
      whole, tinted, part = sketch.to_svg.scan(/base64,([^"]+)/).flatten.map { |bytes| Tessel.decode(bytes.unpack1("m0")) }
      expect([whole[0, 0], tinted[0, 0], tinted[3, 0]]).to eq([[255, 255, 255, 255], [255, 0, 0, 255], [0, 0, 0, 255]])
      expect([part.width, part.height, part[0, 0]]).to eq([2, 2, [0, 255, 0, 255]])
    end

    it "asks for a record before it saves" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "sketch.svg")
        expect { Gesso::Sketch.new.save(path) }.to raise_error(ArgumentError, /record_svg/)
        expect(sketch.save(path)).to eq(path)
        expect(File.read(path)).to start_with('<svg xmlns="http://www.w3.org/2000/svg" width="60" height="40"')
      end
    end
  end

  it "keeps a large ellipse fill inside its outline" do
    sketch = Gesso::Sketch.new(width: 820, height: 820)
    sketch.background(0)
    sketch.fill(255, 0, 0)
    sketch.stroke(0, 0, 255)
    sketch.stroke_weight(3)
    sketch.circle(410, 410, 400)
    angle = Math::PI / 32
    edge = (396..404).map { |radius| sketch.canvas[(410 + radius * Math.cos(angle)).floor, (410 + radius * Math.sin(angle)).floor] }

    expect(edge.chunk_while { |a, b| a == b }.map(&:first)).to eq([[255, 0, 0, 255], [0, 0, 255, 255], [0, 0, 0, 255]])
  end

  it "scales frames and mouse positions when the window is resized" do
    backend = Class.new(RBGL::GUI::Backend) do
      attr_reader :presented

      def poll_events = [RBGL::GUI::Event.new(:resize, width: 8, height: 4), RBGL::GUI::Event.new(:mouse_move, x: 6, y: 2), RBGL::GUI::Event.new(:key_press, key: :" ", char: " ")]
      def set_pixels(bytes, width, height) = @presented = [validate_rgba_buffer(bytes, width, height).bytesize, width, height]
      def should_close? = !@presented.nil?
      def close = nil
    end.new(4, 2)
    sketch = Gesso::Sketch.new(width: 4, height: 2)
    allow(RBGL::GUI::Window).to receive(:new).and_wrap_original { |original, **options| original.call(**options, backend: backend) }
    Gesso::Runner::Window.run(sketch)

    expect(backend.presented).to eq([128, 8, 4])
    # Terminals name the space bar in their own way.
    expect([sketch.mouse_x, sketch.mouse_y, sketch.key]).to eq([3.0, 1.0, :space])
  end

  it "shows the sketch in the middle of a window with other proportions" do
    backend = Class.new(RBGL::GUI::Backend) do
      attr_reader :presented

      def poll_events = [RBGL::GUI::Event.new(:resize, width: 6, height: 2), RBGL::GUI::Event.new(:mouse_move, x: 4, y: 1)]
      def set_pixels(bytes, _width, _height) = @presented = bytes
      def should_close? = !@presented.nil?
      def close = nil
    end.new(1, 1)
    sketch = Gesso::Sketch.new(width: 1, height: 1)
    sketch.background("#ff0000")
    allow(RBGL::GUI::Window).to receive(:new).and_wrap_original { |original, **options| original.call(**options, backend: backend) }
    Gesso::Runner::Window.run(sketch)

    black, red = [0, 0, 0, 255], [255, 0, 0, 255]
    expect(backend.presented.bytes.each_slice(4).to_a).to eq([black, black, red, red, black, black] * 2)
    expect([sketch.mouse_x, sketch.mouse_y]).to eq([1.0, 0.5])
  end

  it "applies window settings before the next frame of a window" do
    log = []
    window = Object.new
    window.define_singleton_method(:fullscreen=) { |value| log << [:fullscreen, value] }
    window.define_singleton_method(:cursor_visible=) { |value| log << [:cursor_visible, value] }
    sketch = Gesso.run(width: 2, height: 2) do
      full_screen
      no_cursor
    end
    2.times { sketch.apply_window_settings(window) }
    sketch.full_screen(false)
    sketch.cursor
    sketch.apply_window_settings(window)

    expect(log).to eq([[:fullscreen, true], [:cursor_visible, false], [:fullscreen, false], [:cursor_visible, true]])
  end

  it "names the rbgl version that window settings need" do
    sketch = Gesso::Sketch.new(width: 2, height: 2)
    sketch.full_screen
    expect { sketch.apply_window_settings(Object.new) }.to raise_error(Gesso::Error, /rbgl version newer than 1\.0\.2/)
  end

  it "builds colors that keep their value in every color mode" do
    sketch = Gesso::Sketch.new(width: 2, height: 1)
    sketch.color_mode(:hsb, 360, 100, 100, 1)
    green = sketch.color(120, 100, 100)
    expect(green).to eq("#00ff00ff")

    sketch.background(green, 0.5)
    expect(sketch.canvas[0, 0]).to eq([0, 255, 0, 128])
    sketch.set(1, 0, green)
    expect(sketch.canvas[1, 0]).to eq([0, 255, 0, 255])
  end

  it "interpolates between colors" do
    sketch = Gesso::Sketch.new
    expect(sketch.lerp_color("#000000", "#ff640000", 0.5)).to eq("#80320080")
    expect(sketch.lerp_color("#000000", "#ffffff", 2)).to eq("#ffffffff")
  end

  it "warns once about characters that the font does not have" do
    sketch = Gesso::Sketch.new(width: 80, height: 20)
    expect { sketch.text("Tokyo\n2", 0, 0) }.not_to output.to_stderr
    expect { 2.times { sketch.text("売上 2", 0, 0) } }.to output(/\AGesso has no letter shapes for 売 上; choose a font with these characters with text_font\.( Find one with: glyphic fonts --for '売上')?\n\z/).to_stderr
  end

  describe "gradients" do
    let(:sketch) { Gesso::Sketch.new(width: 100, height: 20).tap(&:no_stroke) }
    let(:reds) { ->(row) { (0...100).map { |column| sketch.canvas[column, row][0] } } }
    let(:ramp) { (0...100).map { |column| ((column + 0.5) / 100 * 255).round } }

    it "change over the background, shapes, and lines" do
      gradient = sketch.linear_gradient(0, 0, 100, 0, "#000000", "#ffffff")
      sketch.background(gradient)
      expect(reds.call(7)).to eq(ramp)
      draw = { rect: -> { sketch.rect(0, 0, 100, 20) }, smooth: -> { sketch.smooth; sketch.rect(-1, 0.5, 102, 18) }, line: -> { sketch.stroke_weight(9); sketch.line(0, 10, 99, 10) } }
      draw.each_value do |shape|
        sketch.background(0)
        sketch.fill(gradient)
        sketch.stroke(gradient) if shape.equal?(draw[:line])
        shape.call
        expect(reds.call(10)).to eq(ramp)
      end
    end

    it "pass every color and stop at both ends" do
      sketch.background(sketch.linear_gradient(20, 0, 80, 0, "#ff0000", "#00ff00", "#0000ff"))
      expect([5, 50, 95].map { |column| sketch.canvas[column, 3] }).to eq([[255, 0, 0, 255], [0, 251, 4, 255], [0, 0, 255, 255]])
      sketch.background(sketch.radial_gradient(50, 10, 10, "#ffffff", "#000000"))
      expect([sketch.canvas[50, 10][0], sketch.canvas[59, 10][0], sketch.canvas[75, 10][0]]).to match([be > 230, be < 20, 0])
    end

    it "move with the shape and mix with what is below" do
      sketch.background(0, 0, 255)
      sketch.translate(100, 0)
      sketch.scale(-1, 1)
      sketch.fill(sketch.linear_gradient(0, 0, 100, 0, "#ff000000", "#ff0000"))
      sketch.rect(0, 0, 100, 10)
      expect(reds.call(5)).to eq(ramp.reverse)
      expect(sketch.canvas[0, 5]).to eq([254, 0, 1, 255])

      sketch.blend_mode(:add)
      sketch.fill(sketch.linear_gradient(0, 0, 100, 0, "#00ff00", "#00ff00"))
      sketch.rect(0, 10, 100, 10)
      expect(sketch.canvas[40, 15]).to eq([0, 255, 255, 255])
    end

    it "refuse a single color, equal points, and a radius of zero" do
      expect { sketch.linear_gradient(0, 0, 1, 0, "#000000") }.to raise_error(ArgumentError, /two colors/)
      expect { sketch.linear_gradient(1, 1, 1, 1, "#000000", "#ffffff") }.to raise_error(ArgumentError, /two different points/)
      expect { sketch.radial_gradient(1, 1, 0, "#000000", "#ffffff") }.to raise_error(ArgumentError, /positive radius/)
    end
  end

  it "draws open, chord, and pie arcs with integer angles" do
    red = [255, 0, 0, 255]
    blue = [0, 0, 255, 255]
    clear = [0, 0, 0, 0]
    pixels = %i[open chord pie].to_h do |mode|
      sketch = Gesso::Sketch.new(width: 41, height: 41)
      sketch.fill(*red)
      sketch.stroke(*blue)
      sketch.arc(0, 0, 80, 80, 0, Math::PI / 2, mode)
      [mode, [[10, 10], [20, 20], [25, 25], [10, 0]].map { |point| sketch.canvas[*point] }]
    end
    expect(pixels).to eq(open: [clear, red, red, clear], chord: [clear, blue, red, clear], pie: [red, red, red, blue])

    sketch = Gesso::Sketch.new(width: 41, height: 41)
    sketch.fill(*red)
    sketch.arc(0, 0, 80, 80, 0, 1, :pie)
    expect(sketch.canvas[20, 10]).to eq(red)
    expect { sketch.arc(0, 0, 1, 1, 0, 1, :slice) }.to raise_error(ArgumentError, /arc mode/)
  end

  it "reports which keys are held" do
    sketch = Gesso::Sketch.new
    expect(sketch.key_pressed?).to be(false)
    sketch.handle(type: :key_press, key: :left)
    sketch.handle(type: :key_press, key: :a)
    expect([sketch.key_pressed?, sketch.key_pressed?(:left), sketch.key_pressed?("a"), sketch.key_pressed?(:b)]).to eq([true, true, true, false])

    sketch.handle(type: :key_release, key: :a)
    expect([sketch.key_pressed?(:a), sketch.key_pressed?(:left)]).to eq([false, true])
    sketch.handle(type: :blur)
    expect(sketch.key_pressed?).to be(false)
  end

  it "does not report X11 wheel steps as mouse presses" do
    sketch = Gesso::Sketch.new
    presses = 0
    sketch.mouse_pressed { presses += 1 }
    [1, 4, 5, nil].each { |button| sketch.handle({ type: :mouse_press, x: 1, y: 1, button: button }.compact) }
    expect(presses).to eq(2)

    sketch.handle(type: :mouse_release, x: 1, y: 1, button: 4)
    expect(sketch.mouse_pressed?).to be(true)
  end

  it "passes wheel movement to mouse_wheel handlers" do
    sketch = Gesso::Sketch.new
    total = 0
    sketch.mouse_wheel { |amount| total += amount }
    sketch.handle(type: :scroll, dx: 0.0, dy: -1.5)

    expect(total).to eq(-1.5)
  end

  it "finds positions and directions on a curve" do
    sketch = Gesso::Sketch.new(width: 100, height: 100)
    curve = [10, 80, 10, 20, 90, 20, 90, 80]
    expect([0, 0.5, 1].map { |amount| sketch.bezier_point(*curve, amount) }).to eq([[10, 80], [50, 35], [90, 80]])
    expect([0, 0.5, 1].map { |amount| sketch.degrees(sketch.bezier_angle(*curve, amount)).round(2) }).to eq([-90, 0, 90])
    line = [10, 10, 10, 10, 90, 90, 90, 90]
    expect([0, 0.3, 1].map { |amount| sketch.degrees(sketch.bezier_angle(*line, amount)).round(6) }).to eq([45, 45, 45])

    sketch.no_fill
    sketch.stroke(255)
    sketch.stroke_weight(3)
    sketch.bezier(*curve)
    points = (1..19).map { |step| sketch.bezier_point(*curve, step / 20.0).map(&:round) }
    expect(points.map { |x, y| sketch.canvas[x, y].last }).to all(be > 100)
  end

  it "measures text above and below its baseline" do
    sketch = Gesso::Sketch.new(width: 60, height: 60)
    default = sketch.text_ascent
    sketch.text_size(18)
    expect(sketch.text_ascent).to eq(default * 2)
    expect(sketch.text_descent).to be_between(0, 18 - sketch.text_ascent)

    sketch.fill(255)
    sketch.text_align(:left, :baseline)
    sketch.text("H", 10, 40)
    rows = (0...60).select { |y| (0...60).any? { |x| sketch.canvas[x, y].last.positive? } }
    expect(rows.first).to be_within(3).of(40 - sketch.text_ascent)
    expect(rows.last).to be < 40
  end

  it "loads a font again in the size of the text" do
    require "glyphic"
    font = Struct.new(:size) do
      def line_height = size * 2
      def ascent = size
      def text_width(text) = text.length * size
    end
    loaded = []
    allow(Glyphic).to receive(:load) { |path, size:, antialias:| font.new(size).tap { loaded << [path, size, antialias] } }

    sketch = Gesso::Sketch.new
    sketch.smooth
    sketch.text_font("a.ttf", size: 20)
    expect([sketch.text_width("ab"), sketch.text_ascent]).to eq([40, 20])
    2.times { [30, 20].each { |size| sketch.text_size(size) } }
    sketch.text_size(30)
    expect([sketch.text_width("ab"), sketch.text_ascent]).to eq([60, 30])
    expect(loaded).to eq([["a.ttf", 20, true], ["a.ttf", 30, true]])
  end

  it "scales and aligns text" do
    sketch = Gesso::Sketch.new(width: 40, height: 24)
    sketch.fill(255)
    sketch.text_size(18)
    expect(sketch.text_width("A")).to be > 4
    sketch.text_align(:center, :center)
    sketch.text("A", 20, 12)

    expect(sketch.canvas.bytes.bytes.any?(&:positive?)).to be(true)
    expect { sketch.text_size(0) }.to raise_error(ArgumentError)
    expect { sketch.text_align(:middle) }.to raise_error(ArgumentError)
  end

  it "sets the distance between lines" do
    tops = lambda do |leading, *arguments, size: nil, align: %i[left top]|
      sketch = Gesso::Sketch.new(width: 80, height: 120)
      sketch.fill(255)
      sketch.text_size(size) if size
      sketch.text_align(*align)
      sketch.text_leading(leading) if leading
      sketch.text(*arguments)
      rows = (0...120).select { |y| (0...80).any? { |x| sketch.canvas[x, y].last.positive? } }
      rows.select { |y| !rows.include?(y - 1) }
    end

    expect(tops.call(30, "H\nH\nH", 5, 5).each_cons(2).map { |a, b| b - a }).to eq([30, 30])
    expect(tops.call(40, "H\nH", 5, 5, size: 18).each_cons(2).map { |a, b| b - a }).to eq([40])
    expect(tops.call(25, "H H", 5, 5, 8).each_cons(2).map { |a, b| b - a }).to eq([25])
    expect(tops.call(30, "H\nH", 40, 60, align: %i[center center]).sum / 2).to be_within(4).of(60)
    expect(tops.call(nil, "H\nH", 5, 5).each_cons(2).map { |a, b| b - a }).to eq([Glyphic.default.line_height])
    expect { Gesso::Sketch.new.text_leading(0) }.to raise_error(ArgumentError, "text leading must be positive")
  end

  it "goes back to the old transform after a block of push" do
    sketch = Gesso::Sketch.new(width: 40, height: 40)
    sketch.background(0)
    sketch.no_stroke
    result = sketch.push do
      sketch.translate(20, 20)
      sketch.rect(0, 0, 5, 5)
      :done
    end
    sketch.rect(0, 0, 5, 5)
    expect(result).to eq(:done)
    expect([sketch.canvas[22, 22], sketch.canvas[2, 2]]).to eq([[255, 255, 255, 255]] * 2)
    expect { sketch.push { raise "stop" } }.to raise_error("stop")
    expect { sketch.pop }.to raise_error(RuntimeError, "transform stack is empty")
  end

  it "draws an outline around text, which stays in place" do
    draw = lambda do |size, align, *arguments, **options|
      sketch = Gesso::Sketch.new(width: 120, height: 80)
      sketch.background(0)
      sketch.fill(255)
      sketch.text_size(size) if size
      sketch.text_align(*align)
      sketch.text(*arguments, **options)
      sketch.canvas.bytes.unpack("N*")
    end
    places = ->(pixels, color) { pixels.each_index.select { |index| pixels[index] == color } }
    aligns = %i[left center right].product(%i[top center bottom baseline])

    [nil, 18, 36].product(aligns, [["Hi", 60, 40], ["Hi Hi", 40, 40, 40]]).each do |size, align, arguments|
      outlined = draw.call(size, align, *arguments, outline: "#f00")
      expect(places.call(outlined, 0xffffffff)).to eq(places.call(draw.call(size, align, *arguments), 0xffffffff)), "#{size} #{align} #{arguments}"
      expect(places.call(outlined, 0xff0000ff).length).to be > 20
    end
    widths = [nil, 2, 5].map { |width| places.call(draw.call(nil, %i[left top], "Hi", 20, 20, outline: "#f00", outline_width: width), 0xff0000ff).length }
    expect(widths).to eq(widths.sort.uniq)
    expect { Gesso::Sketch.new.text("Hi", 0, 0, outline_width: 2) }.to raise_error(ArgumentError, "outline_width needs a color for the outline")
    expect { Gesso::Sketch.new.text("Hi", 0, 0, outline: "#f00", outline_width: 0) }.to raise_error(ArgumentError, "outline_width must be positive")
  end

  it "breaks text into lines of a width and aligns each line" do
    require "glyphic"
    size = Glyphic.default.line_height * 2
    drawn = lambda do |align, *arguments|
      sketch = Gesso::Sketch.new(width: 200, height: 80)
      sketch.background(0)
      sketch.text_size(size)
      sketch.text_align(align)
      arguments.each_slice(4) { |text, x, y, width| sketch.text(text, x, y, width) }
      sketch.canvas.bytes
    end

    expect(drawn.call(:left, "ONE TWO THREE", 5, 3, 100)).to eq(drawn.call(:left, "ONE TWO", 5, 3, nil, "THREE", 5, 3 + size, nil))
    expect(drawn.call(:center, "ONE TWO THREE", 10, 3, 100)).to eq(drawn.call(:center, "ONE TWO", 60, 3, nil, "THREE", 60, 3 + size, nil))
    expect(drawn.call(:right, "ONE TWO THREE", 10, 3, 100)).to eq(drawn.call(:right, "ONE TWO", 110, 3, nil, "THREE", 110, 3 + size, nil))
    expect(drawn.call(:right, "ONE\nTHREE", 110, 3, nil)).to eq(drawn.call(:right, "ONE", 110, 3, nil, "THREE", 110, 3 + size, nil))
  end

  it "picks random values from arrays and ranges by the seed" do
    picks = Array.new(2) do
      sketch = Gesso::Sketch.new(seed: 4)
      Array.new(20) { [sketch.random(%w[a b c]), sketch.random(1..6)] }
    end

    expect(picks[0]).to eq(picks[1])
    expect(picks[0].map(&:first).uniq).to match_array(%w[a b c])
    expect(picks[0].map(&:last)).to all(be_an(Integer).and(be_between(1, 6)))
  end

  it "draws sized text again after its value, color, or size changes" do
    sketch = Gesso::Sketch.new(width: 80, height: 40)
    value = +"A"
    draw = lambda do |color, size|
      sketch.background(0)
      sketch.text_size(size)
      sketch.text(value, 2, 2, color: color)
      sketch.canvas.bytes
    end
    first = draw["#ff0000", 24]
    pictures = [first, draw["#00ff00", 24], draw["#ff0000", 30]]
    value << "B"
    pictures << draw["#ff0000", 24]
    value.chop!

    expect(pictures.uniq.length).to eq(4)
    expect(draw["#ff0000", 24]).to eq(first)
  end

  it "accepts square stroke caps and joins" do
    sketch = Gesso::Sketch.new
    expect { sketch.stroke_cap(:square) }.not_to raise_error
    expect { sketch.stroke_join(:square) }.not_to raise_error
    expect { sketch.stroke_cap(:butt) }.to raise_error(ArgumentError)
  end

  it "leaves open shapes unclosed" do
    sketch = Gesso::Sketch.new(width: 8, height: 8)
    sketch.no_fill
    sketch.begin_shape
    sketch.vertex(1, 1)
    sketch.vertex(6, 1)
    sketch.vertex(6, 6)
    sketch.end_shape(close: false)

    expect(sketch.canvas[1, 6]).to eq([0, 0, 0, 0])
    expect(sketch.canvas[6, 1]).to eq([0, 0, 0, 255])
  end

  it "draws bezier curves through their end points" do
    sketch = Gesso::Sketch.new(width: 40, height: 40)
    sketch.background 0
    sketch.stroke 255
    sketch.no_fill
    sketch.bezier 5, 35, 5, 5, 35, 5, 35, 35

    expect([[5, 35], [20, 12], [20, 13], [35, 35]].map { |x, y| sketch.get(x, y)[0] }).to eq([255, 0, 255, 255])
    sketch.fill 255, 0, 0
    sketch.bezier 5, 35, 5, 5, 35, 5, 35, 35
    expect(sketch.get(20, 25)).to eq([255, 0, 0, 255])
  end

  it "adds curved sides to shapes" do
    sketch = Gesso::Sketch.new(width: 40, height: 40)
    draw = lambda do |&vertices|
      sketch.background 0
      sketch.stroke 255
      sketch.no_fill
      sketch.begin_shape
      vertices.call
      sketch.end_shape close: false
      sketch.canvas.bytes
    end
    curve = draw.call { sketch.vertex(5, 35); sketch.bezier_vertex(5, 5, 35, 5, 35, 35) }
    sketch.background 0
    sketch.bezier 5, 35, 5, 5, 35, 5, 35, 35
    expect(curve).to eq(sketch.canvas.bytes)

    draw.call { [[2, 2], [5, 30], [20, 8], [35, 30], [38, 2]].each { |point| sketch.curve_vertex(*point) } }
    expect([[5, 30], [20, 8], [35, 30], [2, 2], [38, 2]].map { |x, y| sketch.get(x, y)[0] }).to eq([255, 255, 255, 0, 0])
    expect { draw.call { sketch.bezier_vertex(1, 2, 3, 4, 5, 6) } }.to raise_error(RuntimeError, /vertex before/)

    # A quarter of the way it is at (12.5, 23.75), and halfway at (20, 20).
    draw.call { sketch.vertex(5, 35); sketch.quadratic_vertex(20, 5, 35, 35) }
    expect([12, 13].product([23, 24]).map { |x, y| sketch.get(x, y)[0] }).to include(255)
    expect([[20, 20], [20, 5]].map { |x, y| sketch.get(x, y)[0] }).to eq([255, 0])
    expect { draw.call { sketch.quadratic_vertex(1, 2, 3, 4) } }.to raise_error(RuntimeError, /quadratic_vertex requires a vertex/)
  end

  it "cuts holes into shapes" do
    corners = ->(from, to) { [[from, from], [to, from], [to, to], [from, to]] }
    draw = lambda do |*holes, close: true, turned: false|
      sketch = Gesso::Sketch.new(width: 30, height: 30)
      sketch.background(0)
      sketch.fill(255, 0, 0)
      sketch.stroke(0, 0, 255)
      sketch.translate(1, 0)
      sketch.begin_shape
      corners.(2, 26).each { |point| sketch.vertex(*point) }
      holes.each do |hole|
        sketch.begin_contour
        (turned ? hole.reverse : hole).each { |point| sketch.vertex(*point) }
        sketch.end_contour
      end
      sketch.end_shape(close: close)
      sketch.canvas
    end
    holed = draw.(corners.(6, 12), corners.(15, 22))
    row = (0...30).map { |x| %w[. # o][[[0, 0, 0, 255], [255, 0, 0, 255], [0, 0, 255, 255]].index(holed[x, 9])] }

    expect(row.join).to eq("...o###o.....o#############o..")
    expect([holed[14, 14], holed[19, 18]]).to eq([[255, 0, 0, 255], [0, 0, 0, 255]])
    expect(draw.(corners.(6, 12), corners.(15, 22), turned: true).bytes).to eq(holed.bytes)
    expect(draw.([], [[1, 1], [5, 5]]).bytes).to eq(draw.().bytes)

    open = draw.(corners.(6, 12), close: false)
    expect([open[3, 9], open[7, 9], open[5, 9]]).to eq([[0, 0, 0, 255], [0, 0, 255, 255], [0, 0, 0, 255]])
    expect { Gesso::Sketch.new.begin_contour }.to raise_error(RuntimeError, /begin_shape/)
  end

  it "draws a part of a shape for every few vertices, each with its own color" do
    places = [[2, 2], [2, 26], [14, 3], [15, 25], [27, 2], [28, 27], [38, 4]]
    parts = {
      points: places.map { |place| [place] },
      lines: places.each_slice(2).first(3),
      triangles: places.each_slice(3).first(2),
      triangle_strip: places.each_cons(3),
      triangle_fan: places.drop(1).each_cons(2).map { |pair| [places.first, *pair] },
      quads: [places.first(4)],
      quad_strip: [[0, 1, 3, 2], [2, 3, 5, 4]].map { |indices| places.values_at(*indices) }
    }
    paint = ->(sketch, place) { [:fill, :stroke].each { |name| sketch.public_send(name, 60 + places.index(place) * 30, 90, 200) } }
    parts.each do |kind, expected|
      shape, single = Array.new(2) { Gesso::Sketch.new(width: 40, height: 30) }
      shape.begin_shape(kind)
      places.each do |place|
        paint.(shape, place)
        shape.vertex(*place)
      end
      shape.end_shape
      expected.each do |part|
        paint.(single, part.max_by { |place| places.index(place) })
        case part.length
        when 1 then single.point(*part[0])
        when 2 then single.line(*part.flatten)
        when 3 then single.triangle(*part.flatten)
        else single.quad(*part.flatten)
        end
      end
      expect(shape.canvas.bytes == single.canvas.bytes).to be(true), kind.inspect
    end
  end

  it "rejects unknown kinds of shapes, and curves and holes inside them" do
    sketch = Gesso::Sketch.new(width: 20, height: 20)
    expect { sketch.begin_shape(:strip) }.to raise_error(ArgumentError, /:points, :lines, :triangles/)
    sketch.begin_shape(:triangles)
    sketch.vertex(1, 1)
    expect { sketch.begin_contour }.to raise_error(RuntimeError, "begin_contour requires begin_shape without a kind")
    expect { sketch.curve_vertex(1, 1) }.to raise_error(RuntimeError, /without a kind/)
    expect { sketch.bezier_vertex(1, 1, 2, 2, 3, 3) }.to raise_error(RuntimeError, /without a kind/)
    sketch.end_shape
    sketch.begin_shape
    [[0, 0], [20, 0], [20, 20]].each { |x, y| sketch.vertex(x, y) }
    sketch.end_shape
    expect(sketch.canvas[15, 5]).to eq([255, 255, 255, 255])
  end

  it "ends an open contour with the shape and continues the outline after it" do
    sketch = Gesso::Sketch.new(width: 20, height: 20)
    sketch.no_stroke
    sketch.begin_shape
    sketch.vertex(0, 0)
    sketch.vertex(20, 0)
    sketch.begin_contour
    [[4, 4], [8, 4], [8, 8], [4, 8]].each { |x, y| sketch.vertex(x, y) }
    sketch.end_contour
    sketch.vertex(20, 20)
    sketch.vertex(0, 20)
    sketch.begin_contour
    sketch.vertex(12, 14)
    sketch.bezier_vertex(12, 11, 18, 11, 18, 14)
    sketch.end_shape

    expect([[5, 5], [15, 13], [15, 15], [2, 18]].map { |x, y| sketch.get(x, y)[3] }).to eq([0, 0, 255, 255])
  end

  it "draws again after no_loop only when asked" do
    sketch = Gesso::Sketch.new(width: 2, height: 2)
    drawn = 0
    sketch.setup { sketch.no_loop }
    sketch.draw { drawn += 1; sketch.background(drawn * 100) }
    sketch.mouse_pressed { sketch.redraw }
    first = sketch.frame.bytes

    expect(sketch.frame.bytes).to eq(first)
    expect([drawn, sketch.frame_count]).to eq([1, 1])
    sketch.handle(type: :mouse_press, x: 1, y: 1)
    2.times { sketch.frame }
    expect([drawn, sketch.get(0, 0)[0]]).to eq([2, 200])
  end

  describe "a window after no_loop" do
    let(:log) { [] }
    let(:sketch) { Gesso::Sketch.new(width: 2, height: 2) }

    # Each script entry is one wait: a list of events, or a block to run while the window waits.
    def run_window(*script, waits: true)
      log = self.log
      events = []
      closed = false
      window = Object.new
      { width: 2, height: 2, close: nil }.each { |name, value| window.define_singleton_method(name) { value } }
      window.define_singleton_method(:should_close?) { closed }
      window.define_singleton_method(:poll_events_raw) { events.shift(events.length) }
      window.define_singleton_method(:set_pixels) { |_bytes| log << :present; closed = true if log.count(:present) == 5 }
      if waits
        window.define_singleton_method(:wait_events) do |timeout|
          log << :wait
          step = script.shift
          closed = true if script.empty?
          step.is_a?(Array) ? events.concat(step).any? : (step.call; false)
        end
      end
      require "rbgl"
      allow(RBGL::GUI::Window).to receive(:new).and_return(window)
      allow(Gesso::Runner::Window).to receive(:sleep)
      Gesso::Runner::Window.run(sketch)
      log
    end

    before do
      sketch.setup { sketch.no_loop }
      sketch.draw { log << :draw; sketch.background(0) }
    end

    it "waits for events instead of presenting the same picture" do
      sketch.mouse_pressed { sketch.redraw }
      click = [{ type: :mouse_press, x: 0, y: 0 }]

      expect(run_window([], [], click, [])).to eq(%i[draw present wait wait wait draw present wait])
    end

    it "draws after a redraw from another thread" do
      expect(run_window([], -> { Thread.new { sketch.redraw }.join }, [], [])).to eq(%i[draw present wait wait draw present wait wait])
    end

    it "keeps its pace while it animates, records a GIF, or has an rbgl version that cannot wait" do
      expect(run_window(waits: false)).to eq([:draw] + [:present] * 5)
      log.clear
      sketch.no_loop(false)
      expect(run_window).to eq(%i[draw present] * 5)
      log.clear
      sketch.no_loop
      Dir.mktmpdir do |directory|
        sketch.save_gif(File.join(directory, "still.gif"), frames: 9)
        expect(run_window).to eq([:present] * 5)
      end
    end
  end

  it "animates again after no_loop is turned off" do
    sketch = Gesso::Sketch.new(width: 2, height: 2)
    drawn = 0
    paused = false
    sketch.draw { drawn += 1 }
    sketch.key_pressed { sketch.no_loop(paused = !paused) }
    counts = 3.times.map do
      2.times { sketch.frame }
      sketch.handle(type: :key_press, key: :p)
      drawn
    end

    expect(counts).to eq([2, 2, 4])
  end

  it "names the window with title" do
    require "rbgl"
    options = nil
    allow(RBGL::GUI::Window).to receive(:new).and_wrap_original do |original, **arguments|
      options = arguments
      original.call(**arguments)
    end
    Dir.mktmpdir do |directory|
      [nil, "Breakout"].each do |name|
        sketch = Gesso::Sketch.new(width: 2, height: 2)
        sketch.setup { sketch.title(name) } if name
        Gesso::Runner::Window.run(sketch, backend: :file, output_dir: directory)
        expect(options[:title]).to eq(name || "gesso")
      end
    end
  end

  it "fills concave polygons and shapes that reach over the canvas" do
    sketch = Gesso::Sketch.new(width: 6, height: 4)
    sketch.no_stroke
    sketch.background(0)
    sketch.begin_shape
    [[-2, -3], [8, -3], [8, 3], [3, 1], [-2, 3]].each { |x, y| sketch.vertex(x, y) }
    sketch.end_shape

    rows = 4.times.map { |y| 6.times.map { |x| sketch.get(x, y)[0].positive? ? "#" : "." }.join }
    expect(rows).to eq(%w[###### ##..## ...... ......])
  end

  describe "command line" do
    def gesso(*arguments, sketch: nil)
      root = File.expand_path("..", __dir__)
      Dir.mktmpdir do |directory|
        File.write(File.join(directory, "sketch.rb"), sketch) if sketch
        output, status = Open3.capture2e(Gem.ruby, "-I#{root}/lib", "#{root}/exe/gesso", *arguments, chdir: directory)
        [output, status.success?, Dir.children(directory).sort - ["sketch.rb"], *Dir[File.join(directory, "out/*")].sort.map { |path| Tessel.read(path) }]
      end
    end

    it "draws the sketch of a file that calls Gesso.run" do
      %w[headless window].each do |runner|
        sketch = "Gesso.run(width: 8, height: 4, runner: :#{runner}) { draw { background frame_count * 40 * cos(0) } }"
        output, success, files, *images = gesso("render", "sketch.rb", "--frames", "2", sketch: sketch)
        expect([output, success, files]).to eq(["", true, ["out"]])
        expect(images.map { |image| [image.width, image.height, image[0, 0][0]] }).to eq([[8, 4, 0], [8, 4, 40]])
      end
    end

    it "calls the functions of Math at the top level of a file" do
      _, success, _, image = gesso("render", "sketch.rb", sketch: "size 8, 4\ndraw { background sqrt(1600) }\n")
      expect([success, image[0, 0][0]]).to eq([true, 40])
    end

    it "names the valid backends without the methods that were running" do
      output, success, = gesso("run", "sketch.rb", "--backend", "screen", sketch: "size 8, 4\n")
      expect([success, output.lines.length]).to eq([false, 1])
      expect(output).to start_with("gesso: Unknown backend: screen")
    end

    it "writes the last frame to the standard output" do
      output, success = gesso("render", "sketch.rb", "-o", "sketch.rb/frame.png", sketch: "size 8, 4\ndraw { background 0 }\n")
      expect([output, success]).to eq(["gesso: File exists - sketch.rb\n", false])

      output, success, files = gesso("render", "sketch.rb", "--frames", "3", "-o", "-", sketch: "size 8, 4\ndraw { background frame_count * 40 }\n")
      expect([success, files, Tessel::PNG.decode(output.b)[0, 0][0]]).to eq([true, [], 80])
    end

    it "writes the kind of file that the output is named after" do
      sketch = "size 8, 4\ndraw { background frame_count * 40 }\n"
      Dir.mktmpdir do |directory|
        paths = %w[a.gif b.APNG new/c.png d.jpg e.svg].map { |name| File.join(directory, name) }
        paths.each { |path| expect(gesso("render", "sketch.rb", "--frames", "3", "-o", path, sketch:).first(3)).to eq(["", true, []]) }
        expect(Flipbook.read(paths[0]).map { |frame| frame[0, 0][0] }).to eq([0, 40, 80])
        expect(File.binread(paths[1]).scan("fcTL").length).to eq(3)
        expect(File.read(paths.last)).to include('fill="#505050"')
        expect(paths[2, 2].map { |path| Tessel.read(path)[0, 0][0] }).to all(be_within(2).of(80))

        gesso("render", "sketch.rb", "--frames", "2", "--fps", "4", "-o", paths[0], sketch:)
        hundredths = File.binread(paths[0]).scan(/\x21\xF9\x04.(..)/mn).flatten.map { |bytes| bytes.unpack1("v") }
        expect(hundredths).to eq([25, 25])
      end
    end

    it "points to -o when only a name is given, and leaves other arguments to the sketch" do
      sketch = "size 8, 4\nputs ARGV.first\n"
      expect(gesso("render", "sketch.rb", "a.gif", sketch:)).to eq(["gesso: unexpected argument: a.gif; name the output with -o\n", false, []])
      expect(gesso("render", "sketch.rb", "blue", sketch:).first(3)).to eq(["blue\n", true, ["out"]])
    end

    it "prints its version" do
      expect(gesso("--version").first(2)).to eq(["#{Gesso::VERSION}\n", true])
      expect(gesso("-v").first(2)).to eq(gesso("--version").first(2))
      expect(gesso("help").first(2)).to eq(gesso("--help").first(2))
    end

    it "passes keyword arguments through the top-level methods" do
      output, success, _files, frame = gesso("render", "sketch.rb", sketch: <<~RUBY)
        size 20, 10
        draw do
          background 0
          stroke 255
          begin_shape
          vertex 1, 1
          vertex 18, 1
          vertex 18, 8
          end_shape close: false
        end
      RUBY

      expect([output, success]).to eq(["", true])
      expect([frame[10, 1], frame[1, 4]]).to eq([[255, 255, 255, 255], [0, 0, 0, 255]])
    end

    it "finishes a GIF recording when it renders" do
      output, success, files, *frames = gesso("render", "sketch.rb", sketch: "size 4, 4\nsave_gif 'a.gif', frames: 3, fps: 30\ndraw { background frame_count * 90 }\n")

      expect([output, success, files, frames.length]).to eq(["", true, %w[a.gif out], 3])
    end

    it "shows the line of the sketch that failed and suggests a name after a typo" do
      { "noStroke" => "no_stroke", "circle mouseX, 5, 2" => "mouse_x", "circle 1, nil, 2" => nil }.each do |line, suggestion|
        output, success = gesso("render", "sketch.rb", sketch: "draw do\n  #{line}\nend\n")
        expect(success).to be(false)
        expect(output.lines.first).to eq("gesso: sketch.rb:2: #{line}\n")
        expect(output).to match(/Did you mean\?  #{suggestion}$/) if suggestion
      end
    end

    it "explains wrong arguments in one line" do
      expect(gesso("--help").first(2)).to match([/\Ausage: gesso render/, true])
      { [] => /\Ausage/, %w[render] => /\Ausage/, %w[run missing.rb] => /\Agesso: no such file: missing.rb/, %w[render a.rb --frames x] => /\Agesso: invalid argument/ }.each do |arguments, message|
        output, success = gesso(*arguments)
        expect(output).to match(message)
        expect(output.lines.length).to eq(1)
        expect(success).to be(false)
      end
    end
  end

  it "renders and caches shader backgrounds" do
    sketch = Gesso::Sketch.new(width: 2, height: 2)
    sketch.instance_eval do
      draw do
        shader_background(:gradient) do |frag_coord, resolution, _uniforms|
          vec3(frag_coord.y / resolution.y, 0.0, 0.0)
        end
      end
    end

    first = sketch.frame
    expect(first[0, 0][0]).to be > first[0, 1][0]
    shader = sketch.instance_variable_get(:@shader_cache).fetch(:gradient)
    sketch.frame
    expect(sketch.instance_variable_get(:@shader_cache).fetch(:gradient)).to equal(shader)
  end

  it "draws shapes that go on far outside of the canvas" do
    far = 1_000_000_000
    frame_of = lambda do |distance, smoothness|
      sketch = Gesso::Sketch.new(width: 40, height: 30)
      sketch.instance_eval do
        draw do
          background 0
          smooth smoothness
          stroke 255
          fill 200, 0, 0
          line 0, 5, distance, 5
          line 3, -distance, 3, distance
          no_stroke
          rect 10, 10, distance, distance, 5
          fill 0, 0, 200
          triangle 20, 20, 20 + distance, 20, 20, 20 + distance
        end
      end
      sketch.frame.bytes
    end
    [true, false].each { |smooth| expect(frame_of.call(far, smooth) == frame_of.call(200, smooth)).to be(true) }

    sketch = Gesso::Sketch.new(width: 40, height: 30)
    tiles = Tessel::Image.new(2, 2, fill: "#ff0000").tap { |image| image[1, 1] = "#0000ff" }
    sketch.instance_eval do
      draw do
        background 0
        image tiles, -far, -far, 2 * far, 2 * far
        stroke 255
        stroke_dash 4, 4
        line(-far, 7, far, 7)
        stroke_dash
        no_fill
        bezier 0, 20, far, 20, far, 25, 0, 25
        circle 20, 20 + far, far
      end
    end
    frame = sketch.frame
    expect([frame[1, 0], frame[1, 14]]).to eq([[0, 0, 255, 255]] * 2)
    expect((0...40).count { |x| frame[x, 7] == [255] * 4 }).to be_between(16, 24)
    expect([frame[5, 20], frame[5, 25], frame[20, 20]]).to all(eq([255] * 4))
  end

  it "keeps the tint, the mode, and the part of an image larger than the canvas" do
    sheet = Tessel::Image.new(4, 2, fill: "#ffffff")
    sheet.fill_rect(2, 0, 2, 2, "#ff0000")
    sketch = Gesso::Sketch.new(width: 40, height: 30)
    sketch.instance_eval do
      draw do
        background 0
        image_mode :center
        tint 255, 100, 100
        image sheet, 20, 15, 5000, 5000, 1, 0, 2, 2
        no_tint
        point 0, 0
      end
    end
    frame = sketch.frame
    expect([frame[19, 15], frame[20, 15]]).to eq([[255, 100, 100, 255], [255, 0, 0, 255]])
  end

  describe "shapes with hard edges" do
    def drawn(width = 60, height = 60, &block)
      sketch = Gesso::Sketch.new(width: width, height: height)
      sketch.instance_eval(&block)
      canvas = sketch.canvas
      height.times.flat_map { |y| width.times.filter_map { |x| [x, y] if canvas[x, y][3].positive? } }
    end

    it "fill the rows of an ellipse whose middle lies inside" do
      [[30, 30, 10, 20...40], [30, 30.5, 10, 20..40], [30, 30.25, 10, 20...40], [30, 5, 10, 0...15], [30, 55, 10, 45...60]].each do |x, y, radius, rows|
        pixels = drawn { no_stroke; circle x, y, radius }
        expect(pixels.map(&:last).uniq).to eq(rows.to_a), [x, y, radius].inspect
        distances = pixels.map { |column, row| Math.hypot(column - x, row + 0.5 - y) }
        expect(distances.max).to be <= radius + 1
        expect(pixels.length).to be_within(rows.size * 1.5).of(rows.sum { |row| 2 * Math.sqrt([radius**2 - (row + 0.5 - y)**2, 0].max) })
      end
    end

    it "outline an ellipse without a gap" do
      pixels = drawn { no_fill; ellipse 5, 15, 50, 30 }
      nearest = 360.times.map do |degree|
        x, y = 30 + 25 * Math.cos(degree * Math::PI / 180), 30 + 15 * Math.sin(degree * Math::PI / 180)
        pixels.map { |column, row| Math.hypot(column - x, row - y) }.min
      end
      expect(nearest.max).to be < 1
      expect(pixels.map { |column, row| Math.hypot((column - 30) / 25.0, (row - 30) / 15.0) }).to all(be_within(0.08).of(1))
    end

    it "are cut at the borders as if the canvas went on" do
      draw = lambda do |sketch, dx, dy|
        sketch.background(10, 20, 30)
        sketch.fill(200, 100, 50, 128)
        sketch.stroke(0, 255, 0, 100)
        [[1, 3], [1, 17], [4, 0], [5, 23], [9, 11]].each do |weight, shift|
          sketch.stroke_weight(weight)
          [[-3, 12], [32, 12], [15, -3], [15, 26], [0, 0], [29, 23], [-20, 12], [60, 12]].each do |x, y|
            sketch.circle(x + dx, y + dy, 4 + shift / 4)
            sketch.line(x + dx, y + dy, x + dx + shift - 9, y + dy + 6 - weight)
          end
          %i[square round].each { |cap| sketch.stroke_cap(cap) && sketch.line(dx - 8, dy + shift, dx + 38, dy + 23 - shift) }
        end
      end
      small = Gesso::Sketch.new(width: 30, height: 24).tap { |sketch| draw.call(sketch, 0, 0) }
      large = Gesso::Sketch.new(width: 130, height: 124).tap { |sketch| draw.call(sketch, 50, 50) }

      expect(small.canvas.bytes).to eq(large.canvas.crop(50, 50, 30, 24).bytes)
    end
  end

  it "rounds a mixed channel to the nearest number, and leaves an opaque canvas opaque" do
    mixed = lambda do |mode, below, *above|
      sketch = Gesso::Sketch.new(width: 4, height: 4)
      sketch.background(below)
      sketch.blend_mode(mode)
      sketch.no_stroke
      sketch.fill(*above)
      sketch.rect(0, 0, 4, 4)
      sketch.get(1, 1)
    end
    # 13 * 41 * 61 is the smallest number above half of 255 * 255.
    expect(mixed[:multiply, 13, 214, 61]).to eq([12, 12, 12, 255])
    expect(mixed[:screen, 242, 41, 61]).to eq([243, 243, 243, 255])

    [254, 255].each do |alpha|
      sketch = Gesso::Sketch.new(width: 4, height: 4)
      sketch.smooth
      sketch.no_stroke
      sketch.background(0)
      sketch.fill(255, alpha)
      sketch.rect(0, 0, 4, 4)
      expect(sketch.get(1, 1)).to eq([alpha, alpha, alpha, 255])
    end
    sketch = Gesso::Sketch.new(width: 4, height: 4)
    sketch.smooth
    sketch.no_stroke
    sketch.background(0)
    sketch.blend_mode(:add)
    sketch.fill(255)
    sketch.rect(0.5, 0, 2, 4)
    expect(4.times.map { |x| sketch.get(x, 1).first }).to eq([128, 255, 128, 0])
  end
end
