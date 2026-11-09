# halftone

A desktop halftone editor for engraving pictures into plywood, written in Zig with
LVGL and SDL3.

1. **Picture**: choose a picture (PNG, JPEG, BMP, GIF, TGA, PSD, PNM) and the size of
   the workpiece. The workpiece is a window over the picture: drag the picture and set
   its width to choose the part to engrave.
2. **Gray tones**: brightness, contrast, gamma and invert.
3. **Halftone**: dots, lines, wavy lines, concentric circles or a spiral. The size of
   each mark follows the darkness: a dot's area, a line's width along it. Pitch, the
   largest and smallest mark, angle, wave height and length, and the center of the
   circles and the spiral can be set. The preview shows the marks on plywood.

## Files

- **SVG (laser)**: the marks as filled shapes at actual size (mm), for laser software.
- **G-code (laser)**: for GRBL in laser mode (`$32=1`). Dots are burned as concentric
  circles one beam width apart; lines in passes one beam width apart, each pass only
  where the line is wide enough.
- **G-code (V-bit)**: for a CNC router with a V-bit. The width of a mark sets its
  depth; dots are plunges, lines are grooves whose depth changes along them. Marks
  deeper than the deepest cut are cut narrower (shown as a warning).

G-code is in millimeters with the origin at the bottom left corner of the workpiece,
Z = 0 on its surface. The app estimates the machining time of both.

## Usage

```sh
halftone                 # opens with a sample picture
halftone picture.jpg     # opens with this picture
```

Ctrl+O chooses a picture; Esc closes the settings panel.

## Build

Zig 0.17.1:

```sh
zig build                # zig-out/bin/halftone
zig build run
zig build test           # unit tests of the calculation
```

The first build compiles LVGL and SDL and takes a few minutes. Dependencies (LVGL 9.6,
SDL3, stb) are fetched by `zig build`.
