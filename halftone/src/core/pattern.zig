//! Step 2: the halftone. The gray tones become marks to engrave, in
//! millimeters on the workpiece (origin at the top left, y down):
//!
//! - dots: round dots on a square grid, turned by the angle; the dot's area
//!   follows the darkness;
//! - lines, wavy lines, concentric rings, spiral: lines whose width follows
//!   the darkness along them;
//! - squiggle: lines of one width that wave higher and faster where the
//!   picture is darker;
//! - crosshatch: layers of parallel lines at different angles, one more layer
//!   for each step of darkness;
//! - maze: the walls of a maze on a square grid; a wall's width follows the
//!   darkness along it.
//!
//! A line is a path of points, each with its own width. Where a mark would be
//! narrower than the smallest size, or is outside the workpiece, the path is
//! cut. The same geometry is drawn on screen and written to the files.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Gray = @import("tone.zig").Gray;

pub const Kind = enum {
    dots,
    lines,
    wavy,
    rings,
    spiral,
    hatch,
    squiggle,
    maze,

    pub fn usesAngle(k: Kind) bool {
        return k == .dots or k == .lines or k == .wavy or k == .hatch or k == .squiggle;
    }

    pub fn usesCenter(k: Kind) bool {
        return k == .rings or k == .spiral;
    }
};

pub const Params = struct {
    kind: Kind = .dots,
    /// distance between dots, lines, rings or spiral turns (mm)
    pitch: f64 = 2,
    /// size of the largest mark (full black) relative to the pitch: the dot
    /// diameter or the line width
    fill: f64 = 0.95,
    /// direction of the grid or the lines (degrees, counterclockwise)
    angle: f64 = 45,
    /// wavy lines: height of the wave and its length (mm)
    wave_amp: f64 = 1,
    wave_len: f64 = 10,
    /// rings and spiral: center relative to the middle of the workpiece
    /// (mm, x to the right, y up)
    cx: f64 = 0,
    cy: f64 = 0,
    /// crosshatch: number of layers (2-4), their angles 180 / layers apart
    hatch_layers: u8 = 3,
    /// crosshatch: every line as wide as the largest mark (a layer starts at
    /// a step of darkness), or its width growing with the darkness
    hatch_same_width: bool = true,
    /// squiggle: width of the line (mm) and the length of one wave where the
    /// picture is black (mm); the wave swings at most 0.45 pitch to each side
    squiggle_width: f64 = 0.3,
    squiggle_wave: f64 = 1,
    /// marks smaller than this (dot diameter, line width; mm) are left out
    min_size: f64 = 0.2,
    /// distance between the points along a line before simplifying (mm)
    step: f64 = 0.25,
    /// simplification: largest error of position and width (mm)
    tolerance: f64 = 0.02,
};

pub const Dot = struct { x: f64, y: f64, r: f64 };

/// A point of a line: position and full width of the mark there (mm)
pub const Pt = struct { x: f64, y: f64, w: f64 };

pub const Geometry = struct {
    width: f64,
    height: f64,
    dots: std.ArrayList(Dot) = .empty,
    /// the points of all paths, one after the other
    pts: std.ArrayList(Pt) = .empty,
    /// end (exclusive) of each path in `pts`
    ends: std.ArrayList(usize) = .empty,

    pub fn deinit(g: *Geometry, gpa: Allocator) void {
        g.dots.deinit(gpa);
        g.pts.deinit(gpa);
        g.ends.deinit(gpa);
        g.* = undefined;
    }

    pub fn pathCount(g: *const Geometry) usize {
        return g.ends.items.len;
    }

    pub fn path(g: *const Geometry, i: usize) []const Pt {
        const start = if (i == 0) 0 else g.ends.items[i - 1];
        return g.pts.items[start..g.ends.items[i]];
    }

    pub const Stats = struct {
        dots: usize = 0,
        paths: usize = 0,
        /// total length of the paths (mm)
        length: f64 = 0,
        /// largest mark: dot diameter or line width (mm)
        max_size: f64 = 0,
        /// engraved fraction of the workpiece (approximate)
        coverage: f64 = 0,
    };

    pub fn stats(g: *const Geometry) Stats {
        var s: Stats = .{ .dots = g.dots.items.len, .paths = g.pathCount() };
        var area: f64 = 0;
        for (g.dots.items) |d| {
            s.max_size = @max(s.max_size, 2 * d.r);
            area += std.math.pi * d.r * d.r;
        }
        for (0..g.pathCount()) |i| {
            const p = g.path(i);
            for (p) |q| s.max_size = @max(s.max_size, q.w);
            for (1..p.len) |k| {
                const l = std.math.hypot(p[k].x - p[k - 1].x, p[k].y - p[k - 1].y);
                s.length += l;
                area += l * (p[k].w + p[k - 1].w) / 2;
            }
        }
        if (g.width > 0 and g.height > 0) s.coverage = area / (g.width * g.height);
        return s;
    }
};

