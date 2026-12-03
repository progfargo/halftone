//! Step 3: files for engraving the halftone into plywood.
//!
//! - SVG: the marks as filled shapes at actual size (mm), for laser software.
//! - Laser G-code (GRBL laser mode, `$32=1`): dots are burned as concentric
//!   circles one beam width apart; a line is burned in passes one beam width
//!   apart, each pass on only where the line is wide enough for it.
//! - V-bit G-code: the width of a mark sets its depth (a V-bit cuts a groove
//!   as wide as twice the depth times the tangent of half its angle). Dots
//!   are plunges, lines are grooves whose depth follows the width.
//!
//! G-code uses millimeters, X to the right, Y up, origin at the bottom left
//! corner of the workpiece, Z = 0 on the surface.

const std = @import("std");
const Writer = std.Io.Writer;
const pattern = @import("pattern.zig");
const Geometry = pattern.Geometry;
const Pt = pattern.Pt;
const fmt = @import("format.zig");

pub const Laser = struct {
    /// width of the burned line (mm)
    beam: f64 = 0.15,
    /// laser power while burning (% of `s_max`)
    power: f64 = 80,
    /// S value of full power (GRBL `$30`)
    s_max: f64 = 1000,
    /// burning speed (mm/min)
    feed: f64 = 3000,
};

pub const VBit = struct {
    /// included angle of the bit (degrees)
    angle: f64 = 90,
    /// deepest cut (mm); wider marks are cut narrower
    max_depth: f64 = 1.5,
    /// height for the start and the end (mm above the surface)
    safe_z: f64 = 5,
    /// height for moves between marks (mm above the surface)
    travel_z: f64 = 1,
    /// cutting speed (mm/min)
    feed: f64 = 1000,
    /// plunging speed (mm/min)
    plunge: f64 = 300,
    /// spindle speed (rpm)
    rpm: f64 = 18000,

    /// Depth that cuts a mark `w` mm wide (before the depth limit).
    pub fn depthFor(v: VBit, w: f64) f64 {
        const half = std.math.clamp(v.angle, 10, 170) * std.math.pi / 360;
        return (w / 2) / @tan(half);
    }
};

/// Speed assumed for moves between marks in the time estimate (mm/min)
const travel_speed = 5000;

pub const Estimate = struct {
    /// machining time (s), without acceleration
    seconds: f64 = 0,
    /// length burned or cut (mm)
    length: f64 = 0,
    /// marks cut narrower because of the depth limit (V-bit)
    limited: usize = 0,
    /// deepest cut (mm, V-bit)
    max_depth: f64 = 0,
};

fn num(x: f64) fmt.Fixed {
    return fmt.fixed(x, 3);
}

/// Unit vector across the path at point i (to the left of the direction).
fn normal(p: []const Pt, i: usize) [2]f64 {
    const a = p[if (i == 0) 0 else i - 1];
    const b = p[@min(i + 1, p.len - 1)];
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const l = std.math.hypot(dx, dy);
    if (l < 1e-12) return .{ 0, 0 };
    return .{ -dy / l, dx / l };
}

// ---------------------------------------------------------------------------
// SVG

pub fn writeSvg(w: *Writer, g: *const Geometry) !void {
    try w.print(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<svg xmlns="http://www.w3.org/2000/svg" width="{f}mm" height="{f}mm" viewBox="0 0 {f} {f}">
        \\<g fill="#000000" stroke="none">
        \\
    , .{ num(g.width), num(g.height), num(g.width), num(g.height) });
    for (g.dots.items) |d| {
        try w.print("<circle cx=\"{f}\" cy=\"{f}\" r=\"{f}\"/>\n", .{ num(d.x), num(d.y), num(d.r) });
    }
    // a line: its left edge forward, its right edge back
    for (0..g.pathCount()) |pi| {
        const p = g.path(pi);
        try w.writeAll("<path d=\"M");
        for (0..p.len) |i| {
            const n = normal(p, i);
            const h = p[i].w / 2;
            try w.print("{s}{f} {f}", .{ if (i == 0) "" else " L", num(p[i].x + n[0] * h), num(p[i].y + n[1] * h) });
        }
        var i = p.len;
        while (i > 0) {
            i -= 1;
            const n = normal(p, i);
            const h = p[i].w / 2;
            try w.print(" L{f} {f}", .{ num(p[i].x - n[0] * h), num(p[i].y - n[1] * h) });
        }
        try w.writeAll(" Z\"/>\n");
    }
    try w.writeAll("</g>\n</svg>\n");
}

