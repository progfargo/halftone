//! The drawings: the picture, its gray tones, and the halftone as it will
//! look engraved into plywood. All three show the workpiece at the same
//! place and scale, so switching between them compares them directly.

const std = @import("std");
const Allocator = std.mem.Allocator;
const lv = @import("lvgl");
const core = @import("core");
const Gray = core.tone.Gray;
const Geometry = core.pattern.Geometry;
const cv = @import("canvas.zig");
const st = @import("style.zig");
const Picture = @import("picture.zig").Picture;

/// Background around the workpiece
pub const stage_rgb = 0x2B2722;
/// Plywood and the engraved marks (burned or cut)
pub const wood_rgb = 0xE9CFA4;
pub const mark_rgb = 0x3A2414;

/// Where the drawing is: a point (x, y) mm of the workpiece (origin top
/// left, y down) is at pixel (ox + x * sc, oy + y * sc).
pub const View = struct {
    sc: f64,
    ox: f64,
    oy: f64,

    pub fn X(v: View, x: f64) f64 {
        return v.ox + x * v.sc;
    }

    pub fn Y(v: View, y: f64) f64 {
        return v.oy + y * v.sc;
    }
};

/// The picture over the workpiece: its size and the place of its center
/// relative to the middle of the workpiece (mm, y up).
pub const Placement = struct {
    iw: f64,
    ih: f64,
    ix: f64,
    iy: f64,

    /// Top left corner of the picture in workpiece coordinates
    pub fn left(p: Placement, W: f64) f64 {
        return W / 2 + p.ix - p.iw / 2;
    }

    pub fn top(p: Placement, H: f64) f64 {
        return H / 2 - p.iy - p.ih / 2;
    }
};

/// The view the last drawing used (dragging keeps it)
pub var last_view: ?View = null;

/// Fits the area (x0, y0) .. (x1, y1) mm into the canvas with a margin and
/// room for the scale bar below.
pub fn fitArea(c: *const cv.Canvas, x0: f64, y0: f64, x1: f64, y1: f64) View {
    const m: f64 = @floatFromInt(st.dp(24));
    const bar: f64 = @floatFromInt(st.dp(18));
    const cw: f64 = @floatFromInt(c.w);
    const ch: f64 = @floatFromInt(c.h);
    const sc = @max(1e-3, @min((cw - 2 * m) / (x1 - x0), (ch - 2 * m - bar) / (y1 - y0)));
    return .{
        .sc = sc,
        .ox = @round((cw - (x1 - x0) * sc) / 2 - x0 * sc),
        .oy = @round((ch - bar - (y1 - y0) * sc) / 2 - y0 * sc),
    };
}

/// The view of the Gray tones and Halftone pages: the workpiece only.
pub fn workpieceView(c: *const cv.Canvas, W: f64, H: f64) View {
    return fitArea(c, 0, 0, W, H);
}

/// The view of the Picture page: the workpiece with room around it, so the
/// picture can be moved beyond its edges. It does not depend on where the
/// picture is, so the window stays put while the picture moves.
pub fn pictureView(c: *const cv.Canvas, W: f64, H: f64) View {
    const m = 0.3 * @max(W, H);
    return fitArea(c, -m, -m, W + m, H + m);
}

/// Pixel (x, y) of the canvas, if it is inside it.
inline fn at(px: []u32, stride: usize, c: *const cv.Canvas, x: i64, y: i64) ?*u32 {
    if (x < 0 or y < 0 or x >= c.w or y >= c.h) return null;
    return &px[@as(usize, @intCast(y)) * stride + @as(usize, @intCast(x))];
}