/// Collects the points of one path at a time; `cut` ends the current path.
const Builder = struct {
    gpa: Allocator,
    g: *Geometry,
    p: *const Params,
    start: usize = 0,

    fn add(b: *Builder, q: Pt) !void {
        try b.g.pts.append(b.gpa, q);
    }

    /// Point (x, y) with width w: added if it is a mark, otherwise the path ends.
    fn point(b: *Builder, x: f64, y: f64, w0: f64) !void {
        const inside = x >= 0 and y >= 0 and x <= b.g.width and y <= b.g.height;
        // near the edge the mark is narrowed so it stays on the workpiece
        const w = @min(w0, 2 * edgeDistance(x, y, b.g.width, b.g.height));
        if (inside and w >= b.p.min_size) {
            try b.add(.{ .x = x, .y = y, .w = w });
        } else {
            try b.cut();
        }
    }

    fn cut(b: *Builder) !void {
        const n = b.g.pts.items.len - b.start;
        if (n >= 2) {
            const kept = simplify(b.g.pts.items[b.start..], b.p.tolerance);
            b.g.pts.shrinkRetainingCapacity(b.start + kept);
            try b.g.ends.append(b.gpa, b.g.pts.items.len);
        } else {
            b.g.pts.shrinkRetainingCapacity(b.start);
        }
        b.start = b.g.pts.items.len;
    }
};

/// Leaves out points that lie on the straight line (and width ramp) between
/// their neighbors, within `tol`. Works in place; returns the new length.
fn simplify(pts: []Pt, tol: f64) usize {
    if (pts.len <= 2) return pts.len;
    // the longest run checked at once keeps this linear in the path length
    const max_run = 64;
    var out: usize = 1;
    var anchor: usize = 0;
    var i: usize = 1;
    while (i < pts.len - 1) : (i += 1) {
        // can the anchor go straight to i + 1, skipping anchor+1 .. i?
        const a = pts[anchor];
        const e = pts[i + 1];
        var ok = i + 1 - anchor <= max_run;
        if (ok) {
            const dx = e.x - a.x;
            const dy = e.y - a.y;
            const l2 = dx * dx + dy * dy;
            var k = anchor + 1;
            while (k <= i) : (k += 1) {
                const q = pts[k];
                const t = if (l2 > 1e-18) std.math.clamp(((q.x - a.x) * dx + (q.y - a.y) * dy) / l2, 0, 1) else 0;
                const px = a.x + t * dx - q.x;
                const py = a.y + t * dy - q.y;
                const pw = a.w + t * (e.w - a.w) - q.w;
                if (px * px + py * py > tol * tol or @abs(pw) > tol) {
                    ok = false;
                    break;
                }
            }
        }
        if (!ok) {
            pts[out] = pts[i];
            out += 1;
            anchor = i;
        }
    }
    pts[out] = pts[pts.len - 1];
    return out + 1;
}