// ---------------------------------------------------------------------------
// G-code

/// Tracks the machine position for the time estimate.
const Machine = struct {
    /// null: only the estimate
    w: ?*Writer,
    height: f64,
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0,
    est: Estimate = .{},

    fn print(m: *Machine, comptime f: []const u8, args: anytype) !void {
        if (m.w) |w| try w.print(f, args);
    }

    fn travel(m: *Machine, x: f64, y: f64) !void {
        try m.print("G0 X{f} Y{f}\n", .{ num(x), num(m.height - y) });
        m.est.seconds += std.math.hypot(x - m.x, y - m.y) / travel_speed * 60;
        m.x = x;
        m.y = y;
    }

    fn travelZ(m: *Machine, z: f64) !void {
        try m.print("G0 Z{f}\n", .{num(z)});
        m.est.seconds += @abs(z - m.z) / travel_speed * 60;
        m.z = z;
    }

    fn feedZ(m: *Machine, z: f64, feed: f64) !void {
        try m.print("G1 Z{f} F{f}\n", .{ num(z), num(feed) });
        m.est.seconds += @abs(z - m.z) / feed * 60;
        m.z = z;
    }

    fn cut(m: *Machine, x: f64, y: f64, z: ?f64, feed: f64) !void {
        const l = std.math.hypot(x - m.x, y - m.y);
        if (z) |zz| {
            try m.print("G1 X{f} Y{f} Z{f} F{f}\n", .{ num(x), num(m.height - y), num(zz), num(feed) });
            m.est.seconds += std.math.hypot(l, zz - m.z) / feed * 60;
            m.z = zz;
        } else {
            try m.print("G1 X{f} Y{f} F{f}\n", .{ num(x), num(m.height - y), num(feed) });
            m.est.seconds += l / feed * 60;
        }
        m.est.length += l;
        m.x = x;
        m.y = y;
    }
};

/// Laser G-code for GRBL in laser mode (`$32=1`: G0 moves do not burn and
/// M4 scales the power with the speed).
pub fn writeLaserGcode(w: ?*Writer, g: *const Geometry, l: Laser) !Estimate {
    const beam = @max(l.beam, 0.01);
    const s = std.math.clamp(l.power, 0, 100) / 100 * l.s_max;
    var m: Machine = .{ .w = w, .height = g.height };
    try m.print(
        \\; Halftone, laser engraving (GRBL laser mode, $32=1)
        \\; Workpiece {f} x {f} mm, origin at the bottom left corner
        \\; Beam width {f} mm, power S{f}, speed {f} mm/min
        \\G21 G90 G17
        \\M4 S0
        \\
    , .{ num(g.width), num(g.height), num(beam), num(s), num(l.feed) });
    var first = true;

    // Dots: circles from the edge inward, one beam width apart, down to
    // one that covers the middle (a circle of radius beam/4 burns a full
    // disc), so no unburned hole is left in the middle of a dot
    for (g.dots.items) |d| {
        var rr = @max(d.r - beam / 2, beam / 4);
        while (true) {
            try m.travel(d.x + rr, d.y);
            try m.print("G2 X{f} Y{f} I{f} J0{s}", .{ num(d.x + rr), num(g.height - d.y), num(-rr), if (first) "" else "\n" });
            if (first) {
                try m.print(" S{f} F{f}\n", .{ num(s), num(l.feed) });
                first = false;
            }
            const circ = 2 * std.math.pi * rr;
            m.est.seconds += circ / l.feed * 60;
            m.est.length += circ;
            // the inner edge of this circle reached the middle
            if (rr - beam / 2 <= 1e-9) break;
            rr = @max(rr - beam, beam / 4);
        }
    }

    // Lines: passes at offsets 0, +-beam, +-2 beam, ...; a pass burns where
    // the line is at least that wide
    for (0..g.pathCount()) |pi| {
        const p = g.path(pi);
        var w_max: f64 = 0;
        for (p) |q| w_max = @max(w_max, q.w);
        const side: usize = @intFromFloat(@floor(w_max / 2 / beam + 1e-9));
        var k: usize = 0;
        while (k < 2 * side + 1) : (k += 1) {
            // order 0, +1, -1, +2, -2, ...: each pass starts near the last one's end
            const step: f64 = @floatFromInt((k + 1) / 2);
            const o = if (k % 2 == 1) step * beam else -step * beam;
            try laserPass(&m, p, o, beam, k % 2 == 1, s, l.feed, &first);
        }
    }
    try m.print("M5\nG0 X0 Y0\nM2\n", .{});
    return m.est;
}

