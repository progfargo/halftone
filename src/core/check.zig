//! Checks of the engraving files, run by the unit tests: the files are read
//! back as a machine would read them, checked for mistakes that would spoil
//! the work or be unsafe, and drawn into a bitmap to compare with the
//! halftone they were made from.
//!
//! - SVG: every shape on the workpiece.
//! - Laser G-code: laser mode (M4) before burning, power and speed set,
//!   circles complete, everything on the workpiece, ends with the laser off.
//! - V-bit G-code: spindle on before cutting, the first move goes up, no
//!   rapid move (G0) in the wood or sideways at the surface, nothing deeper
//!   than the deepest cut, grooves on the workpiece, ends up and off.

const std = @import("std");
const Allocator = std.mem.Allocator;
const pattern = @import("pattern.zig");
const output = @import("output.zig");
const Geometry = pattern.Geometry;

/// Positions in the files have 3 decimals
const eps = 0.0015;

// ---------------------------------------------------------------------------
// Reading G-code

const Words = struct {
    vals: [26]?f64 = @splat(null),

    fn get(w: *const Words, c: u8) ?f64 {
        return w.vals[c - 'A'];
    }
};

/// The words of one line (letter + number), without comments.
fn parseLine(line: []const u8) !Words {
    var w: Words = .{};
    const code = line[0 .. std.mem.indexOfAny(u8, line, ";(") orelse line.len];
    var i: usize = 0;
    while (i < code.len) {
        const c = code[i];
        if (c == ' ' or c == '\t' or c == '\r') {
            i += 1;
            continue;
        }
        if (c < 'A' or c > 'Z') return error.BadWord;
        var j = i + 1;
        while (j < code.len and (std.ascii.isDigit(code[j]) or code[j] == '.' or code[j] == '-')) j += 1;
        if (j == i + 1) return error.BadWord;
        w.vals[c - 'A'] = std.fmt.parseFloat(f64, code[i + 1 .. j]) catch return error.BadWord;
        i = j;
    }
    return w;
}

// ---------------------------------------------------------------------------
// Bitmap

/// Which parts of the workpiece are burned or cut, at `ppm` pixels per mm
/// (y down, like the geometry).
pub const Bitmap = struct {
    w: usize,
    h: usize,
    ppm: f64,
    bits: []bool,

    pub fn init(gpa: Allocator, W: f64, H: f64, ppm: f64) !Bitmap {
        const w: usize = @intFromFloat(@ceil(W * ppm));
        const h: usize = @intFromFloat(@ceil(H * ppm));
        const bits = try gpa.alloc(bool, w * h);
        @memset(bits, false);
        return .{ .w = w, .h = h, .ppm = ppm, .bits = bits };
    }

    pub fn deinit(b: *Bitmap, gpa: Allocator) void {
        gpa.free(b.bits);
    }

    /// Marks the pixels whose middle is within distance f(px, py) <= 0 (mm).
    fn fill(b: *Bitmap, x0: f64, y0: f64, x1: f64, y1: f64, ctx: anytype, comptime f: fn (@TypeOf(ctx), f64, f64) bool) void {
        const fw: f64 = @floatFromInt(b.w);
        const fh: f64 = @floatFromInt(b.h);
        const ix0: usize = @intFromFloat(std.math.clamp(@floor(x0 * b.ppm), 0, fw));
        const ix1: usize = @intFromFloat(std.math.clamp(@ceil(x1 * b.ppm), 0, fw));
        const iy0: usize = @intFromFloat(std.math.clamp(@floor(y0 * b.ppm), 0, fh));
        const iy1: usize = @intFromFloat(std.math.clamp(@ceil(y1 * b.ppm), 0, fh));
        for (iy0..iy1) |y| for (ix0..ix1) |x| {
            const mx = (@as(f64, @floatFromInt(x)) + 0.5) / b.ppm;
            const my = (@as(f64, @floatFromInt(y)) + 0.5) / b.ppm;
            if (f(ctx, mx, my)) b.bits[y * b.w + x] = true;
        };
    }

    /// A segment whose half width goes from ra to rb, with round ends.
    pub fn capsule(b: *Bitmap, ax: f64, ay: f64, ra: f64, bx: f64, by: f64, rb: f64) void {
        const C = struct { ax: f64, ay: f64, ra: f64, bx: f64, by: f64, rb: f64 };
        const m = @max(ra, rb);
        b.fill(@min(ax, bx) - m, @min(ay, by) - m, @max(ax, bx) + m, @max(ay, by) + m, C{ .ax = ax, .ay = ay, .ra = ra, .bx = bx, .by = by, .rb = rb }, struct {
            fn in(c: C, x: f64, y: f64) bool {
                const dx = c.bx - c.ax;
                const dy = c.by - c.ay;
                const l2 = dx * dx + dy * dy;
                const t = if (l2 > 1e-12) std.math.clamp(((x - c.ax) * dx + (y - c.ay) * dy) / l2, 0, 1) else 0;
                return std.math.hypot(x - (c.ax + t * dx), y - (c.ay + t * dy)) <= c.ra + t * (c.rb - c.ra);
            }
        }.in);
    }

    /// The band between radius r0 and r1 around (cx, cy).
    pub fn ring(b: *Bitmap, cx: f64, cy: f64, r0: f64, r1: f64) void {
        const C = struct { cx: f64, cy: f64, r0: f64, r1: f64 };
        b.fill(cx - r1, cy - r1, cx + r1, cy + r1, C{ .cx = cx, .cy = cy, .r0 = r0, .r1 = r1 }, struct {
            fn in(c: C, x: f64, y: f64) bool {
                const d = std.math.hypot(x - c.cx, y - c.cy);
                return d >= c.r0 and d <= c.r1;
            }
        }.in);
    }

    /// Is the pixel at (x, y) mm marked?
    pub fn at(b: *const Bitmap, x: f64, y: f64) bool {
        const ix: usize = @intFromFloat(std.math.clamp(@floor(x * b.ppm), 0, @as(f64, @floatFromInt(b.w - 1))));
        const iy: usize = @intFromFloat(std.math.clamp(@floor(y * b.ppm), 0, @as(f64, @floatFromInt(b.h - 1))));
        return b.bits[iy * b.w + ix];
    }

    /// Marked fraction
    pub fn coverage(b: *const Bitmap) f64 {
        var n: usize = 0;
        for (b.bits) |v| n += @intFromBool(v);
        return @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(b.bits.len));
    }
};