/// Makes the marks for a gray picture laid over the workpiece.
pub fn generate(gpa: Allocator, gray: *const Gray, params: Params) !Geometry {
    var p = params;
    p.pitch = @max(p.pitch, 0.05);
    p.step = std.math.clamp(p.step, 0.01, p.pitch);
    p.min_size = @max(p.min_size, 1e-6);

    var g: Geometry = .{ .width = gray.width, .height = gray.height };
    errdefer g.deinit(gpa);
    var b: Builder = .{ .gpa = gpa, .g = &g, .p = &p };

    const W = gray.width;
    const H = gray.height;
    const mx = W / 2;
    const my = H / 2;
    const half_diag = std.math.hypot(W, H) / 2;
    const ang = p.angle * std.math.pi / 180;
    // along the lines (y is down, so a positive angle turns counterclockwise)
    const ux = @cos(ang);
    const uy = -@sin(ang);
    // across the lines
    const nx = -uy;
    const ny = ux;
    const max_w = p.pitch * p.fill;

    switch (p.kind) {
        .dots => {
            const n: i64 = @intFromFloat(@ceil(half_diag / p.pitch) + 1);
            var j: i64 = -n;
            while (j <= n) : (j += 1) {
                var k: i64 = 0;
                while (k <= 2 * n) : (k += 1) {
                    // every other row backwards: shorter moves between rows
                    const i = if (@mod(j, 2) == 0) k - n else n - k;
                    const a = @as(f64, @floatFromInt(i)) * p.pitch;
                    const c = @as(f64, @floatFromInt(j)) * p.pitch;
                    const x = mx + a * ux + c * nx;
                    const y = my + a * uy + c * ny;
                    if (x < 0 or y < 0 or x > W or y > H) continue;
                    // no larger than the distance to the edge: the dot stays on the workpiece
                    const r = @min(0.5 * max_w * @sqrt(@max(0, gray.darkness(x, y))), edgeDistance(x, y, W, H));
                    if (2 * r >= p.min_size) try g.dots.append(gpa, .{ .x = x, .y = y, .r = r });
                }
            }
        },
        .lines, .wavy => {
            const amp = if (p.kind == .wavy) p.wave_amp else 0;
            try lineSet(&b, gray, &p, ang, amp, .{ .max_w = max_w });
        },
        .hatch => {
            // the largest mark is the dark of all layers together: each layer's
            // lines are thinner, so that all of them engrave `fill` of the wood
            const n: usize = std.math.clamp(p.hatch_layers, 1, 6);
            const f_all = std.math.clamp(p.fill, 0.01, 0.99);
            const f = 1 - std.math.pow(f64, 1 - f_all, 1 / @as(f64, @floatFromInt(n)));
            for (0..n) |i| {
                const a = ang + @as(f64, @floatFromInt(i)) * std.math.pi / @as(f64, @floatFromInt(n));
                try lineSet(&b, gray, &p, a, 0, .{
                    .max_w = f * p.pitch,
                    .layer = .{ .lo = hatchCover(f, i), .hi = hatchCover(f, i + 1), .same_width = p.hatch_same_width },
                });
            }
        },
        .squiggle => try squiggle(&b, gray, &p, ang),
        .maze => try maze(gpa, &b, gray, &p, max_w),
        .rings => {
            const cx = mx + p.cx;
            const cy = my - p.cy;
            const r_max = farthestCorner(cx, cy, W, H);
            // the center: a dot
            const d0 = @min(max_w * gray.darkness(cx, cy), 2 * edgeDistance(cx, cy, W, H));
            if (d0 >= p.min_size and cx >= 0 and cy >= 0 and cx <= W and cy <= H)
                try g.dots.append(gpa, .{ .x = cx, .y = cy, .r = d0 / 2 });
            const n: usize = @intFromFloat(@ceil(r_max / p.pitch));
            for (1..n + 1) |k| {
                const r = @as(f64, @floatFromInt(k)) * p.pitch;
                const m: usize = @intFromFloat(@max(16, @ceil(2 * std.math.pi * r / p.step)));
                for (0..m + 1) |i| {
                    const a = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(m));
                    const x = cx + r * @cos(a);
                    const y = cy - r * @sin(a);
                    try b.point(x, y, max_w * gray.darkness(x, y));
                }
                try b.cut();
            }
        },
        .spiral => {
            // Archimedean spiral from the center: r grows by the pitch per turn
            const cx = mx + p.cx;
            const cy = my - p.cy;
            const r_max = farthestCorner(cx, cy, W, H) + p.pitch;
            const k = p.pitch / (2 * std.math.pi);
            var th: f64 = 0;
            while (k * th <= r_max) {
                const r = k * th;
                const x = cx + r * @cos(th);
                const y = cy - r * @sin(th);
                try b.point(x, y, max_w * gray.darkness(x, y));
                th += p.step / std.math.hypot(r, k);
            }
            try b.cut();
        },
    }
    try b.cut();
    return g;
}

/// How wide a line is for a darkness
const LineWidth = struct {
    max_w: f64,
    /// crosshatch: the line belongs to layer `index`; `lo` and `hi` are the
    /// parts of the wood engraved without and with this layer
    layer: ?struct { lo: f64, hi: f64, same_width: bool } = null,

    fn at(lw: LineWidth, d: f64) f64 {
        const l = lw.layer orelse return lw.max_w * d;
        if (l.same_width) return if (d > (l.lo + l.hi) / 2) lw.max_w else 0;
        // the layer grows from nothing to full width between its two tones
        return lw.max_w * std.math.clamp((d - l.lo) / @max(l.hi - l.lo, 1e-9), 0, 1);
    }
};

