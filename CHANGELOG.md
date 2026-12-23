# Changelog

## [Unreleased]

- Draw thick strokes, `noise`, and `shader_background` several times faster.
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