/// One pass along a path at offset `o` across it, burning only where the
/// path is at least 2|o| wide. At the ends of the path the pass goes on as
/// far as a round end of the line reaches, so the line burns with round ends
/// like the halftone shows it.
fn laserPass(m: *Machine, p: []const Pt, o: f64, beam: f64, backward: bool, s: f64, feed: f64, first: *bool) !void {
    const need = 2 * @abs(o) - 1e-9;
    var burning = false;
    var k: usize = 0;
    while (k < p.len) : (k += 1) {
        const i = if (backward) p.len - 1 - k else k;
        const n = normal(p, i);
        const x = p[i].x + n[0] * o;
        const y = p[i].y + n[1] * o;
        const on = p[i].w >= need;
        if (k == 0 and on) {
            // start before the end of the path, on its round end
            const e = roundEnd(p, i, o, beam);
            if (e[0] != 0 or e[1] != 0) {
                try m.travel(x + e[0], y + e[1]);
                burning = true;
            }
        }
        if (k > 0) {
            const j = if (backward) i + 1 else i - 1;
            const prev_on = p[j].w >= need;
            if (on != prev_on) {
                // where the width crosses 2|o| on this segment
                const t = (need - p[j].w) / (p[i].w - p[j].w);
                const nj = normal(p, j);
                const cx = (p[j].x + nj[0] * o) + t * (x - (p[j].x + nj[0] * o));
                const cy = (p[j].y + nj[1] * o) + t * (y - (p[j].y + nj[1] * o));
                if (on) {
                    try m.travel(cx, cy);
                    burning = true;
                } else {
                    try burnTo(m, cx, cy, s, feed, first);
                    burning = false;
                }
            }
        }
        if (on) {
            if (burning) {
                try burnTo(m, x, y, s, feed, first);
            } else {
                try m.travel(x, y);
                burning = true;
            }
            if (k == p.len - 1) {
                // and go on over the round end at the other end
                const e = roundEnd(p, i, o, beam);
                if (e[0] != 0 or e[1] != 0) try burnTo(m, x + e[0], y + e[1], s, feed, first);
            }
        }
    }
}

/// How far a pass at offset `o` goes on past the end point `i` (first or
/// last) of a path, outward: to the round end of the line (radius w/2), less
/// the beam's own half width.
fn roundEnd(p: []const Pt, i: usize, o: f64, beam: f64) [2]f64 {
    if (p.len < 2) return .{ 0, 0 };
    const r = p[i].w / 2;
    const len = @sqrt(@max(0, r * r - o * o)) - beam / 2;
    if (len <= 1e-9) return .{ 0, 0 };
    // outward along the path's last segment
    const j = if (i == 0) 1 else i - 1;
    const dx = p[i].x - p[j].x;
    const dy = p[i].y - p[j].y;
    const l = std.math.hypot(dx, dy);
    if (l < 1e-12) return .{ 0, 0 };
    return .{ dx / l * len, dy / l * len };
}

