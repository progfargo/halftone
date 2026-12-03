# halftone

A desktop halftone editor for engraving pictures into plywood, written in Zig with
LVGL and SDL3.

A photo on wood needs only one tone: burned or cut wood against plain wood. halftone
turns a picture into marks whose size follows the darkness (large dots or wide lines
where the picture is dark, plain wood where it is light), shows how they will look on
plywood, and saves them as files for a laser engraver or a CNC router with a V-bit.

![The Halftone page](docs/halftone_page.png)

## How it works

The app has three steps, one page each:

1. **Picture**: choose a picture (PNG, JPEG, BMP, GIF, TGA, PSD, PNM) and the size of
   the workpiece. The workpiece is an orange frame over the picture: only the part
   inside it is engraved; where the picture does not reach, the wood stays plain.
   - Drag: moves the picture under the frame.
   - Mouse wheel: makes the picture larger or smaller around the pointer.
   - Ctrl + drag: moves the frame over the picture.
   - Ctrl + wheel: makes the frame larger or smaller (its proportion kept).
   - "Fill the workpiece" makes the picture just cover the frame and centers it.
2. **Gray tones**: brightness, contrast, gamma and invert. The halftone follows these
   tones.
3. **Halftone**: the pattern and the size of its marks, and the settings of the laser
   and the CNC. The preview shows the marks on plywood at the size they will be cut.

Patterns:

- **Dots**: round dots on a square grid; a dot's area follows the darkness.
- **Lines**: straight parallel lines; a line's width changes along it.
- **Wavy lines**: the same along a wave (wave height and wavelength can be set).
- **Concentric circles** and **Spiral**: around a center that can be moved.
- **Crosshatch**: 2-4 layers of lines at different angles; darker parts get more
  layers. The lines are all the same width, or grow with the tone.
- **Squiggle**: lines of one width that wave higher and more often where the picture
  is darker.
- **Maze**: the walls of a maze on a square grid; a wall's width follows the darkness.

Samples: the app's sample picture on a 200 × 250 mm workpiece, every pattern with
its suggested settings, as the preview shows them on plywood.

<table>
<tr><td align="center"><a href="docs/sample_dots.png"><img src="docs/thumbs/sample_dots.png" width="240" alt="Dots"></a><br>Dots</td><td align="center"><a href="docs/sample_lines.png"><img src="docs/thumbs/sample_lines.png" width="240" alt="Lines"></a><br>Lines</td><td align="center"><a href="docs/sample_wavy.png"><img src="docs/thumbs/sample_wavy.png" width="240" alt="Wavy lines"></a><br>Wavy lines</td></tr>
<tr><td align="center"><a href="docs/sample_rings.png"><img src="docs/thumbs/sample_rings.png" width="240" alt="Concentric circles"></a><br>Concentric circles</td><td align="center"><a href="docs/sample_spiral.png"><img src="docs/thumbs/sample_spiral.png" width="240" alt="Spiral"></a><br>Spiral</td><td align="center"><a href="docs/sample_hatch.png"><img src="docs/thumbs/sample_hatch.png" width="240" alt="Crosshatch"></a><br>Crosshatch</td></tr>
<tr><td align="center"><a href="docs/sample_squiggle.png"><img src="docs/thumbs/sample_squiggle.png" width="240" alt="Squiggle"></a><br>Squiggle</td><td align="center"><a href="docs/sample_maze.png"><img src="docs/thumbs/sample_maze.png" width="240" alt="Maze"></a><br>Maze</td></tr>
</table>

Click a picture to see it larger.

The pictures are made by the app itself, in the `halftone` folder:
`HALFTONE_TEST=1 SDL_VIDEO_DRIVER=offscreen HALFTONE_TEST_DIR=/tmp/halftone-test HALFTONE_SAMPLES=<dir> ./zig-out/bin/halftone`
saves them as BMP.

Pitch, largest mark (as a part of the pitch), angle and smallest mark can be set; the
panel shows only the settings of the selected pattern.
Marks below the smallest mark are left out, so the lightest parts stay plain wood.

"Suggested settings" proposes tones and a pattern size for the chosen part of the
picture (levels and gamma from the picture's tones, pitch from the workpiece size, the
center of circles and spirals on the part with the most detail). They are a starting
point.