/// The halftone itself, for comparing with what the files burn or cut.
pub fn drawGeometry(b: *Bitmap, g: *const Geometry) void {
    for (g.dots.items) |d| b.ring(d.x, d.y, 0, d.r);
    for (0..g.pathCount()) |i| {
        const p = g.path(i);
        for (1..p.len) |k| b.capsule(p[k - 1].x, p[k - 1].y, p[k - 1].w / 2, p[k].x, p[k].y, p[k].w / 2);
    }
}

// ---------------------------------------------------------------------------
// SVG

pub const SvgReport = struct { circles: usize = 0, paths: usize = 0 };

/// Checks the size and that every shape is on the workpiece.
pub fn checkSvg(text: []const u8, W: f64, H: f64) !SvgReport {
    var r: SvgReport = .{};
    var buf: [128]u8 = undefined;
    const head = try std.fmt.bufPrint(&buf, "viewBox=\"0 0 {d:.3} {d:.3}\"", .{ W, H });
    if (std.mem.indexOf(u8, text, head) == null) return error.WrongSize;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "<circle ")) {
            const cx = try attr(line, "cx");
            const cy = try attr(line, "cy");
            const rr = try attr(line, "r");
            if (rr <= 0) return error.EmptyShape;
            try inside(cx - rr, cy - rr, W, H);
            try inside(cx + rr, cy + rr, W, H);
            r.circles += 1;
        } else if (std.mem.startsWith(u8, line, "<path d=\"M")) {
            const d = line["<path d=\"M".len .. std.mem.indexOf(u8, line, " Z\"") orelse return error.BadPath];
            var pts = std.mem.splitSequence(u8, d, " L");
            var n: usize = 0;
            while (pts.next()) |pt| : (n += 1) {
                var xy = std.mem.splitScalar(u8, pt, ' ');
                const x = try std.fmt.parseFloat(f64, xy.next() orelse return error.BadPath);
                const y = try std.fmt.parseFloat(f64, xy.next() orelse return error.BadPath);
                try inside(x, y, W, H);
            }
            if (n < 4) return error.BadPath;
            r.paths += 1;
        }
    }
    return r;
}

fn attr(line: []const u8, comptime name: []const u8) !f64 {
    const key = " " ++ name ++ "=\"";
    const i = (std.mem.indexOf(u8, line, key) orelse return error.BadShape) + key.len;
    const j = std.mem.indexOfScalarPos(u8, line, i, '"') orelse return error.BadShape;
    return std.fmt.parseFloat(f64, line[i..j]);
}

