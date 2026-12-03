//! The picture the user chooses: decoded to RGBA, then resampled for the
//! gray tones and for the Picture view.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

// src/image.c
extern fn ht_image_decode(data: [*]const u8, len: usize, w: *c_int, h: *c_int) ?[*]u8;
extern fn ht_image_free(p: ?*anyopaque) void;
extern fn ht_image_error() ?[*:0]const u8;

/// Largest picture file read
const max_file_size = 200 * 1024 * 1024;

pub const Picture = struct {
    w: usize,
    h: usize,
    /// 4 bytes per pixel, row by row
    rgba: []u8,

    pub fn deinit(p: *Picture, gpa: Allocator) void {
        gpa.free(p.rgba);
        p.* = undefined;
    }

    /// Height / width
    pub fn aspect(p: *const Picture) f64 {
        if (p.w == 0) return 1;
        return @as(f64, @floatFromInt(p.h)) / @as(f64, @floatFromInt(p.w));
    }

    /// Decodes a picture file (PNG, JPEG, BMP, GIF, ...).
    pub fn decode(gpa: Allocator, data: []const u8) !Picture {
        var w: c_int = 0;
        var h: c_int = 0;
        const px = ht_image_decode(data.ptr, data.len, &w, &h) orelse return error.CannotDecode;
        defer ht_image_free(px);
        const n: usize = @intCast(w * h * 4);
        return .{ .w = @intCast(w), .h = @intCast(h), .rgba = try gpa.dupe(u8, px[0..n]) };
    }

    pub fn load(gpa: Allocator, io: Io, path: []const u8) !Picture {
        const data = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_file_size));
        defer gpa.free(data);
        return decode(gpa, data);
    }

    /// RGB of pixel (x, y) composited over white: transparent parts are
    /// plain wood, not engraved. Outside the picture it is white too.
    inline fn rgbAt(p: *const Picture, x: i64, y: i64) [3]f32 {
        if (x < 0 or y < 0 or x >= p.w or y >= p.h) return .{ 255, 255, 255 };
        const i = 4 * (@as(usize, @intCast(y)) * p.w + @as(usize, @intCast(x)));
        const a: f32 = @as(f32, @floatFromInt(p.rgba[i + 3])) / 255;
        return .{
            @as(f32, @floatFromInt(p.rgba[i])) * a + 255 * (1 - a),
            @as(f32, @floatFromInt(p.rgba[i + 1])) * a + 255 * (1 - a),
            @as(f32, @floatFromInt(p.rgba[i + 2])) * a + 255 * (1 - a),
        };
    }

    /// Resamples the whole picture to w x h pixels (RGB 0..255). `out` has 3
    /// floats per pixel.
    pub fn resample(p: *const Picture, out: []f32, w: usize, h: usize) void {
        p.resampleRect(out, w, h, 0, 0, @floatFromInt(p.w), @floatFromInt(p.h));
    }

    /// Resamples the part (x0, y0) .. (x1, y1) of the picture (in picture
    /// pixels; may reach outside it, which is white) to w x h pixels:
    /// averaging when it shrinks, bilinear when it grows.
    pub fn resampleRect(p: *const Picture, out: []f32, w: usize, h: usize, x0: f64, y0: f64, x1: f64, y1: f64) void {
        const fw: f64 = @floatFromInt(w);
        const fh: f64 = @floatFromInt(h);
        const sx = (x1 - x0) / fw;
        const sy = (y1 - y0) / fh;
        for (0..h) |ty| {
            const fy0 = y0 + @as(f64, @floatFromInt(ty)) * sy;
            const fy1 = fy0 + sy;
            for (0..w) |tx| {
                const fx0 = x0 + @as(f64, @floatFromInt(tx)) * sx;
                const fx1 = fx0 + sx;
                var c: [3]f32 = undefined;
                if (sx >= 1 and sy >= 1) {
                    // box: average the source pixels the target pixel covers
                    const bx0: i64 = @intFromFloat(@floor(fx0));
                    const by0: i64 = @intFromFloat(@floor(fy0));
                    const bx1: i64 = @max(bx0 + 1, @as(i64, @intFromFloat(@floor(fx1))));
                    const by1: i64 = @max(by0 + 1, @as(i64, @intFromFloat(@floor(fy1))));
                    var acc: [3]f32 = .{ 0, 0, 0 };
                    var y = by0;
                    while (y < by1) : (y += 1) {
                        var x = bx0;
                        while (x < bx1) : (x += 1) {
                            const v = p.rgbAt(x, y);
                            acc[0] += v[0];
                            acc[1] += v[1];
                            acc[2] += v[2];
                        }
                    }
                    const n: f32 = @floatFromInt((by1 - by0) * (bx1 - bx0));
                    c = .{ acc[0] / n, acc[1] / n, acc[2] / n };
                } else {
                    c = p.bilinear((fx0 + fx1) / 2, (fy0 + fy1) / 2);
                }
                const o = 3 * (ty * w + tx);
                out[o] = c[0];
                out[o + 1] = c[1];
                out[o + 2] = c[2];
            }
        }
    }

    /// RGB at (x, y) in picture pixels (pixel centers at +0.5), interpolated;
    /// white outside the picture.
    pub fn bilinear(p: *const Picture, x: f64, y: f64) [3]f32 {
        const fw: f64 = @floatFromInt(p.w);
        const fh: f64 = @floatFromInt(p.h);
        if (x < 0 or y < 0 or x > fw or y > fh) return .{ 255, 255, 255 };
        const cx = std.math.clamp(x - 0.5, 0, fw - 1);
        const cy = std.math.clamp(y - 0.5, 0, fh - 1);
        const ix: i64 = @intFromFloat(cx);
        const iy: i64 = @intFromFloat(cy);
        const ax: f32 = @floatCast(cx - @as(f64, @floatFromInt(ix)));
        const ay: f32 = @floatCast(cy - @as(f64, @floatFromInt(iy)));
        const nx = @min(ix + 1, @as(i64, @intCast(p.w)) - 1);
        const ny = @min(iy + 1, @as(i64, @intCast(p.h)) - 1);
        const a = p.rgbAt(ix, iy);
        const b = p.rgbAt(nx, iy);
        const cc = p.rgbAt(ix, ny);
        const d = p.rgbAt(nx, ny);
        var c: [3]f32 = undefined;
        for (0..3) |k| c[k] = (a[k] * (1 - ax) + b[k] * ax) * (1 - ay) + (cc[k] * (1 - ax) + d[k] * ax) * ay;
        return c;
    }

    /// Brightness 0..1 of the part (x0, y0) .. (x1, y1) of the picture
    /// (picture pixels) resampled to cols x rows; white outside the picture.
    pub fn luminanceRect(p: *const Picture, gpa: Allocator, cols: usize, rows: usize, x0: f64, y0: f64, x1: f64, y1: f64) ![]f32 {
        const rgb = try gpa.alloc(f32, 3 * cols * rows);
        defer gpa.free(rgb);
        p.resampleRect(rgb, cols, rows, x0, y0, x1, y1);
        const lum = try gpa.alloc(f32, cols * rows);
        for (lum, 0..) |*l, i| l.* = (0.2126 * rgb[3 * i] + 0.7152 * rgb[3 * i + 1] + 0.0722 * rgb[3 * i + 2]) / 255;
        return lum;
    }

};