/// Engraved part of the wood with `k` layers of lines that each cover `f`
/// of it (the layers cross, so they overlap)
fn hatchCover(f: f64, k: usize) f64 {
    return 1 - std.math.pow(f64, 1 - f, @floatFromInt(k));
}

/// Parallel lines one pitch apart over the whole workpiece, in direction
/// `ang` (radians, counterclockwise), waving `amp` mm to each side.
fn lineSet(b: *Builder, gray: *const Gray, p: *const Params, ang: f64, amp: f64, lw: LineWidth) !void {
    const W = gray.width;
    const H = gray.height;
    const half_diag = std.math.hypot(W, H) / 2;
    const ux = @cos(ang);
    const uy = -@sin(ang);
    const nx = -uy;
    const ny = ux;
    const wl = @max(p.wave_len, 0.1);
    const n: i64 = @intFromFloat(@ceil((half_diag + @abs(amp)) / p.pitch) + 1);
    const steps: usize = @intFromFloat(@ceil(2 * half_diag / p.step));
    var j: i64 = -n;
    while (j <= n) : (j += 1) {
        const c = @as(f64, @floatFromInt(j)) * p.pitch;
        // every other line backwards: shorter moves between lines
        const back = @mod(j, 2) != 0;
        for (0..steps + 1) |s| {
            const si = if (back) steps - s else s;
            const t = -half_diag + @as(f64, @floatFromInt(si)) * p.step;
            const off = c + amp * @sin(2 * std.math.pi * t / wl);
            const x = W / 2 + t * ux + off * nx;
            const y = H / 2 + t * uy + off * ny;
            try b.point(x, y, lw.at(gray.darkness(x, y)));
        }
        try b.cut();
    }
}

/// Parallel lines one pitch apart in direction `ang`, all `squiggle_width`
/// wide. Along each line the wave's height and the number of waves per mm grow
/// with the darkness: at black it swings 0.45 pitch to each side, one wave
/// every `squiggle_wave` mm; where the picture is white the line stops.
fn squiggle(b: *Builder, gray: *const Gray, p: *const Params, ang: f64) !void {
    const W = gray.width;
    const H = gray.height;
    const half_diag = std.math.hypot(W, H) / 2;
    const ux = @cos(ang);
    const uy = -@sin(ang);
    const nx = -uy;
    const ny = ux;
    const amp_max = 0.45 * p.pitch;
    const wave = @max(p.squiggle_wave, 0.1);
    // points close enough to draw the shortest wave smoothly
    const step = @min(p.step, wave / 16);
    const n: i64 = @intFromFloat(@ceil((half_diag + amp_max) / p.pitch) + 1);
    const steps: usize = @intFromFloat(@ceil(2 * half_diag / step));
    var j: i64 = -n;
    while (j <= n) : (j += 1) {
        const c = @as(f64, @floatFromInt(j)) * p.pitch;
        // every other line backwards: shorter moves between lines
        const back = @mod(j, 2) != 0;
        // the wave's turn, counted along the way the line is drawn
        var phase: f64 = 0;
        for (0..steps + 1) |s| {
            const si = if (back) steps - s else s;
            const t = -half_diag + @as(f64, @floatFromInt(si)) * step;
            // the darkness on the middle of the line sets the wave there
            const d = gray.darkness(W / 2 + t * ux + c * nx, H / 2 + t * uy + c * ny);
            phase += 2 * std.math.pi * d * step / wave;
            const off = c + amp_max * d * @sin(phase);
            const x = W / 2 + t * ux + off * nx;
            const y = H / 2 + t * uy + off * ny;
            try b.point(x, y, if (d > 0.02) p.squiggle_width else 0);
        }
        try b.cut();
    }
}

