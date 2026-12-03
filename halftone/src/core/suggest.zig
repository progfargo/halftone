//! Suggested settings: the ones that carry the chosen part of the picture
//! into the selected halftone as well as possible.
//!
//! - Gray tones: the darkest and lightest tones (1st and 99th percentile)
//!   are spread to black and white (contrast and brightness), then gamma
//!   brings the middle tone (median) to a little lighter than middle gray:
//!   engraved plywood looks darker than the same coverage on paper.
//! - Pattern: about 100 dots or lines across the short side of the
//!   workpiece; the largest mark per pattern; circles and spiral centered on
//!   the part of the picture with the most detail (edges).

const std = @import("std");
const pattern = @import("pattern.zig");
const Tone = @import("tone.zig").Tone;
const roundHalfUp = @import("format.zig").roundHalfUp;

/// Middle tone the gamma aims for (0 black, 1 white)
pub const target_median = 0.55;

pub const Analysis = struct {
    /// tones of the picture part (after invert), 0..1
    low: f64,
    high: f64,
    median: f64,
};

pub const Suggestion = struct {
    tone: Tone,
    params: pattern.Params,
    analysis: Analysis,
};

/// Percentiles of the luminance (after invert).
pub fn analyze(lum: []const f32, invert: bool) Analysis {
    var hist: [256]usize = @splat(0);
    for (lum) |l| {
        const v = if (invert) 1 - l else l;
        hist[@intFromFloat(std.math.clamp(@round(v * 255), 0, 255))] += 1;
    }
    return .{
        .low = percentile(&hist, lum.len, 0.01),
        .high = percentile(&hist, lum.len, 0.99),
        .median = percentile(&hist, lum.len, 0.5),
    };
}

fn percentile(hist: *const [256]usize, n: usize, q: f64) f64 {
    if (n == 0) return 0.5;
    const want: usize = @intFromFloat(@floor(q * @as(f64, @floatFromInt(n - 1))));
    var acc: usize = 0;
    for (hist, 0..) |h, i| {
        acc += h;
        if (acc > want) return @as(f64, @floatFromInt(i)) / 255;
    }
    return 1;
}

/// Brightness, contrast and gamma that spread the tones of `a`.
pub fn suggestTone(a: Analysis, invert: bool) Tone {
    const span = @max(a.high - a.low, 1.0 / 3.0); // at most 3x contrast
    const k = 1 / span;
    const contrast = (k - 1) / (k + 1);
    const brightness = 0.5 - (a.low + a.high) / 2;
    const t: Tone = .{ .brightness = round2(brightness), .contrast = round2(contrast), .invert = invert };
    // gamma: the median after the levels goes to the target
    var m = t;
    m.gamma = 1;
    const mid = std.math.clamp(m.apply(if (invert) 1 - a.median else a.median), 0.02, 0.98);
    const gamma = std.math.clamp(@log(target_median) / @log(mid), 0.4, 2.5);
    var out = t;
    out.gamma = round2(gamma);
    return out;
}

fn round2(x: f64) f64 {
    return roundHalfUp(x * 100) / 100;
}

/// Pitch for a W x H mm workpiece: about 100 marks across the short side,
/// in half millimeters, 1 to 5 mm.
pub fn suggestPitch(W: f64, H: f64) f64 {
    return std.math.clamp(roundHalfUp(@min(W, H) / 100 * 2) / 2, 1, 5);
}

/// The middle of the picture's detail: the centroid of the edges, in mm
/// from the middle of the workpiece (y up), rounded to whole mm.
pub fn detailCenter(lum: []const f32, cols: usize, rows: usize, W: f64, H: f64) [2]f64 {
    var sx: f64 = 0;
    var sy: f64 = 0;
    var sw: f64 = 0;
    if (cols >= 3 and rows >= 3) {
        // every cell in a grid of at most 200 x 200
        const step = @max(1, @max(cols, rows) / 200);
        var y: usize = 1;
        while (y + 1 < rows) : (y += step) {
            var x: usize = 1;
            while (x + 1 < cols) : (x += step) {
                const gx = lum[y * cols + x + 1] - lum[y * cols + x - 1];
                const gy = lum[(y + 1) * cols + x] - lum[(y - 1) * cols + x];
                const w: f64 = @sqrt(gx * gx + gy * gy);
                sx += w * @as(f64, @floatFromInt(x));
                sy += w * @as(f64, @floatFromInt(y));
                sw += w;
            }
        }
    }
    if (sw < 1e-9) return .{ 0, 0 };
    const x = (sx / sw + 0.5) / @as(f64, @floatFromInt(cols)) * W;
    const y = (sy / sw + 0.5) / @as(f64, @floatFromInt(rows)) * H;
    return .{ roundHalfUp(x - W / 2), roundHalfUp(H / 2 - y) };
}