fn burnTo(m: *Machine, x: f64, y: f64, s: f64, feed: f64, first: *bool) !void {
    if (first.*) {
        try m.print("G1 X{f} Y{f} S{f} F{f}\n", .{ num(x), num(m.height - y), num(s), num(feed) });
        m.est.seconds += std.math.hypot(x - m.x, y - m.y) / feed * 60;
        m.est.length += std.math.hypot(x - m.x, y - m.y);
        m.x = x;
        m.y = y;
        first.* = false;
    } else {
        try m.cut(x, y, null, feed);
    }
}

/// V-bit G-code: plunges for dots, grooves for lines.
pub fn writeVBitGcode(w: ?*Writer, g: *const Geometry, v: VBit) !Estimate {
    var m: Machine = .{ .w = w, .height = g.height, .z = v.safe_z };
    try m.print(
        \\; Halftone, V-bit engraving
        \\; Workpiece {f} x {f} mm, origin at the bottom left corner, Z = 0 on the surface
        \\; Bit angle {f} degrees, deepest cut {f} mm
        \\G21 G90 G17
        \\
    , .{ num(g.width), num(g.height), num(v.angle), num(v.max_depth) });
    try m.travelZ(v.safe_z);
    try m.print("M3 S{f}\nG4 P3\n", .{num(v.rpm)});
    m.est.seconds += 3;

    for (g.dots.items) |d| {
        const z = -depth(v, 2 * d.r, &m.est);
        try m.travel(d.x, d.y);
        try m.feedZ(z, v.plunge);
        try m.travelZ(v.travel_z);
    }
    for (0..g.pathCount()) |pi| {
        const p = g.path(pi);
        try m.travel(p[0].x, p[0].y);
        try m.feedZ(-depth(v, p[0].w, &m.est), v.plunge);
        for (p[1..]) |q| try m.cut(q.x, q.y, -depth(v, q.w, &m.est), v.feed);
        try m.travelZ(v.travel_z);
    }
    try m.travelZ(v.safe_z);
    try m.print("M5\nG0 X0 Y0\nM2\n", .{});
    return m.est;
}

/// Depth for a mark w mm wide, within the limit; counts limited marks.
fn depth(v: VBit, w: f64, est: *Estimate) f64 {
    var d = v.depthFor(w);
    if (d > v.max_depth) {
        d = v.max_depth;
        est.limited += 1;
    }
    est.max_depth = @max(est.max_depth, d);
    return d;
}

/// Estimates without writing a file.
pub fn estimateLaser(g: *const Geometry, l: Laser) Estimate {
    return writeLaserGcode(null, g, l) catch .{};
}