/// The walls of a maze whose cells are one pitch square, centered on the
/// workpiece. The maze is a random spanning tree of the cells (depth first,
/// so long winding corridors), the same for the same grid. Walls touching
/// end to end are joined into long paths; a wall's width follows the darkness
/// along it, up to `max_w`.
fn maze(gpa: Allocator, b: *Builder, gray: *const Gray, p: *const Params, max_w: f64) !void {
    const W = gray.width;
    const H = gray.height;
    const pitch = p.pitch;
    const cw: usize = @intFromFloat(@max(1, @ceil(W / pitch)));
    const ch: usize = @intFromFloat(@max(1, @ceil(H / pitch)));
    // top left corner of the grid
    const ox = (W - @as(f64, @floatFromInt(cw)) * pitch) / 2;
    const oy = (H - @as(f64, @floatFromInt(ch)) * pitch) / 2;

    // walls between grid corners: h[j*cw + i] from corner (i, j) to (i+1, j),
    // v[j*(cw+1) + i] from corner (i, j) to (i, j+1); all there at first
    const h = try gpa.alloc(bool, cw * (ch + 1));
    defer gpa.free(h);
    const v = try gpa.alloc(bool, (cw + 1) * ch);
    defer gpa.free(v);
    @memset(h, true);
    @memset(v, true);

    // carve the corridors: depth first from the top left cell
    {
        const seen = try gpa.alloc(bool, cw * ch);
        defer gpa.free(seen);
        @memset(seen, false);
        var stack: std.ArrayList(usize) = .empty;
        defer stack.deinit(gpa);
        var prng = std.Random.DefaultPrng.init(1);
        const rnd = prng.random();
        seen[0] = true;
        try stack.append(gpa, 0);
        while (stack.items.len > 0) {
            const c = stack.items[stack.items.len - 1];
            const i = c % cw;
            const j = c / cw;
            var next: [4]usize = undefined;
            var dirs: [4]u2 = undefined;
            var n: usize = 0;
            if (i > 0 and !seen[c - 1]) {
                next[n] = c - 1;
                dirs[n] = 0;
                n += 1;
            }
            if (i + 1 < cw and !seen[c + 1]) {
                next[n] = c + 1;
                dirs[n] = 1;
                n += 1;
            }
            if (j > 0 and !seen[c - cw]) {
                next[n] = c - cw;
                dirs[n] = 2;
                n += 1;
            }
            if (j + 1 < ch and !seen[c + cw]) {
                next[n] = c + cw;
                dirs[n] = 3;
                n += 1;
            }
            if (n == 0) {
                _ = stack.pop();
                continue;
            }
            const k = rnd.uintLessThan(usize, n);
            switch (dirs[k]) {
                0 => v[j * (cw + 1) + i] = false, // left
                1 => v[j * (cw + 1) + i + 1] = false, // right
                2 => h[j * cw + i] = false, // up
                3 => h[(j + 1) * cw + i] = false, // down
            }
            seen[next[k]] = true;
            try stack.append(gpa, next[k]);
        }
    }

    // the wall leaving corner (i, j) in direction d (0 left, 1 right, 2 up,
    // 3 down), if there is one that is not drawn yet
    const Walk = struct {
        h: []bool,
        v: []bool,
        cw: usize,
        ch: usize,
        fn wall(s: @This(), i: usize, j: usize, d: u2) ?*bool {
            return switch (d) {
                0 => if (i > 0 and s.h[j * s.cw + i - 1]) &s.h[j * s.cw + i - 1] else null,
                1 => if (i < s.cw and s.h[j * s.cw + i]) &s.h[j * s.cw + i] else null,
                2 => if (j > 0 and s.v[(j - 1) * (s.cw + 1) + i]) &s.v[(j - 1) * (s.cw + 1) + i] else null,
                3 => if (j < s.ch and s.v[j * (s.cw + 1) + i]) &s.v[j * (s.cw + 1) + i] else null,
            };
        }
        fn count(s: @This(), i: usize, j: usize) usize {
            var n: usize = 0;
            for ([_]u2{ 0, 1, 2, 3 }) |d| {
                if (s.wall(i, j, d) != null) n += 1;
            }
            return n;
        }
    };
    const walk: Walk = .{ .h = h, .v = v, .cw = cw, .ch = ch };
    const per_wall: usize = @intFromFloat(@max(1, @ceil(pitch / p.step)));

    // draw the walls, starting at the ends of wall chains, then anywhere;
    // at each corner keep going straight if the wall continues
    for (0..2) |pass| {
        for (0..ch + 1) |cj0| {
            for (0..cw + 1) |ci0| {
                while (walk.count(ci0, cj0) > 0 and (pass == 1 or walk.count(ci0, cj0) == 1)) {
                    var i = ci0;
                    var j = cj0;
                    var d: u2 = 0;
                    {
                        const x = ox + @as(f64, @floatFromInt(i)) * pitch;
                        const y = oy + @as(f64, @floatFromInt(j)) * pitch;
                        try b.point(x, y, max_w * gray.darkness(x, y));
                    }
                    while (true) {
                        if (walk.wall(i, j, d) == null) {
                            var found = false;
                            for ([_]u2{ 0, 1, 2, 3 }) |e| {
                                if (!found and walk.wall(i, j, e) != null) {
                                    d = e;
                                    found = true;
                                }
                            }
                            if (!found) break;
                        }
                        walk.wall(i, j, d).?.* = false;
                        const x0 = ox + @as(f64, @floatFromInt(i)) * pitch;
                        const y0 = oy + @as(f64, @floatFromInt(j)) * pitch;
                        switch (d) {
                            0 => i -= 1,
                            1 => i += 1,
                            2 => j -= 1,
                            3 => j += 1,
                        }
                        const x1 = ox + @as(f64, @floatFromInt(i)) * pitch;
                        const y1 = oy + @as(f64, @floatFromInt(j)) * pitch;
                        for (1..per_wall + 1) |s| {
                            const t = @as(f64, @floatFromInt(s)) / @as(f64, @floatFromInt(per_wall));
                            const x = x0 + t * (x1 - x0);
                            const y = y0 + t * (y1 - y0);
                            try b.point(x, y, max_w * gray.darkness(x, y));
                        }
                    }
                    try b.cut();
                }
            }
        }
    }
}