/// Settings for the chosen part of the picture (`lum`: its luminance on the
/// gray grid, before the tone settings) and the selected pattern. Settings
/// the pattern does not use keep their current values; so does `min_size`
/// unless it is below `beam` (the laser cannot make smaller marks).
pub fn suggest(lum: []const f32, cols: usize, rows: usize, W: f64, H: f64, current: pattern.Params, invert: bool, beam: f64) Suggestion {
    const a = analyze(lum, invert);
    var p = current;
    p.pitch = suggestPitch(W, H);
    switch (p.kind) {
        // dots: touching at full black, the dark areas nearly closed
        .dots => {
            p.fill = 1.05;
            p.angle = 45;
        },
        .lines => {
            p.fill = 0.9;
            p.angle = 45;
        },
        .wavy => {
            p.fill = 0.9;
            p.angle = 0;
            p.wave_amp = roundHalfUp(p.pitch * 0.6 * 10) / 10;
            p.wave_len = roundHalfUp(p.pitch * 6);
        },
        // crosshatch: all layers together nearly close the dark areas
        .hatch => {
            p.fill = 0.9;
            p.angle = 45;
        },
        // squiggle: horizontal lines, two waves per pitch at black
        .squiggle => {
            p.angle = 0;
            p.squiggle_wave = roundHalfUp(p.pitch / 2 * 10) / 10;
            p.squiggle_width = @max(p.squiggle_width, beam);
        },
        // maze: walls nearly closing the corridors where it is black
        .maze => p.fill = 0.9,
        .rings, .spiral => {
            p.fill = 0.9;
            const c = detailCenter(lum, cols, rows, W, H);
            p.cx = c[0];
            p.cy = c[1];
        },
    }
    p.min_size = @max(p.min_size, beam);
    return .{ .tone = suggestTone(a, invert), .params = p, .analysis = a };
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

test "levels spread the tones to black and white" {
    var lum: [1000]f32 = undefined;
    for (&lum, 0..) |*l, i| l.* = 0.3 + 0.4 * @as(f32, @floatFromInt(i)) / 999;
    const a = analyze(&lum, false);
    try testing.expectApproxEqAbs(@as(f64, 0.3), a.low, 0.01);
    try testing.expectApproxEqAbs(@as(f64, 0.7), a.high, 0.01);
    const t = suggestTone(a, false);
    var lv = t;
    lv.gamma = 1;
    try testing.expectApproxEqAbs(@as(f64, 0), lv.apply(a.low), 0.02);
    try testing.expectApproxEqAbs(@as(f64, 1), lv.apply(a.high), 0.02);
    // the median lands on the target
    try testing.expectApproxEqAbs(@as(f64, target_median), t.apply(a.median), 0.03);
}

test "a full range picture keeps its levels" {
    var lum: [256]f32 = undefined;
    for (&lum, 0..) |*l, i| l.* = @as(f32, @floatFromInt(i)) / 255;
    const t = suggestTone(analyze(&lum, false), false);
    try testing.expectApproxEqAbs(@as(f64, 0), t.contrast, 0.02);
    try testing.expectApproxEqAbs(@as(f64, 0), t.brightness, 0.02);
}

test "invert is taken into account" {
    var lum: [100]f32 = undefined;
    for (&lum, 0..) |*l, i| l.* = 0.8 + 0.2 * @as(f32, @floatFromInt(i)) / 99; // light picture
    const a = analyze(&lum, true); // engraved inverted: dark tones 0 .. 0.2
    try testing.expect(a.high < 0.25);
    const t = suggestTone(a, true);
    try testing.expect(t.invert and t.contrast > 0.4);
}

test "pitch follows the workpiece" {
    try testing.expectEqual(@as(f64, 2), suggestPitch(200, 250));
    try testing.expectEqual(@as(f64, 1), suggestPitch(60, 80));
    try testing.expectEqual(@as(f64, 5), suggestPitch(1000, 1000));
    try testing.expectEqual(@as(f64, 3.5), suggestPitch(350, 500));
}

test "detail center finds the busy part" {
    // white, with a checkerboard patch in the upper right quarter
    const cols = 40;
    const rows = 40;
    var lum: [cols * rows]f32 = @splat(1);
    for (25..35) |y| for (5..15) |x| {
        lum[y * cols + x] = 1;
    };
    for (5..15) |y| for (25..35) |x| {
        lum[y * cols + x] = if ((x + y) % 2 == 0) 0 else 1;
    };
    const c = detailCenter(&lum, cols, rows, 100, 100);
    // patch middle: x 30/40, y 10/40 of 100 mm -> (75, 25) -> (+25, +25) from the middle
    try testing.expectApproxEqAbs(@as(f64, 25), c[0], 2);
    try testing.expectApproxEqAbs(@as(f64, 25), c[1], 2);
}

test "suggestion per pattern" {
    var lum: [100]f32 = undefined;
    for (&lum, 0..) |*l, i| l.* = @as(f32, @floatFromInt(i)) / 99;
    const s = suggest(&lum, 10, 10, 200, 250, .{ .kind = .wavy, .min_size = 0.1 }, false, 0.15);
    try testing.expectEqual(@as(f64, 2), s.params.pitch);
    try testing.expectEqual(@as(f64, 1.2), s.params.wave_amp);
    try testing.expectEqual(@as(f64, 12), s.params.wave_len);
    try testing.expectEqual(@as(f64, 0.15), s.params.min_size);
}