pub fn estimateVBit(g: *const Geometry, v: VBit) Estimate {
    return writeVBitGcode(null, g, v) catch .{};
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

fn testGeometry(gpa: std.mem.Allocator) !Geometry {
    var g: Geometry = .{ .width = 20, .height = 10 };
    try g.dots.append(gpa, .{ .x = 5, .y = 2, .r = 0.5 });
    try g.pts.appendSlice(gpa, &.{ .{ .x = 2, .y = 6, .w = 0.2 }, .{ .x = 12, .y = 6, .w = 0.2 }, .{ .x = 18, .y = 6, .w = 0.7 } });
    try g.ends.append(gpa, 3);
    return g;
}

test "SVG: shapes at actual size" {
    const gpa = testing.allocator;
    var g = try testGeometry(gpa);
    defer g.deinit(gpa);
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeSvg(&out.writer, &g);
    const s = out.written();
    try testing.expect(std.mem.indexOf(u8, s, "width=\"20.000mm\" height=\"10.000mm\" viewBox=\"0 0 20.000 10.000\"") != null);
    try testing.expect(std.mem.indexOf(u8, s, "<circle cx=\"5.000\" cy=\"2.000\" r=\"0.500\"/>") != null);
    // one edge forward (y + w/2), the other one back
    try testing.expect(std.mem.indexOf(u8, s, "<path d=\"M2.000 6.100 L12.000 6.100 L18.000 6.350 L18.000 5.650 L12.000 5.900 L2.000 5.900 Z\"/>") != null);
}

test "laser: concentric circles for a dot, passes for a line" {
    const gpa = testing.allocator;
    var g = try testGeometry(gpa);
    defer g.deinit(gpa);
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    const l: Laser = .{ .beam = 0.2, .power = 50, .s_max = 1000, .feed = 600 };
    const est = try writeLaserGcode(&out.writer, &g, l);
    try testing.expectEqual(est, estimateLaser(&g, l));
    const s = out.written();
    // dot r 0.5: circles of radius 0.4 and 0.2 (Y is flipped: 10 - 2 = 8)
    try testing.expect(std.mem.indexOf(u8, s, "G0 X5.400 Y8.000\nG2 X5.400 Y8.000 I-0.400 J0 S500.000 F600.000\n") != null);
    try testing.expect(std.mem.indexOf(u8, s, "G0 X5.200 Y8.000\nG2 X5.200 Y8.000 I-0.200 J0\n") != null);
    // the circle of radius 0.2 leaves a hole of 0.1: one more circle (beam/4) burns the middle
    try testing.expect(std.mem.indexOf(u8, s, "G0 X5.050 Y8.000\nG2 X5.050 Y8.000 I-0.050 J0\n") != null);
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, s, "G2 "));
    // line up to 0.7 wide: center pass all along, side passes (+-0.2) where w >= 0.4;
    // at the wide end (x 18, w 0.7) the passes go on over the round end, to
    // sqrt(0.35^2 - o^2) less half the beam: 0.25 in the middle, 0.187 at +-0.2
    // (at the narrow start, w 0.2, the beam's own round end is enough)
    try testing.expect(std.mem.indexOf(u8, s, "G0 X2.000 Y4.000\nG1 X12.000 Y4.000 F600.000\nG1 X18.000 Y4.000 F600.000\nG1 X18.250 Y4.000 F600.000\n") != null);
    // w reaches 0.4 at x = 12 + 6 * 0.2 / 0.5 = 14.4; pass +0.2 (y 6.2 -> Y 3.8) runs backward,
    // pass -0.2 (y 5.8 -> Y 4.2) forward
    try testing.expect(std.mem.indexOf(u8, s, "G0 X18.187 Y3.800\nG1 X18.000 Y3.800 F600.000\nG1 X14.400 Y3.800 F600.000\n") != null);
    try testing.expect(std.mem.indexOf(u8, s, "G0 X14.400 Y4.200\nG1 X18.000 Y4.200 F600.000\nG1 X18.187 Y4.200 F600.000\n") != null);
    try testing.expect(std.mem.endsWith(u8, s, "M5\nG0 X0 Y0\nM2\n"));
    const side_end = @sqrt(0.35 * 0.35 - 0.2 * 0.2) - 0.1;
    try testing.expectApproxEqAbs(@as(f64, 2 * std.math.pi * 0.65 + 16 + 2 * 3.6 + 0.25 + 2 * side_end), est.length, 1e-6);
}

test "V-bit: depth follows the width" {
    const gpa = testing.allocator;
    var g = try testGeometry(gpa);
    defer g.deinit(gpa);
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    const v: VBit = .{ .angle = 90, .max_depth = 0.3, .travel_z = 1, .safe_z = 5, .feed = 800, .plunge = 200 };
    const est = try writeVBitGcode(&out.writer, &g, v);
    try testing.expectEqual(est, estimateVBit(&g, v));
    const s = out.written();
    // 90 degrees: depth = half the width. Dot 1.0 wide -> 0.5, limited to 0.3
    try testing.expect(std.mem.indexOf(u8, s, "G0 X5.000 Y8.000\nG1 Z-0.300 F200.000\nG0 Z1.000\n") != null);
    try testing.expect(std.mem.indexOf(u8, s, "G0 X2.000 Y4.000\nG1 Z-0.100 F200.000\nG1 X12.000 Y4.000 Z-0.100 F800.000\nG1 X18.000 Y4.000 Z-0.300 F800.000\n") != null);
    try testing.expectEqual(@as(usize, 2), est.limited);
    try testing.expectApproxEqAbs(@as(f64, 0.3), est.max_depth, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1.0 / @tan(std.math.pi / 6.0) / 2.0), (VBit{ .angle = 60 }).depthFor(1), 1e-12);
}