fn inside(x: f64, y: f64, W: f64, H: f64) !void {
    if (x < -eps or y < -eps or x > W + eps or y > H + eps) return error.OutsideWorkpiece;
}

// ---------------------------------------------------------------------------
// Laser G-code

pub const LaserReport = struct {
    /// burning moves (lines and circles)
    burns: usize = 0,
    circles: usize = 0,
    /// length burned (mm)
    length: f64 = 0,
};

/// Reads laser G-code for a W x H mm workpiece and a beam `beam` mm wide.
/// With a bitmap, draws what is burned (y flipped back to the geometry's).
pub fn checkLaser(text: []const u8, W: f64, H: f64, beam: f64, bm: ?*Bitmap) !LaserReport {
    var r: LaserReport = .{};
    var x: f64 = 0;
    var y: f64 = 0;
    var s: f64 = 0;
    var f: f64 = 0;
    var mode: enum { off, m3, m4 } = .off;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const w = try parseLine(line);
        if (w.get('S')) |v| s = v;
        if (w.get('F')) |v| f = v;
        if (w.get('M')) |m| switch (@as(i32, @intFromFloat(m))) {
            3 => mode = .m3,
            4 => mode = .m4,
            5 => mode = .off,
            2 => if (mode != .off) return error.LaserLeftOn,
            else => {},
        };
        const g = w.get('G') orelse continue;
        const gi: i32 = @intFromFloat(g);
        if (gi != 0 and gi != 1 and gi != 2 and gi != 3) continue;
        const nx = w.get('X') orelse x;
        const ny = w.get('Y') orelse y;
        try inside(nx, ny, W, H);
        if (gi != 0) {
            // M4: power follows the speed (needs GRBL laser mode); M3 would burn
            // harder in corners and slow moves
            if (mode != .m4) return error.NotLaserMode;
            if (s <= 0 or f <= 0) return error.BurnWithoutPowerOrSpeed;
            r.burns += 1;
            if (gi == 1) {
                r.length += std.math.hypot(nx - x, ny - y);
                if (bm) |b| b.capsule(x, H - y, beam / 2, nx, H - ny, beam / 2);
            } else {
                if (@abs(nx - x) > eps or @abs(ny - y) > eps) return error.ArcNotFullCircle;
                const i = w.get('I') orelse 0;
                const j = w.get('J') orelse 0;
                const rad = std.math.hypot(i, j);
                const cx = x + i;
                const cy = y + j;
                // the circle the beam follows is on the workpiece (the beam
                // itself reaches half its width further, as on every line)
                try inside(cx - rad, cy - rad, W, H);
                try inside(cx + rad, cy + rad, W, H);
                r.circles += 1;
                r.length += 2 * std.math.pi * rad;
                if (bm) |b| b.ring(cx, H - cy, @max(0, rad - beam / 2), rad + beam / 2);
            }
        }
        x = nx;
        y = ny;
    }
    if (mode != .off) return error.LaserLeftOn;
    return r;
}

// ---------------------------------------------------------------------------
// V-bit G-code

pub const VBitReport = struct {
    plunges: usize = 0,
    cuts: usize = 0,
    /// deepest Z (negative, mm)
    deepest: f64 = 0,
};