/// The picture resampled once to the size it is drawn at (like a texture),
/// so dragging it only copies pixels to a new place. It covers the part of
/// the picture within one canvas size around the canvas: any drag the mouse
/// can make inside the window stays inside it.
const PictureCache = struct {
    px: std.ArrayList(u32) = .empty,
    /// the cached part, in pixels of the scaled picture
    rx: i64 = 0,
    ry: i64 = 0,
    rw: usize = 0,
    rh: usize = 0,
    /// what it was made from
    src: ?[*]const u8 = null,
    src_w: usize = 0,
    pw: i64 = 0,
    ph: i64 = 0,

    /// Makes sure the part of the picture (scaled to pw x ph pixels, top left
    /// at canvas pixel (x0, y0)) that falls on the canvas is cached.
    fn ensure(pc: *PictureCache, gpa: Allocator, pic: *const Picture, pw: i64, ph: i64, x0: i64, y0: i64, cw: i64, ch: i64) !void {
        // the part on the canvas now
        const vx0 = std.math.clamp(-x0, 0, pw);
        const vy0 = std.math.clamp(-y0, 0, ph);
        const vx1 = std.math.clamp(cw - x0, 0, pw);
        const vy1 = std.math.clamp(ch - y0, 0, ph);
        const same = pc.src == pic.rgba.ptr and pc.src_w == pic.w and pc.pw == pw and pc.ph == ph;
        if (same and vx0 >= pc.rx and vy0 >= pc.ry and vx1 <= pc.rx + @as(i64, @intCast(pc.rw)) and vy1 <= pc.ry + @as(i64, @intCast(pc.rh))) return;

        // cache that part and (unless zooming) one canvas size around it
        const mw = if (cache_margin) cw else 0;
        const mh = if (cache_margin) ch else 0;
        const rx0 = std.math.clamp(-x0 - mw, 0, pw);
        const ry0 = std.math.clamp(-y0 - mh, 0, ph);
        const rx1 = std.math.clamp(cw + mw - x0, 0, pw);
        const ry1 = std.math.clamp(ch + mh - y0, 0, ph);
        const rw: usize = @intCast(rx1 - rx0);
        const rh: usize = @intCast(ry1 - ry0);
        try pc.px.resize(gpa, rw * rh);
        // in bands, so the float buffer stays small
        const kx = @as(f64, @floatFromInt(pic.w)) / @as(f64, @floatFromInt(pw));
        const ky = @as(f64, @floatFromInt(pic.h)) / @as(f64, @floatFromInt(ph));
        const band = 32;
        const rgb = try gpa.alloc(f32, 3 * @max(1, rw) * band);
        defer gpa.free(rgb);
        var y: usize = 0;
        while (y < rh) : (y += band) {
            const bh = @min(band, rh - y);
            const sy0 = @as(f64, @floatFromInt(ry0 + @as(i64, @intCast(y)))) * ky;
            pic.resampleRect(rgb[0 .. 3 * rw * bh], rw, bh, @as(f64, @floatFromInt(rx0)) * kx, sy0, @as(f64, @floatFromInt(rx1)) * kx, sy0 + @as(f64, @floatFromInt(bh)) * ky);
            for (0..bh * rw) |i| pc.px.items[y * rw + i] = cv.pixel(rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2]);
        }
        pc.rx = rx0;
        pc.ry = ry0;
        pc.rw = rw;
        pc.rh = rh;
        pc.src = pic.rgba.ptr;
        pc.src_w = pic.w;
        pc.pw = pw;
        pc.ph = ph;
    }
};

var picture_cache: PictureCache = .{};
/// Cache one canvas size around the visible part, for dragging. Off while
/// the wheel zooms: every step needs a new size, and only the visible part
/// is resampled then.
pub var cache_margin = true;

pub fn deinit(gpa: Allocator) void {
    picture_cache.px.deinit(gpa);
    picture_cache = .{};
}

/// A pixel mixed 35 % with the stage color (outside the workpiece)
inline fn dim(p: u32) u32 {
    const sr: u32 = stage_rgb >> 16 & 0xFF;
    const sg: u32 = stage_rgb >> 8 & 0xFF;
    const sb: u32 = stage_rgb & 0xFF;
    const r = (sr * 166 + (p >> 16 & 0xFF) * 90) >> 8;
    const g = (sg * 166 + (p >> 8 & 0xFF) * 90) >> 8;
    const b = (sb * 166 + (p & 0xFF) * 90) >> 8;
    return 0xFF000000 | r << 16 | g << 8 | b;
}