Every setting has a "?" that explains it. The Help window explains zooming and
panning, where the files start, preparing the laser and the CNC, safety, and how to
check the files before the first run (CAMotics, NC Viewer, GRBL `$C`, LaserGRBL).

Under the drawing the app shows the size, the number of marks, how much of the
workpiece is engraved, and the estimated time for the laser and the V-bit.

## Files

- **SVG (laser)**: the marks as filled shapes at actual size (mm), for laser software
  such as LightBurn or LaserGRBL. Origin at the top left.
- **G-code (laser)**: for GRBL in laser mode (`$32=1`). Dots are burned as concentric
  circles one beam width apart; lines in passes one beam width apart, each pass only
  where the line is wide enough. Power is given in percent and written as S using
  "S at full power" (GRBL `$30`).
- **G-code (V-bit)**: for a CNC router with a V-bit. The width of a mark sets its
  depth from the bit angle; dots are plunges, lines are grooves whose depth changes
  along them. Marks deeper than "Deepest cut" are cut narrower (shown as a warning).

G-code is in millimeters with the origin at the bottom left corner of the workpiece,
Y up, Z = 0 on the surface of the plywood. The time estimates do not include
acceleration, so the real job usually takes longer.

The tests read every saved file back like a machine would (laser mode and power set
before burning, no rapid moves inside the wood, the depth limit, everything on the
workpiece), draw it, and compare the result with the halftone, for every pattern.

## Usage

```sh
halftone                 # opens with a sample picture
halftone picture.jpg     # opens with this picture
```

| Key | Action |
|---|---|
| Ctrl+O | Choose a picture |
| Drag / wheel | Move / zoom the picture (Picture page) |
| Ctrl + drag / Ctrl + wheel | Move / size the workpiece frame (Picture page) |
| Enter | Take the typed number |
| Esc | Close the Help window or the settings panel |
| Ctrl+V | Paste into the text field |

On macOS, Cmd works in place of Ctrl.

## Tools

- [Zig](https://ziglang.org) 0.17.1: the language and the build system.
- [LVGL](https://lvgl.io) 9.6: the user interface.
- [SDL3](https://libsdl.org) (through
  [allyourcodebase/SDL](https://github.com/allyourcodebase/SDL)): the window, mouse
  and keyboard, and the native open and save dialogs.
- [stb](https://github.com/nothings/stb) (`stb_image`): reading picture files.
- Fonts: Montserrat and Font Awesome Free (in `assets/`).

No system libraries are needed besides libc.

## Building

The only requirement is Zig 0.17.1. LVGL, SDL3 and stb are fetched and built by
`zig build`; the first build takes a few minutes. The app is in the `halftone`
folder:

```sh
cd halftone
zig build                # zig-out/bin/halftone (ReleaseSafe)
zig build run
zig build -Doptimize=Debug
```

The default build is ReleaseSafe: a debug build is about ten times slower in the pixel
loops, and dragging and zooming stutter.

## Tests

```sh
zig build test           # in the halftone folder
```

runs the unit tests of the calculation (tones, patterns, the saved files and their
checks).

The in-app test drives the real UI without opening a window (opens pictures, drags and
zooms, changes settings, tries every pattern, saves every kind of file and checks
them), in the `halftone` folder:

```sh
HALFTONE_TEST=1 SDL_VIDEO_DRIVER=offscreen HALFTONE_TEST_DIR=/tmp/halftone-test ./zig-out/bin/halftone
```

It prints `test: ok` at the end. Add `HALFTONE_SHOT=<dir>` to save screenshots (BMP).

## Platforms

Developed and tested on Linux. Nothing in the code is Linux-specific (SDL3 provides
the window and the file dialogs), but other systems have not been tried.

Built with [Claude Code](https://claude.com/claude-code). I defined the
features and requirements, chose the tools (Zig, LVGL, SDL3, stb),
reviewed the results and tested the app; Claude wrote most of the code.

## License

MIT (see `LICENSE`). Bundled fonts: Montserrat (SIL Open Font License, `assets/Montserrat-OFL.txt`) and
Font Awesome Free (`assets/FontAwesome-LICENSE.txt`).