/// Distance from (x, y) to the nearest edge of the workpiece
fn edgeDistance(x: f64, y: f64, W: f64, H: f64) f64 {
    return @max(0, @min(@min(x, W - x), @min(y, H - y)));
}

fn farthestCorner(cx: f64, cy: f64, W: f64, H: f64) f64 {
    var r: f64 = 0;
    for ([_][2]f64{ .{ 0, 0 }, .{ W, 0 }, .{ 0, H }, .{ W, H } }) |c| r = @max(r, std.math.hypot(c[0] - cx, c[1] - cy));
    return r;
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

fn flatGray(gpa: Allocator, v: f32, w: f64, h: f64) !Gray {
    const lum = try gpa.alloc(f32, 4);
    defer gpa.free(lum);
    @memset(lum, v);
    return Gray.fromLuminance(gpa, lum, 2, 2, w, h, .{});
}

test "dots: area follows the darkness" {
    const gpa = testing.allocator;
    var gray = try flatGray(gpa, 0.75, 20, 10);
    defer gray.deinit(gpa);
    var g = try generate(gpa, &gray, .{ .kind = .dots, .pitch = 2, .fill = 1, .angle = 0 });
    defer g.deinit(gpa);
    // grid points at x 0, 2, ..., 20 and y 1, 3, ..., 9; the dots on the left and
    // right edge would reach off the workpiece and shrink to nothing
    try testing.expectEqual(@as(usize, 9 * 5), g.dots.items.len);
    // darkness 0.25 -> r = 1 * sqrt(0.25) = 0.5; covered area = pi/4 * 0.25
    for (g.dots.items) |d| try testing.expectApproxEqAbs(@as(f64, 0.5), d.r, 1e-6);
    try testing.expectEqual(@as(usize, 0), g.pathCount());
}

test "dots: white leaves nothing, small dots are left out" {
    const gpa = testing.allocator;
    var white = try flatGray(gpa, 1, 20, 10);
    defer white.deinit(gpa);
    var g = try generate(gpa, &white, .{ .kind = .dots });
    defer g.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), g.dots.items.len);

    var light = try flatGray(gpa, 0.99, 20, 10);
    defer light.deinit(gpa);
    var g2 = try generate(gpa, &light, .{ .kind = .dots, .pitch = 2, .fill = 1, .min_size = 0.3 });
    defer g2.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), g2.dots.items.len); // diameter 0.2 < 0.3
}

test "lines: width follows the darkness, straight lines keep few points" {
    const gpa = testing.allocator;
    var gray = try flatGray(gpa, 0.5, 30, 10);
    defer gray.deinit(gpa);
    var g = try generate(gpa, &gray, .{ .kind = .lines, .pitch = 2, .fill = 0.9, .angle = 0 });
    defer g.deinit(gpa);
    // horizontal lines at y = 5 +- 2k inside 0..10: y = 1, 3, 5, 7, 9
    try testing.expectEqual(@as(usize, 5), g.pathCount());
    for (0..g.pathCount()) |i| {
        const p = g.path(i);
        // 121 points every 0.25 mm, simplified (runs of at most 64); the ends
        // narrow within 0.45 mm of the edge so the line stays on the workpiece
        try testing.expect(p.len <= 8);
        // a mark narrower than the smallest (0.2) is left out: the ends stop 0.25 mm from the edge
        try testing.expectApproxEqAbs(@as(f64, 29.5), @abs(p[p.len - 1].x - p[0].x), 0.01);
        for (p) |q| {
            try testing.expect(q.w / 2 <= edgeDistance(q.x, q.y, 30, 10) + 1e-9);
            if (q.x > 1 and q.x < 29) try testing.expectApproxEqAbs(@as(f64, 0.9), q.w, 1e-6);
        }
    }
    // 5 lines 30 mm long and 0.9 mm wide on 30 x 10 mm
    try testing.expectApproxEqAbs(@as(f64, 0.45), g.stats().coverage, 0.01);
}

