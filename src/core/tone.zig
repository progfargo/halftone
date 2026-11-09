//! Step 1: the picture as gray tones. The picture's brightness is resampled
//! onto the workpiece (millimeters) and adjusted with brightness, contrast and
//! gamma. The pattern step reads this grid.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Tone = struct {
    /// -1..1, added to the brightness
    brightness: f64 = 0,
    /// -1..1; 0 keeps the picture, > 0 stretches tones away from middle gray
    contrast: f64 = 0,
    /// > 1 darkens the middle tones, < 1 lightens them
    gamma: f64 = 1,
    /// swap light and dark
    invert: bool = false,

    /// Brightness 0..1 (picture luminance) -> adjusted brightness 0..1
    pub fn apply(t: Tone, v: f64) f64 {
        var x = v;
        if (t.invert) x = 1 - x;
        x += t.brightness;
        const c = std.math.clamp(t.contrast, -0.99, 0.99);
        const k = (1 + c) / (1 - c);
        x = (x - 0.5) * k + 0.5;
        x = std.math.clamp(x, 0, 1);
        const g = if (t.gamma > 0.01) t.gamma else 0.01;
        return std.math.pow(f64, x, g);
    }
};

/// Gray tones laid over the workpiece: `cols` x `rows` cells covering
/// `width` x `height` mm, origin at the top left, y down. 1 = white (left
/// as it is), 0 = black (engraved the most).
pub const Gray = struct {
    cols: usize,
    rows: usize,
    width: f64,
    height: f64,
    px: []f32,

    pub fn deinit(g: *Gray, gpa: Allocator) void {
        gpa.free(g.px);
        g.* = undefined;
    }

    /// Builds the grid from luminance values (0..1) of the same size.
    pub fn fromLuminance(gpa: Allocator, lum: []const f32, cols: usize, rows: usize, width: f64, height: f64, tone: Tone) !Gray {
        std.debug.assert(lum.len == cols * rows);
        const px = try gpa.alloc(f32, lum.len);
        for (px, lum) |*o, l| o.* = @floatCast(tone.apply(l));
        return .{ .cols = cols, .rows = rows, .width = width, .height = height, .px = px };
    }

    /// Brightness at (x, y) mm, interpolated between cell centers. Outside
    /// the workpiece it is white.
    pub fn sample(g: *const Gray, x: f64, y: f64) f64 {
        if (x < 0 or y < 0 or x > g.width or y > g.height) return 1;
        const fc: f64 = @floatFromInt(g.cols);
        const fr: f64 = @floatFromInt(g.rows);
        const gx = std.math.clamp(x / g.width * fc - 0.5, 0, fc - 1);
        const gy = std.math.clamp(y / g.height * fr - 0.5, 0, fr - 1);
        const x0: usize = @intFromFloat(gx);
        const y0: usize = @intFromFloat(gy);
        const x1 = @min(x0 + 1, g.cols - 1);
        const y1 = @min(y0 + 1, g.rows - 1);
        const ax = gx - @as(f64, @floatFromInt(x0));
        const ay = gy - @as(f64, @floatFromInt(y0));
        const a: f64 = g.px[y0 * g.cols + x0];
        const b: f64 = g.px[y0 * g.cols + x1];
        const c: f64 = g.px[y1 * g.cols + x0];
        const d: f64 = g.px[y1 * g.cols + x1];
        return (a * (1 - ax) + b * ax) * (1 - ay) + (c * (1 - ax) + d * ax) * ay;
    }

    /// Darkness 0..1 at (x, y): how much is engraved there.
    pub fn darkness(g: *const Gray, x: f64, y: f64) f64 {
        return 1 - g.sample(x, y);
    }
};

/// Grid size for a workpiece: about `cell` mm per cell, at most `max_cells`
/// on the long side.
pub fn gridSize(width: f64, height: f64, cell: f64, max_cells: usize) [2]usize {
    const long = @max(width, height);
    const c = @max(cell, long / @as(f64, @floatFromInt(max_cells)));
    return .{
        @intFromFloat(@max(1, @round(width / c))),
        @intFromFloat(@max(1, @round(height / c))),
    };
}

test "tone keeps the picture by default" {
    const t: Tone = .{};
    try std.testing.expectApproxEqAbs(@as(f64, 0.3), t.apply(0.3), 1e-12);
}

test "tone adjustments" {
    try std.testing.expectApproxEqAbs(@as(f64, 0.7), (Tone{ .invert = true }).apply(0.3), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), (Tone{ .brightness = 0.2 }).apply(0.3), 1e-12);
    // contrast 0.5 -> slope 3 around middle gray
    try std.testing.expectApproxEqAbs(@as(f64, 0.2), (Tone{ .contrast = 0.5 }).apply(0.4), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), (Tone{ .gamma = 2 }).apply(0.5), 1e-12);
    try std.testing.expectEqual(@as(f64, 1), (Tone{ .brightness = 1 }).apply(0.5));
}

test "gray sampling" {
    const gpa = std.testing.allocator;
    const lum = [_]f32{ 0, 1, 0, 1 };
    var g = try Gray.fromLuminance(gpa, &lum, 2, 2, 20, 20, .{});
    defer g.deinit(gpa);
    try std.testing.expectApproxEqAbs(@as(f64, 0), g.sample(5, 5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1), g.sample(15, 5), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), g.sample(10, 10), 1e-6);
    try std.testing.expectEqual(@as(f64, 1), g.sample(-1, 5));
    try std.testing.expectEqual([2]usize{ 400, 200 }, gridSize(100, 50, 0.25, 2000));
    try std.testing.expectEqual([2]usize{ 2000, 1000 }, gridSize(1000, 500, 0.25, 2000));
}