/// Reads V-bit G-code for a W x H mm workpiece. `angle`: the bit's angle;
/// `max_depth`: the deepest cut allowed. With a bitmap, draws the grooves
/// as they are at the surface.
pub fn checkVBit(text: []const u8, W: f64, H: f64, angle: f64, max_depth: f64, bm: ?*Bitmap) !VBitReport {
    var r: VBitReport = .{};
    const tan_half = @tan(angle * std.math.pi / 360);
    var x: f64 = 0;
    var y: f64 = 0;
    var z: ?f64 = null; // unknown until the first Z move
    var f: f64 = 0;
    var spindle = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const w = try parseLine(line);
        if (w.get('F')) |v| f = v;
        if (w.get('M')) |m| switch (@as(i32, @intFromFloat(m))) {
            3, 4 => spindle = true,
            5 => spindle = false,
            2 => {
                if (spindle) return error.SpindleLeftOn;
                if (z == null or z.? <= 0) return error.EndsInTheWood;
            },
            else => {},
        };
        const g = w.get('G') orelse continue;
        const gi: i32 = @intFromFloat(g);
        if (gi != 0 and gi != 1) continue;
        const nx = w.get('X') orelse x;
        const ny = w.get('Y') orelse y;
        const nz = w.get('Z') orelse z;
        const moves_xy = @abs(nx - x) > eps or @abs(ny - y) > eps;
        if (gi == 0) {
            // the start height is unknown: the first move must go up
            if (z == null and moves_xy) return error.FirstMoveNotUp;
            if (nz) |zz| if (zz < 0) return error.RapidIntoTheWood;
            if (moves_xy and (z.? <= 0 or nz.? <= 0)) return error.RapidAtTheSurface;
        } else {
            const zz = nz orelse return error.CutWithoutHeight;
            if (zz < 0 or (z != null and z.? < 0)) {
                if (!spindle) return error.CutWithSpindleOff;
                if (f <= 0) return error.CutWithoutFeed;
            }
            if (zz < -max_depth - eps) return error.DeeperThanAllowed;
            r.deepest = @min(r.deepest, zz);
            if (zz < 0) {
                // the groove at the surface: as wide as the depth allows
                const rb = -zz * tan_half;
                const ra = if (z) |z0| @max(0, -z0 * tan_half) else rb;
                try inside(nx - rb, ny - rb, W, H);
                try inside(nx + rb, ny + rb, W, H);
                if (moves_xy) {
                    r.cuts += 1;
                    if (bm) |b| b.capsule(x, H - y, ra, nx, H - ny, rb);
                } else {
                    r.plunges += 1;
                    if (bm) |b| b.ring(nx, H - ny, 0, rb);
                }
            }
        }
        x = nx;
        y = ny;
        z = nz;
    }
    if (spindle) return error.SpindleLeftOn;
    return r;
}

// ---------------------------------------------------------------------------
// Tests: every pattern, written and read back

const testing = std.testing;
const tone = @import("tone.zig");

/// A picture of 60 x 40 mm: dark to light from left to right, with a black
/// disc and a white disc, so marks of every size and the edges are covered.
fn testGray(gpa: Allocator) !tone.Gray {
    const cols = 240;
    const rows = 160;
    const lum = try gpa.alloc(f32, cols * rows);
    defer gpa.free(lum);
    for (0..rows) |j| for (0..cols) |i| {
        const x = @as(f64, @floatFromInt(i)) / cols * 60;
        const y = @as(f64, @floatFromInt(j)) / rows * 40;
        var v = x / 60;
        if (std.math.hypot(x - 20, y - 20) < 8) v = 0;
        if (std.math.hypot(x - 45, y - 15) < 6) v = 1;
        lum[j * cols + i] = @floatCast(v);
    };
    return tone.Gray.fromLuminance(gpa, lum, cols, rows, 60, 40, .{});
}

fn written(gpa: Allocator, comptime f: anytype, args: anytype) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    _ = try @call(.auto, f, .{&out.writer} ++ args);
    return out.toOwnedSlice();
}

test "files of every pattern read back right" {
    const gpa = testing.allocator;
    var gray = try testGray(gpa);
    defer gray.deinit(gpa);
    const laser: output.Laser = .{ .beam = 0.15 };
    const vbit: output.VBit = .{ .angle = 90, .max_depth = 1.5 };
    const ppm = 20;

    for (std.enums.values(pattern.Kind)) |kind| {
        // the squiggle's line one beam wide: the laser burns lines in passes one
        // beam apart, so a 0.3 mm line would come out 0.45 mm wide
        var g = try pattern.generate(gpa, &gray, .{ .kind = kind, .pitch = 2, .fill = 0.95, .min_size = 0.15, .squiggle_width = laser.beam });
        defer g.deinit(gpa);
        var ref = try Bitmap.init(gpa, 60, 40, ppm);
        defer ref.deinit(gpa);
        drawGeometry(&ref, &g);

        // SVG: every shape, on the workpiece
        const svg = try written(gpa, output.writeSvg, .{&g});
        defer gpa.free(svg);
        const sr = try checkSvg(svg, 60, 40);
        try testing.expectEqual(g.dots.items.len, sr.circles);
        try testing.expectEqual(g.pathCount(), sr.paths);

        // laser: burns what the halftone shows (the beam rounds widths to
        // whole passes, so within a few percent)
        const lg = try written(gpa, output.writeLaserGcode, .{ &g, laser });
        defer gpa.free(lg);
        var lb = try Bitmap.init(gpa, 60, 40, ppm);
        defer lb.deinit(gpa);
        const lr = try checkLaser(lg, 60, 40, laser.beam, &lb);
        try testing.expect(lr.burns > 0);
        try testing.expectApproxEqRel(ref.coverage(), lb.coverage(), 0.12);
        // no unburned hole in the middle of a dot
        for (g.dots.items) |d| try testing.expect(lb.at(d.x, d.y));
        // and nothing burned where the picture is white
        try testing.expect(!lb.at(45, 15));

        // V-bit: the grooves are the marks
        const vg = try written(gpa, output.writeVBitGcode, .{ &g, vbit });
        defer gpa.free(vg);
        var vb = try Bitmap.init(gpa, 60, 40, ppm);
        defer vb.deinit(gpa);
        const vr = try checkVBit(vg, 60, 40, vbit.angle, vbit.max_depth, &vb);
        try testing.expect(vr.plunges + vr.cuts > 0);
        try testing.expectApproxEqRel(ref.coverage(), vb.coverage(), 0.05);
        try testing.expect(!vb.at(45, 15));
    }
}