test "lines are cut where the picture is white" {
    const gpa = testing.allocator;
    // left half black, right half white
    const lum = [_]f32{ 0, 1 };
    var gray = try Gray.fromLuminance(gpa, &lum, 2, 1, 20, 2, .{});
    defer gray.deinit(gpa);
    var g = try generate(gpa, &gray, .{ .kind = .lines, .pitch = 2, .angle = 0 });
    defer g.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), g.pathCount());
    const p = g.path(0);
    // interpolation runs from the left cell center (5 mm) to the right one (15 mm)
    const x_end = @max(p[0].x, p[p.len - 1].x);
    try testing.expect(x_end > 10 and x_end < 15);
}

test "rings and spiral stay inside the workpiece" {
    const gpa = testing.allocator;
    var gray = try flatGray(gpa, 0.2, 40, 30);
    defer gray.deinit(gpa);
    inline for (.{ Kind.rings, Kind.spiral, Kind.wavy }) |k| {
        var g = try generate(gpa, &gray, .{ .kind = k, .pitch = 3 });
        defer g.deinit(gpa);
        try testing.expect(g.pathCount() > 0);
        var full: usize = 0;
        for (g.pts.items) |q| {
            // the whole mark, not only its middle, stays on the workpiece
            try testing.expect(q.w / 2 <= edgeDistance(q.x, q.y, 40, 30) + 1e-9);
            try testing.expect(q.w <= 3 * 0.95 * 0.8 + 1e-6);
            if (@abs(q.w - 3 * 0.95 * 0.8) < 1e-6) full += 1;
        }
        try testing.expect(full > g.pts.items.len / 2);
    }
}

test "spiral turns are one pitch apart" {
    const gpa = testing.allocator;
    var gray = try flatGray(gpa, 0, 100, 100);
    defer gray.deinit(gpa);
    var g = try generate(gpa, &gray, .{ .kind = .spiral, .pitch = 4, .tolerance = 0 });
    defer g.deinit(gpa);
    // every point: radius / pitch - turn angle / 2pi is a whole number
    try testing.expect(g.pts.items.len > 100);
    for (g.pts.items) |q| {
        const r = std.math.hypot(q.x - 50, q.y - 50);
        if (r < 1) continue;
        var a = std.math.atan2(-(q.y - 50), q.x - 50);
        if (a < 0) a += 2 * std.math.pi;
        const turns = r / 4 - a / (2 * std.math.pi);
        try testing.expectApproxEqAbs(@round(turns), turns, 1e-6);
    }
}

test "crosshatch: one more layer for each step of darkness" {
    const gpa = testing.allocator;
    // fill 0.875 with 3 layers: each layer covers 0.5 of the wood (1 mm lines
    // at 2 mm); 1, 2, 3 layers cover 0.5, 0.75, 0.875, so the layers turn on
    // above the darkness 0.25, 0.625 and 0.8125
    var gray = try flatGray(gpa, 0.3, 40, 40); // darkness 0.7
    defer gray.deinit(gpa);
    var g = try generate(gpa, &gray, .{ .kind = .hatch, .pitch = 2, .fill = 0.875, .angle = 0, .hatch_layers = 3 });
    defer g.deinit(gpa);
    var horizontal: usize = 0;
    var other: usize = 0;
    for (0..g.pathCount()) |i| {
        const q = g.path(i);
        if (@abs(q[0].y - q[q.len - 1].y) < 1e-6) horizontal += 1 else other += 1;
        for (q) |pt| if (pt.x > 2 and pt.x < 38 and pt.y > 2 and pt.y < 38) try testing.expectApproxEqAbs(@as(f64, 1), pt.w, 1e-6);
    }
    try testing.expect(horizontal >= 19); // y = 20 +- 2k inside 0..40
    try testing.expect(other > 10); // the second layer, at 60 degrees
    // lighter (darkness 0.4): only the first layer
    var light = try flatGray(gpa, 0.6, 40, 40);
    defer light.deinit(gpa);
    var g2 = try generate(gpa, &light, .{ .kind = .hatch, .pitch = 2, .fill = 0.875, .angle = 0, .hatch_layers = 3 });
    defer g2.deinit(gpa);
    try testing.expect(g2.pathCount() >= 19);
    for (0..g2.pathCount()) |i| {
        const q = g2.path(i);
        try testing.expectApproxEqAbs(q[0].y, q[q.len - 1].y, 1e-6);
    }
}