/// The picture at its place. `whole`: the Picture page, which shows the
/// whole picture, dimmed outside the workpiece; otherwise only the part
/// inside the workpiece is drawn. Fast enough for every frame of a drag:
/// the scaled picture is cached and only copied.
pub fn drawPicture(gpa: Allocator, c: *cv.Canvas, v: View, pic: *const Picture, W: f64, H: f64, pl: Placement, whole: bool) !void {
    last_view = v;
    const cw: i64 = c.w;
    const ch: i64 = c.h;
    const pw: i64 = @intFromFloat(@max(1, @round(pl.iw * v.sc)));
    const ph: i64 = @intFromFloat(@max(1, @round(pl.ih * v.sc)));
    const x0: i64 = @intFromFloat(@round(v.X(pl.left(W))));
    const y0: i64 = @intFromFloat(@round(v.Y(pl.top(H))));
    try picture_cache.ensure(gpa, pic, pw, ph, x0, y0, cw, ch);
    const pc = &picture_cache;

    // the workpiece in canvas pixels
    const wx0: i64 = std.math.clamp(@as(i64, @intFromFloat(@round(v.X(0)))), 0, cw);
    const wy0: i64 = @intFromFloat(@round(v.Y(0)));
    const wx1: i64 = std.math.clamp(@as(i64, @intFromFloat(@round(v.X(W)))), 0, cw);
    const wy1: i64 = @intFromFloat(@round(v.Y(H)));
    // the cached part of the picture in canvas columns
    const ax0: i64 = std.math.clamp(x0 + pc.rx, 0, cw);
    const ax1: i64 = std.math.clamp(x0 + pc.rx + @as(i64, @intCast(pc.rw)), 0, cw);
    const stage: u32 = 0xFF000000 | stage_rgb;
    const dst = c.pixels();
    // Row by row in spans (fill and copy): fast enough for every frame of a drag
    for (0..@intCast(ch)) |yu| {
        const y: i64 = @intCast(yu);
        const row = dst.px[yu * dst.stride ..][0..@intCast(cw)];
        @memset(row, stage);
        const py = y - y0 - pc.ry; // row in the cache
        const src: ?[]const u32 = if (py >= 0 and py < pc.rh and ax1 > ax0)
            pc.px.items[@as(usize, @intCast(py)) * pc.rw ..][0..pc.rw]
        else
            null;
        // the picture outside the workpiece, dimmed (Picture page)
        if (whole) if (src) |sr| {
            var x = ax0;
            while (x < ax1) : (x += 1) row[@intCast(x)] = dim(sr[@intCast(x - x0 - pc.rx)]);
        };
        // the workpiece: white where the picture does not reach
        if (y >= wy0 and y < wy1 and wx1 > wx0) {
            @memset(row[@intCast(wx0)..@intCast(wx1)], 0xFFFFFFFF);
            if (src) |sr| {
                const b0 = @max(wx0, ax0);
                const b1 = @min(wx1, ax1);
                if (b1 > b0) @memcpy(row[@intCast(b0)..@intCast(b1)], sr[@intCast(b0 - x0 - pc.rx)..@intCast(b1 - x0 - pc.rx)]);
            }
        }
    }
    if (whole) {
        c.begin();
        const bw: f64 = @floatFromInt(st.dp(2));
        cv.strokeRect(v.X(0) - bw, v.Y(0) - bw, W * v.sc + 2 * bw, H * v.sc + 2 * bw, 0xF2B544, bw);
        c.end();
    }
    try scaleBar(c, v, W, H);
}

pub fn drawGray(c: *cv.Canvas, v: View, g: *const Gray) !void {
    c.fill(stage_rgb);
    last_view = v;
    const dst = c.pixels();
    const x0: i64 = @intFromFloat(v.X(0));
    const y0: i64 = @intFromFloat(v.Y(0));
    const w: usize = @intFromFloat(@round(g.width * v.sc));
    const h: usize = @intFromFloat(@round(g.height * v.sc));
    for (0..h) |y| for (0..w) |x| {
        const p = at(dst.px, dst.stride, c, x0 + @as(i64, @intCast(x)), y0 + @as(i64, @intCast(y))) orelse continue;
        const mx = (@as(f64, @floatFromInt(x)) + 0.5) / v.sc;
        const my = (@as(f64, @floatFromInt(y)) + 0.5) / v.sc;
        const val = 255 * g.sample(mx, my);
        p.* = cv.pixel(val, val, val);
    };
    try scaleBar(c, v, g.width, g.height);
}

/// The halftone on plywood: each mark is drawn with soft edges into a
/// coverage buffer, then colored.
pub fn drawHalftone(gpa: Allocator, c: *cv.Canvas, v: View, g: *const Geometry) !void {
    c.fill(stage_rgb);
    last_view = v;
    const f: struct { sc: f64, ox: f64, oy: f64, w: usize, h: usize } = .{
        .sc = v.sc,
        .ox = v.ox,
        .oy = v.oy,
        .w = @intFromFloat(@max(1, @round(g.width * v.sc))),
        .h = @intFromFloat(@max(1, @round(g.height * v.sc))),
    };
    const cov = try gpa.alloc(f32, f.w * f.h);
    defer gpa.free(cov);
    @memset(cov, 0);
    const r: Raster = .{ .cov = cov, .w = f.w, .h = f.h };
    for (g.dots.items) |d| r.disc(d.x * f.sc, d.y * f.sc, d.r * f.sc);
    for (0..g.pathCount()) |i| {
        const p = g.path(i);
        for (1..p.len) |k| {
            const a = p[k - 1];
            const b = p[k];
            r.segment(a.x * f.sc, a.y * f.sc, a.w / 2 * f.sc, b.x * f.sc, b.y * f.sc, b.w / 2 * f.sc);
        }
    }
    const dst = c.pixels();
    const wr: f64 = @floatFromInt(wood_rgb >> 16 & 0xFF);
    const wg: f64 = @floatFromInt(wood_rgb >> 8 & 0xFF);
    const wb: f64 = @floatFromInt(wood_rgb & 0xFF);
    const mr: f64 = @floatFromInt(mark_rgb >> 16 & 0xFF);
    const mg: f64 = @floatFromInt(mark_rgb >> 8 & 0xFF);
    const mb: f64 = @floatFromInt(mark_rgb & 0xFF);
    for (0..f.h) |y| for (0..f.w) |x| {
        const p = at(dst.px, dst.stride, c, @as(i64, @intFromFloat(f.ox)) + @as(i64, @intCast(x)), @as(i64, @intFromFloat(f.oy)) + @as(i64, @intCast(y))) orelse continue;
        const a: f64 = cov[y * f.w + x];
        p.* = cv.pixel(wr + (mr - wr) * a, wg + (mg - wg) * a, wb + (mb - wb) * a);
    };
    try scaleBar(c, v, g.width, g.height);
}