test "the checks find broken files" {
    const W = 10;
    const H = 10;
    // laser
    try testing.expectError(error.NotLaserMode, checkLaser("M3 S0\nG1 X1 Y1 S500 F100\nM5\nM2\n", W, H, 0.1, null));
    try testing.expectError(error.BurnWithoutPowerOrSpeed, checkLaser("M4 S0\nG1 X1 Y1 F100\nM5\nM2\n", W, H, 0.1, null));
    try testing.expectError(error.OutsideWorkpiece, checkLaser("M4 S0\nG0 X11 Y1\nM5\nM2\n", W, H, 0.1, null));
    try testing.expectError(error.ArcNotFullCircle, checkLaser("M4 S0\nG0 X2 Y2\nG2 X3 Y2 I-1 J0 S5 F9\nM5\nM2\n", W, H, 0.1, null));
    try testing.expectError(error.LaserLeftOn, checkLaser("M4 S0\nG0 X2 Y2\nM2\n", W, H, 0.1, null));
    _ = try checkLaser("M4 S0\nG0 X2 Y2\nG2 X2 Y2 I-1 J0 S5 F9\nM5\nM2\n", W, H, 0.1, null);
    // V-bit
    try testing.expectError(error.FirstMoveNotUp, checkVBit("G0 X1 Y1\nG0 Z5\n", W, H, 90, 1, null));
    try testing.expectError(error.RapidIntoTheWood, checkVBit("G0 Z5\nG0 Z-0.5\n", W, H, 90, 1, null));
    // sideways in the wood, and sideways touching the surface
    try testing.expectError(error.RapidIntoTheWood, checkVBit("G0 Z5\nM3 S1\nG0 X2 Y2\nG1 Z-0.5 F10\nG0 X4 Y2\n", W, H, 90, 1, null));
    try testing.expectError(error.RapidAtTheSurface, checkVBit("G0 Z5\nM3 S1\nG0 X2 Y2\nG1 Z0 F10\nG0 X4 Y2\n", W, H, 90, 1, null));
    try testing.expectError(error.CutWithSpindleOff, checkVBit("G0 Z5\nG0 X2 Y2\nG1 Z-0.5 F10\n", W, H, 90, 1, null));
    try testing.expectError(error.DeeperThanAllowed, checkVBit("G0 Z5\nM3 S1\nG0 X2 Y2\nG1 Z-1.5 F10\n", W, H, 90, 1, null));
    try testing.expectError(error.OutsideWorkpiece, checkVBit("G0 Z5\nM3 S1\nG0 X0.2 Y2\nG1 Z-0.5 F10\n", W, H, 90, 1, null));
    try testing.expectError(error.SpindleLeftOn, checkVBit("G0 Z5\nM3 S1\nM2\n", W, H, 90, 1, null));
    try testing.expectError(error.BadWord, checkVBit("G0 Z5 X\n", W, H, 90, 1, null));
    _ = try checkVBit("G0 Z5\nM3 S1\nG0 X2 Y2\nG1 Z-0.5 F10\nG1 X3 Y2 Z-0.4\nG0 Z1\nG0 Z5\nM5\nM2\n", W, H, 90, 1, null);
    // SVG
    try testing.expectError(error.OutsideWorkpiece, checkSvg("viewBox=\"0 0 10.000 10.000\"\n<circle cx=\"0.5\" cy=\"5\" r=\"1\"/>\n", W, H));
}