test "squiggle: one width, more line where it is darker" {
    const gpa = testing.allocator;
    var len: [3]f64 = undefined;
    for ([_]f32{ 0.8, 0.5, 0 }, 0..) |v, i| {
        var gray = try flatGray(gpa, v, 40, 20);
        defer gray.deinit(gpa);
        var g = try generate(gpa, &gray, .{ .kind = .squiggle, .pitch = 2, .angle = 0, .squiggle_width = 0.3, .squiggle_wave = 1 });
        defer g.deinit(gpa);
        for (g.pts.items) |q| if (q.x > 1 and q.x < 39 and q.y > 1 and q.y < 19) try testing.expectApproxEqAbs(@as(f64, 0.3), q.w, 1e-9);
        // lines one pitch apart: y = 10 +- 2k, swinging at most 0.45 pitch
        for (g.pts.items) |q| {
            const dy = @mod(q.y - 10 + 1, 2) - 1;
            try testing.expect(@abs(dy) <= 0.9 * (1 - v) + 1e-6);
        }
        len[i] = g.stats().length;
    }
    try testing.expect(len[0] < len[1] and len[1] < len[2]);
    // white: nothing
    var white = try flatGray(gpa, 1, 40, 20);
    defer white.deinit(gpa);
    var gw = try generate(gpa, &white, .{ .kind = .squiggle });
    defer gw.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), gw.pathCount());
}

test "maze: walls one pitch apart, width follows the darkness" {
    const gpa = testing.allocator;
    var gray = try flatGray(gpa, 0.5, 40, 20);
    defer gray.deinit(gpa);
    var g = try generate(gpa, &gray, .{ .kind = .maze, .pitch = 2, .fill = 0.8, .tolerance = 0 });
    defer g.deinit(gpa);
    try testing.expect(g.pathCount() > 0);
    // every point is on a grid line (x or y a multiple of 2), every wall step
    // is along one of them; inside, the walls are 0.8 mm wide
    for (0..g.pathCount()) |i| {
        const q = g.path(i);
        for (q, 0..) |pt, k| {
            const on_x = @abs(pt.x - 2 * @round(pt.x / 2)) < 1e-9;
            const on_y = @abs(pt.y - 2 * @round(pt.y / 2)) < 1e-9;
            try testing.expect(on_x or on_y);
            if (k > 0) try testing.expect(@abs(pt.x - q[k - 1].x) < 1e-9 or @abs(pt.y - q[k - 1].y) < 1e-9);
            if (edgeDistance(pt.x, pt.y, 40, 20) > 0.5) try testing.expectApproxEqAbs(@as(f64, 0.8), pt.w, 1e-6);
        }
    }
    // a maze of 20 x 10 cells: 430 cell sides, 199 openings, so 231 walls;
    // the 60 on the border are on the edge and left out, and the walls
    // reaching the border stop just before it
    const len = g.stats().length;
    try testing.expect(len <= 171 * 2 + 1e-6 and len > 171 * 2 - 20);
    // white: nothing
    var white = try flatGray(gpa, 1, 40, 20);
    defer white.deinit(gpa);
    var gw = try generate(gpa, &white, .{ .kind = .maze });
    defer gw.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), gw.pathCount());
}

test "simplify keeps corners and width changes" {
    var pts = [_]Pt{
        .{ .x = 0, .y = 0, .w = 1 }, .{ .x = 1, .y = 0, .w = 1 }, .{ .x = 2, .y = 0, .w = 1 },
        .{ .x = 2, .y = 1, .w = 1 }, .{ .x = 2, .y = 2, .w = 2 }, .{ .x = 2, .y = 3, .w = 1 },
    };
    const n = simplify(&pts, 0.01);
    try testing.expectEqual(@as(usize, 5), n);
    try testing.expectEqual(@as(f64, 2), pts[1].x);
    try testing.expectEqual(@as(f64, 0), pts[1].y);
    try testing.expectEqual(@as(f64, 2), pts[3].w);
}