/// Coverage of the workpiece pixels (0 = wood, 1 = mark)
const Raster = struct {
    cov: []f32,
    w: usize,
    h: usize,

    inline fn put(r: Raster, x: usize, y: usize, a: f64) void {
        const p = &r.cov[y * r.w + x];
        if (a > p.*) p.* = @floatCast(a);
    }

    /// Pixel range covering [lo, hi] (pixel coordinates)
    fn span(lo: f64, hi: f64, n: usize) ?[2]usize {
        const a = @max(0, @floor(lo));
        const b = @min(@as(f64, @floatFromInt(n)), @ceil(hi));
        if (b <= a) return null;
        return .{ @intFromFloat(a), @intFromFloat(b) };
    }

    fn disc(r: Raster, cx: f64, cy: f64, rad: f64) void {
        const xs = span(cx - rad - 1, cx + rad + 1, r.w) orelse return;
        const ys = span(cy - rad - 1, cy + rad + 1, r.h) orelse return;
        for (ys[0]..ys[1]) |y| for (xs[0]..xs[1]) |x| {
            const d = std.math.hypot(@as(f64, @floatFromInt(x)) + 0.5 - cx, @as(f64, @floatFromInt(y)) + 0.5 - cy);
            r.put(x, y, coverage(rad, d));
        };
    }

    /// A segment whose half width goes from ra to rb, with round ends.
    fn segment(r: Raster, ax: f64, ay: f64, ra: f64, bx: f64, by: f64, rb: f64) void {
        const m = @max(ra, rb) + 1;
        const xs = span(@min(ax, bx) - m, @max(ax, bx) + m, r.w) orelse return;
        const ys = span(@min(ay, by) - m, @max(ay, by) + m, r.h) orelse return;
        const dx = bx - ax;
        const dy = by - ay;
        const l2 = dx * dx + dy * dy;
        for (ys[0]..ys[1]) |y| for (xs[0]..xs[1]) |x| {
            const px = @as(f64, @floatFromInt(x)) + 0.5;
            const py = @as(f64, @floatFromInt(y)) + 0.5;
            const t = if (l2 > 1e-12) std.math.clamp(((px - ax) * dx + (py - ay) * dy) / l2, 0, 1) else 0;
            const d = std.math.hypot(px - (ax + t * dx), py - (ay + t * dy));
            r.put(x, y, coverage(ra + t * (rb - ra), d));
        };
    }

    /// How much of a pixel at distance d from the center a mark of radius
    /// rad covers. Marks thinner than a pixel are drawn lighter instead of thinner.
    inline fn coverage(rad: f64, d: f64) f64 {
        if (rad >= 0.5) return std.math.clamp(rad - d + 0.5, 0, 1);
        return std.math.clamp(1 - d, 0, 1) * 2 * rad;
    }
};

/// A bar under the workpiece with its length in mm.
fn scaleBar(c: *cv.Canvas, v: View, W: f64, H: f64) !void {
    // the longest round length up to a quarter of the workpiece width
    const target = W / 4;
    var len: f64 = 1;
    for ([_]f64{ 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000 }) |l| {
        if (l <= target) len = l;
    }
    const x0 = v.X(0);
    const y0 = v.Y(H) + @as(f64, @floatFromInt(st.dp(10)));
    c.begin();
    cv.line(x0, y0, x0 + len * v.sc, y0, @floatFromInt(st.dp(2)), 0xD8D2C8, 255);
    cv.textMiddle(x0 + len * v.sc + @as(f64, @floatFromInt(st.dp(8))), y0, st.zfmt("{d} mm", .{len}), st.font_small, 0xD8D2C8, .start);
    c.end();
}
