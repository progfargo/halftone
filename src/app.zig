//! The working state: settings, picture, gray tones, halftone, and the
//! drawing and information of the current page. Saving the engraving files.
//!
//! The workpiece is a window over the picture: the picture is placed under
//! it (size and center) and dragged to choose the part to engrave.
//!
//! Every change runs the whole chain again: picture -> gray tones (window and
//! tone settings) -> halftone (pattern settings). The picture's luminance is
//! kept while the window and the placement stay the same, since resampling a
//! large picture is the slow part.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const lv = @import("lvgl");
const sdl = @import("sdl3");
const core = @import("core");
const fmt = core.format;
const Gray = core.tone.Gray;
const Geometry = core.pattern.Geometry;
const output = core.output;
const settings = @import("settings.zig");
const Id = settings.Id;
const Values = settings.Values;
const st = @import("style.zig");
const cv = @import("canvas.zig");
const views = @import("views.zig");
const dialogs = @import("dialogs.zig");
const Picture = @import("picture.zig").Picture;

const sample_picture = @embedFile("sample_picture");

pub const Page = enum {
    picture,
    gray,
    halftone,

    pub fn label(p: Page) [*:0]const u8 {
        return switch (p) {
            .picture => "1 · Picture",
            .gray => "2 · Gray tones",
            .halftone => "3 · Halftone",
        };
    }
};

/// The files the app saves
pub const FileKind = enum {
    svg,
    laser,
    vbit,

    pub fn ext(k: FileKind) []const u8 {
        return switch (k) {
            .svg => ".svg",
            .laser, .vbit => ".gcode",
        };
    }

    /// Suggested file name
    pub fn suggested(k: FileKind) []const u8 {
        return switch (k) {
            .svg => "halftone.svg",
            .laser => "halftone_laser.gcode",
            .vbit => "halftone_vbit.gcode",
        };
    }
};

pub var gpa: Allocator = undefined;
pub var io: Io = undefined;

pub var vals: Values = undefined;
pub var picture: Picture = undefined;
/// file name of the chosen picture (empty: sample picture)
pub var picture_name: settings.Text = .{};
pub var page: Page = .picture;

/// Luminance of the picture under the window, resampled to the gray grid
var lum: []f32 = &.{};
/// what `lum` was made from: grid size and the picture's part (picture pixels)
var lum_key: [6]f64 = @splat(-1);
pub var gray: ?Gray = null;
pub var geom: ?Geometry = null;
/// Time of the last calculation (ms), shown with the information
pub var compute_ms: i64 = 0;

// Widgets of the page (null when not on screen)
var view_box: ?*lv.lv_obj_t = null;
var info_box: ?*lv.lv_obj_t = null;
var status_label: ?*lv.lv_obj_t = null;
/// The settings of the page, inside the settings panel
var settings_box: ?*lv.lv_obj_t = null;
pub var canvas: cv.Canvas = .{};
var timer: ?*lv.lv_timer_t = null;
var drag_timer: ?*lv.lv_timer_t = null;
/// Size of the drawing area the canvas was last drawn for
var drawn_for: [2]i32 = .{ 0, 0 };
/// What the open save dialog is for
var pending_save: FileKind = .svg;

pub var status_buf: [256]u8 = undefined;
pub var status_text: []const u8 = "";

pub fn init(allocator: Allocator, io_: Io, window: ?*sdl.SDL_Window) !void {
    gpa = allocator;
    io = io_;
    dialogs.init(gpa, window);
    vals = settings.defaultValues();
    picture = try Picture.decode(gpa, sample_picture);
    fitPicture();
    compute();
    timer = lv.lv_timer_create(onTimer, 30, null);
    drag_timer = lv.lv_timer_create(onDragTimer, 16, null);
}

pub fn deinit() void {
    if (timer) |t| lv.lv_timer_delete(t);
    if (drag_timer) |t| lv.lv_timer_delete(t);
    canvas.destroy();
    views.deinit(gpa);
    dialogs.deinit();
    if (geom) |*g| g.deinit(gpa);
    if (gray) |*g| g.deinit(gpa);
    if (lum.len > 0) gpa.free(lum);
    picture.deinit(gpa);
}

// ---------------------------------------------------------------------------
// The calculation

pub fn workpiece() [2]f64 {
    return .{ vals.num(.width), vals.num(.height) };
}

/// The picture under the window
pub fn placement() views.Placement {
    const iw = vals.num(.iw);
    return .{ .iw = iw, .ih = iw * picture.aspect(), .ix = vals.num(.ix), .iy = vals.num(.iy) };
}

/// Places the picture so it fills the whole window, centered.
pub fn fitPicture() void {
    const size = workpiece();
    vals.setNum(.iw, fmt.roundHalfUp(10 * @max(size[0], size[1] / picture.aspect())) / 10);
    vals.set(.ix, "0");
    vals.set(.iy, "0");
}

pub fn patternParams() core.pattern.Params {
    const v = &vals;
    return .{
        .kind = v.choice(core.pattern.Kind, .kind, .dots),
        .pitch = v.num(.pitch),
        .fill = v.num(.fill),
        .angle = v.num(.angle),
        .wave_amp = v.num(.wave_amp),
        .wave_len = v.num(.wave_len),
        .hatch_layers = @intFromFloat(std.math.clamp(v.num(.hatch_layers), 1, 6)),
        .hatch_same_width = !std.mem.eql(u8, v.get(.hatch_width), "tone"),
        .squiggle_width = v.num(.squiggle_width),
        .squiggle_wave = v.num(.squiggle_wave),
        .cx = v.num(.cx),
        .cy = v.num(.cy),
        .min_size = v.num(.min_size),
    };
}

pub fn laserParams() output.Laser {
    return .{ .beam = vals.num(.beam), .power = vals.num(.power), .s_max = vals.num(.s_max), .feed = vals.num(.laser_feed) };
}

pub fn vbitParams() output.VBit {
    return .{
        .angle = vals.num(.bit_angle),
        .max_depth = vals.num(.max_depth),
        .safe_z = vals.num(.safe_z),
        .travel_z = vals.num(.travel_z),
        .feed = vals.num(.cnc_feed),
        .plunge = vals.num(.plunge),
        .rpm = vals.num(.rpm),
    };
}

fn tone() core.tone.Tone {
    return .{ .brightness = vals.num(.brightness), .contrast = vals.num(.contrast), .gamma = vals.num(.gamma), .invert = vals.flag(.invert) };
}

/// Gray tones and halftone from the current settings.
pub fn compute() void {
    const t0 = std.Io.Clock.awake.now(io);
    computeInner() catch |e| setStatus("Cannot compute: {s}", .{@errorName(e)});
    const t1 = std.Io.Clock.awake.now(io);
    compute_ms = @intCast(@divTrunc(t0.durationTo(t1).nanoseconds, std.time.ns_per_ms));
}

fn computeInner() !void {
    const size = workpiece();
    // about 4 cells per mm, at most 2000 on the long side
    const grid = core.tone.gridSize(size[0], size[1], 0.25, 2000);
    // the window in picture pixels
    const pl = placement();
    const kx = @as(f64, @floatFromInt(picture.w)) / pl.iw;
    const ky = @as(f64, @floatFromInt(picture.h)) / pl.ih;
    const x0 = (0 - pl.left(size[0])) * kx;
    const y0 = (0 - pl.top(size[1])) * ky;
    const key: [6]f64 = .{ @floatFromInt(grid[0]), @floatFromInt(grid[1]), x0, y0, size[0] * kx, size[1] * ky };
    if (!std.mem.eql(f64, &key, &lum_key)) {
        const l = try picture.luminanceRect(gpa, grid[0], grid[1], x0, y0, x0 + size[0] * kx, y0 + size[1] * ky);
        if (lum.len > 0) gpa.free(lum);
        lum = l;
        lum_key = key;
    }
    const g = try Gray.fromLuminance(gpa, lum, grid[0], grid[1], size[0], size[1], tone());
    if (gray) |*old| old.deinit(gpa);
    gray = g;
    const ge = try core.pattern.generate(gpa, &gray.?, patternParams());
    if (geom) |*old| old.deinit(gpa);
    geom = ge;
}

/// The picture changed: its luminance must be read again.
fn forgetLuminance() void {
    if (lum.len > 0) gpa.free(lum);
    lum = &.{};
    lum_key = @splat(-1);
}

// ---------------------------------------------------------------------------
// The page

/// Containers of the page, made by ui.zig.
pub const Frame = struct {
    view: ?*lv.lv_obj_t,
    info: ?*lv.lv_obj_t,
    status: ?*lv.lv_obj_t,
    panel: ?*lv.lv_obj_t,
};

pub fn show(frame: Frame) void {
    refitView();
    leave();
    view_box = frame.view;
    info_box = frame.info;
    status_label = frame.status;
    settings_box = lv.lv_obj_create(frame.panel);
    lv.lv_obj_remove_style_all(settings_box);
    lv.lv_obj_set_size(settings_box, lv.lv_pct(100), lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_flex_flow(settings_box, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_pad_row(settings_box, st.dp(10), 0);
    buildSettings();
    canvas = cv.Canvas.create(view_box, 1, 1) catch return setStatus("Cannot draw: out of memory", .{});
    // dragging moves the picture under the window
    lv.lv_obj_set_clickable(canvas.obj, true);
    for ([_]lv.lv_event_code_t{ lv.LV_EVENT_PRESSED, lv.LV_EVENT_PRESSING, lv.LV_EVENT_RELEASED, lv.LV_EVENT_PRESS_LOST }) |code|
        _ = lv.lv_obj_add_event_cb(canvas.obj, onDrag, code, null);
    drag = .{};
    setStatus("{s}", .{status_text});
    refresh();
}

/// Removes the page's drawing (before ui.zig deletes the page widgets).
pub fn leave() void {
    canvas.destroy();
    view_box = null;
    info_box = null;
    status_label = null;
    settings_box = null;
    settings.clear();
}

pub fn onResize() void {
    if (canvas.obj != null) render();
}

fn viewSize() [2]i32 {
    // Twice: wrapped labels in the information area get their height only
    // after their width is known, which changes the drawing area once more.
    lv.lv_obj_update_layout(lv.lv_screen_active());
    lv.lv_obj_update_layout(lv.lv_screen_active());
    return .{ lv.lv_obj_get_content_width(view_box), lv.lv_obj_get_content_height(view_box) };
}

/// The settings of the current page in the panel.
fn buildSettings() void {
    const box = settings_box orelse return;
    lv.lv_obj_clean(box);
    syncPictureHeight();
    settings.build(box, &vals, page);
    updatePictureLabel();
}

/// The picture's height field follows its width and proportion.
fn syncPictureHeight() void {
    var buf: [64]u8 = undefined;
    vals.set(.ih, fmt.numText(&buf, fmt.roundHalfUp(10 * placement().ih) / 10));
}

/// Draws the page and its information.
pub fn refresh() void {
    // texts of the last refresh are no longer used (labels keep their own copy)
    _ = st.frame_arena.reset(.retain_capacity);
    syncPictureHeight();
    settings.sync(&vals);
    updateInfo() catch {};
    render();
}

pub fn render() void {
    if (canvas.obj == null) return;
    const sz = viewSize();
    drawn_for = sz;
    canvas.resize(sz[0], sz[1]) catch return;
    lv.lv_obj_center(canvas.obj);
    const size = workpiece();
    const result = switch (page) {
        .picture => views.drawPicture(gpa, &canvas, pictureView(), &picture, size[0], size[1], placement(), true),
        .gray => if (gray) |*g| views.drawGray(&canvas, views.workpieceView(&canvas, size[0], size[1]), g) else {},
        .halftone => if (geom) |*g| views.drawHalftone(gpa, &canvas, views.workpieceView(&canvas, size[0], size[1]), g) else {},
    };
    result catch |e| setStatus("Cannot draw: {s}", .{@errorName(e)});
    canvas.invalidate();
}

/// The Picture page's view. It is kept while the picture is dragged or
/// zoomed, so what is zoomed changes on screen and the rest stays: the wheel
/// grows the picture under a fixed frame, Ctrl + wheel the frame over a
/// fixed picture. It is fitted again when the page opens, the drawing area
/// changes size, a value is typed or a picture is opened.
var pic_view: ?views.View = null;
var pic_view_for: [2]i32 = .{ 0, 0 };

fn pictureView() views.View {
    if (pic_view) |v| if (pic_view_for[0] == canvas.w and pic_view_for[1] == canvas.h) return v;
    const size = workpiece();
    const v = views.pictureView(&canvas, size[0], size[1]);
    pic_view = v;
    pic_view_for = .{ canvas.w, canvas.h };
    return v;
}

/// The Picture page's view is fitted again at the next drawing.
pub fn refitView() void {
    pic_view = null;
}

pub fn setPage(p: Page) void {
    refitView();
    page = p;
    drag = .{};
    buildSettings();
    refresh();
}

pub fn setStatus(comptime f: []const u8, args: anytype) void {
    var tmp: [256]u8 = undefined;
    const s = std.fmt.bufPrint(&tmp, f, args) catch tmp[0..0];
    @memcpy(status_buf[0..s.len], s);
    status_text = status_buf[0..s.len];
    if (status_label) |l| {
        var z: [260]u8 = undefined;
        const zs = std.fmt.bufPrintSentinel(&z, "{s}", .{status_text}, 0) catch return;
        lv.lv_label_set_text(l, zs.ptr);
    }
}

/// "1 h 05 min", "12 min", "40 s"
fn duration(buf: []u8, seconds: f64) []const u8 {
    const s: u64 = @intFromFloat(@max(0, @round(seconds)));
    if (s < 60) return std.fmt.bufPrint(buf, "{d} s", .{s}) catch "";
    const m = (s + 30) / 60;
    if (m < 60) return std.fmt.bufPrint(buf, "{d} min", .{m}) catch "";
    return std.fmt.bufPrint(buf, "{d} h {d:0>2} min", .{ m / 60, m % 60 }) catch "";
}

fn updateInfo() !void {
    const box = info_box orelse return;
    lv.lv_obj_clean(box);
    const size = workpiece();
    switch (page) {
        .picture => {
            const pl = placement();
            _ = st.label(box, st.zfmt("Drag the picture to choose the part to engrave; the frame is the workpiece ({f} × {f} mm). " ++
                "Drag and wheel: the picture. Ctrl + drag and Ctrl + wheel: the workpiece.", .{ fmt.fixed1(size[0]), fmt.fixed1(size[1]) }));
            _ = st.muted(box, st.zfmt("Picture {d} × {d} px, {f} × {f} mm: {f} px per mm.", .{
                picture.w, picture.h, fmt.fixed1(pl.iw), fmt.fixed1(pl.ih), fmt.fixed1(@as(f64, @floatFromInt(picture.w)) / pl.iw),
            }));
        },
        .gray => {
            const g = gray orelse return;
            _ = st.label(box, st.zfmt("Gray tones on {d} × {d} cells ({f} mm each). Brightness, contrast and gamma change these tones; the halftone follows them.", .{ g.cols, g.rows, fmt.fixed(size[0] / @as(f64, @floatFromInt(g.cols)), 2) }));
        },
        .halftone => {
            const g = &(geom orelse return);
            const s = g.stats();
            const p = patternParams();
            const dots = st.zfmt("{d} {s}", .{ s.dots, if (s.dots == 1) "dot" else "dots" });
            const lines = st.zfmt("{d} {s}, {f} m long", .{ s.paths, if (s.paths == 1) "line" else "lines", fmt.fixed1(s.length / 1000) });
            const what = if (s.dots > 0 and s.paths > 0)
                st.zfmt("{s} and {s}", .{ dots, lines })
            else if (s.dots > 0) dots else lines;
            _ = st.label(box, st.zfmt("{f} × {f} mm: {s}, largest mark {f} mm, {d} % engraved.", .{
                fmt.fixed1(size[0]), fmt.fixed1(size[1]), what, fmt.fixed(s.max_size, 2), @as(u32, @intFromFloat(@round(s.coverage * 100))),
            }));
            var b1: [32]u8 = undefined;
            var b2: [32]u8 = undefined;
            const le = output.estimateLaser(g, laserParams());
            _ = st.muted(box, st.zfmt("Laser: about {s}, {f} m burned with a {f} mm beam.", .{ duration(&b1, le.seconds), fmt.fixed1(le.length / 1000), fmt.num(vals.num(.beam)) }));
            const ve = output.estimateVBit(g, vbitParams());
            _ = st.muted(box, st.zfmt("V-bit: about {s}, deepest cut {f} mm.", .{ duration(&b2, ve.seconds), fmt.fixed(ve.max_depth, 2) }));
            if (ve.limited > 0) {
                const v = vbitParams();
                const l = st.label(box, st.zfmt("The widest marks ({f} mm) need a {f} mm deep cut with a {f}° bit, more than the deepest cut ({f} mm): " ++
                    "the V-bit cuts them narrower. Raise the deepest cut, use a wider bit angle, or lower the largest mark.", .{
                    fmt.fixed(s.max_size, 2), fmt.fixed(v.depthFor(s.max_size), 2), fmt.num(v.angle), fmt.num(v.max_depth),
                }));
                lv.lv_obj_set_style_text_color(l, lv.lv_color_hex(st.color_warning), 0);
            }
            if (p.min_size < vals.num(.beam)) {
                const l = st.label(box, st.zfmt("The smallest mark ({f} mm) is narrower than the laser beam: such marks burn as wide as the beam.", .{fmt.num(p.min_size)}));
                lv.lv_obj_set_style_text_color(l, lv.lv_color_hex(st.color_warning), 0);
            }
        },
    }
}

// ---------------------------------------------------------------------------
// Settings changes

/// Takes a new value from a settings field.
pub fn changed(id: Id, text: []const u8) void {
    refitView();
    const f = settings.field(id);
    if (f.kind == .num) {
        const x = settings.clampValue(f, text) orelse {
            // not a number: the field shows the last value again
            settings.sync(&vals);
            return;
        };
        var buf: [64]u8 = undefined;
        const t = fmt.numText(&buf, x);
        if (std.mem.eql(u8, vals.get(id), t)) {
            settings.sync(&vals);
            return;
        }
        vals.set(id, t);
    } else {
        if (std.mem.eql(u8, vals.get(id), text)) return;
        vals.set(id, text);
    }
    compute();
    refresh();
}

// ---------------------------------------------------------------------------
// Suggested settings

/// The suggestion shown in the open box
var suggestion: ?core.suggest.Suggestion = null;
/// The "Apply" button of the open suggestion (for the test)
pub var refs_apply: ?*lv.lv_obj_t = null;

/// One suggested change: the field and the new value as text
const Change = struct { id: Id, text: settings.Text };

fn suggestedChanges(s: *const core.suggest.Suggestion, out: []Change) usize {
    const p = s.params;
    const k = p.kind;
    const all = [_]struct { Id, f64, bool }{
        .{ .brightness, s.tone.brightness, true },
        .{ .contrast, s.tone.contrast, true },
        .{ .gamma, s.tone.gamma, true },
        .{ .pitch, p.pitch, true },
        .{ .fill, p.fill, k != .squiggle },
        .{ .angle, p.angle, k.usesAngle() },
        .{ .wave_amp, p.wave_amp, k == .wavy },
        .{ .wave_len, p.wave_len, k == .wavy },
        .{ .squiggle_width, p.squiggle_width, k == .squiggle },
        .{ .squiggle_wave, p.squiggle_wave, k == .squiggle },
        .{ .cx, p.cx, k.usesCenter() },
        .{ .cy, p.cy, k.usesCenter() },
        .{ .min_size, p.min_size, true },
    };
    var n: usize = 0;
    for (all) |c| {
        if (!c[2]) continue;
        var buf: [64]u8 = undefined;
        const t = fmt.numText(&buf, c[1]);
        if (std.mem.eql(u8, vals.get(c[0]), t)) continue;
        out[n] = .{ .id = c[0], .text = .{} };
        out[n].text.set(t);
        n += 1;
    }
    return n;
}

fn percent(x: f64) u32 {
    return @intFromFloat(@round(std.math.clamp(x, 0, 1) * 100));
}

/// Opens a box with the settings suggested for the chosen part of the
/// picture and the selected pattern; "Apply" takes them.
pub fn showSuggestion() void {
    const g = gray orelse return;
    const size = workpiece();
    const s = core.suggest.suggest(lum, g.cols, g.rows, size[0], size[1], patternParams(), vals.flag(.invert), vals.num(.beam));
    suggestion = s;
    var changes: [16]Change = undefined;
    const n = suggestedChanges(&s, &changes);

    var text: std.Io.Writer.Allocating = .init(st.frame_arena.allocator());
    const w = &text.writer;
    const a = s.analysis;
    w.print("Tones of the chosen part: darkest {d} %, lightest {d} %, middle {d} % (0 = black).\n", .{ percent(a.low), percent(a.high), percent(a.median) }) catch return;
    if (n == 0) {
        w.writeAll("\nThe settings already follow the picture and the pattern.") catch return;
    } else {
        w.writeAll("\nSuggested for this picture and pattern:\n") catch return;
        for (changes[0..n]) |c| {
            w.print("\n{s}:  {s}  →  {s}", .{ settings.field(c.id).label, vals.get(c.id), c.text.get() }) catch return;
        }
        w.writeAll("\n\nTones: the darkest and lightest parts are spread to black and white, the middle tone a little " ++
            "lighter than middle gray (engraved plywood looks darker). Pattern: about 100 marks across the short side " ++
            "of the workpiece.") catch return;
        if (s.params.kind.usesCenter()) w.writeAll(" The center goes to the part with the most detail.") catch return;
    }
    w.writeByte(0) catch return;
    const kind_label = settings.field(.kind).opts[@intFromEnum(s.params.kind)].label;
    const m = settings.openBox(st.zfmt("Suggested settings: {s}", .{kind_label}), @ptrCast(text.written().ptr)) orelse return;
    refs_apply = null;
    if (n > 0) {
        const apply = lv.lv_msgbox_add_footer_button(m, "Apply");
        _ = lv.lv_obj_add_event_cb(apply, onApplySuggestion, lv.LV_EVENT_CLICKED, null);
        refs_apply = apply;
    }
}

fn onApplySuggestion(_: ?*lv.lv_event_t) callconv(.c) void {
    applySuggestion();
}

pub fn applySuggestion() void {
    const s = suggestion orelse return;
    var changes: [16]Change = undefined;
    const n = suggestedChanges(&s, &changes);
    for (changes[0..n]) |c| vals.set(c.id, c.text.get());
    suggestion = null;
    refs_apply = null;
    _ = settings.closeHelp();
    compute();
    refresh();
    setStatus("Suggested settings applied", .{});
}

/// A button of the settings panel.
pub fn action(id: Id) void {
    refitView();
    switch (id) {
        .fit => fitPicture(),
        else => return,
    }
    compute();
    refresh();
}

// ---------------------------------------------------------------------------
// Dragging the picture under the window

const Drag = struct {
    on: bool = false,
    start: lv.lv_point_t = .{ .x = 0, .y = 0 },
    /// the picture's center at the start (mm, y up)
    ix: f64 = 0,
    iy: f64 = 0,
    /// the view while dragging (the Picture page's view must not move)
    view: views.View = .{ .sc = 1, .ox = 0, .oy = 0 },
    /// the pointer moved since the picture was last drawn
    pending: bool = false,
    last: lv.lv_point_t = .{ .x = 0, .y = 0 },
    /// Ctrl was held: the frame (workpiece) moves over the picture
    frame: bool = false,
};
pub var drag: Drag = .{};

/// Ctrl (Cmd on macOS) was held when the mouse button went down (main.zig)
pub var ctrl_held = false;

/// The picture's center (relative to the frame) while dragging to the
/// pointer at pt. Moving the frame over the picture moves the picture the
/// other way relative to the frame.
fn dragCenter(pt: lv.lv_point_t) [2]f64 {
    const s: f64 = if (drag.frame) -1 else 1;
    const dx = s * @as(f64, @floatFromInt(pt.x - drag.start.x)) / drag.view.sc;
    const dy = s * @as(f64, @floatFromInt(pt.y - drag.start.y)) / drag.view.sc;
    // whole tenths of a mm, like a typed value
    return .{ fmt.roundHalfUp(10 * (drag.ix + dx)) / 10, fmt.roundHalfUp(10 * (drag.iy - dy)) / 10 };
}

/// The view while dragging with the picture's center at c: when the frame
/// is dragged, the view moves with it so the picture stays put on screen.
fn dragView(c: [2]f64) views.View {
    var v = drag.view;
    if (drag.frame) {
        v.ox += (drag.ix - c[0]) * v.sc;
        v.oy += (c[1] - drag.iy) * v.sc;
    }
    return v;
}

/// Draws the picture at the pointer's last place (about 60 times a second).
/// Only the picture is drawn while it moves; gray tones and halftone are
/// computed when it is let go.
fn onDragTimer(_: ?*lv.lv_timer_t) callconv(.c) void {
    drawDragNow();
}

/// Draws a pending drag move now (also for the in-app test).
pub fn drawDragNow() void {
    if (wheel_pending and canvas.obj != null) {
        wheel_pending = false;
        syncPictureHeight();
        settings.sync(&vals);
        updateInfo() catch {};
        views.cache_margin = false;
        render();
        views.cache_margin = true;
    }
    if (!drag.on or !drag.pending or canvas.obj == null) return;
    drag.pending = false;
    const c = dragCenter(drag.last);
    var pl = placement();
    pl.ix = c[0];
    pl.iy = c[1];
    const size = workpiece();
    views.drawPicture(gpa, &canvas, dragView(c), &picture, size[0], size[1], pl, true) catch return;
    canvas.invalidate();
}

fn onDrag(e: ?*lv.lv_event_t) callconv(.c) void {
    var pt: lv.lv_point_t = undefined;
    lv.lv_indev_get_point(lv.lv_indev_active(), &pt);
    switch (lv.lv_event_get_code(e)) {
        lv.LV_EVENT_PRESSED => {
            // the part to engrave is chosen on the Picture page only
            if (page != .picture) return;
            const v = views.last_view orelse return;
            drag = .{ .on = true, .start = pt, .last = pt, .ix = vals.num(.ix), .iy = vals.num(.iy), .view = v, .frame = ctrl_held };
        },
        lv.LV_EVENT_PRESSING => {
            if (!drag.on) return;
            // The mouse sends many more moves than the screen shows frames:
            // only the last one is drawn, by the drag timer.
            if (pt.x != drag.last.x or pt.y != drag.last.y) {
                drag.last = pt;
                drag.pending = true;
            }
        },
        else => { // released or lost
            if (!drag.on) return;
            drag.on = false;
            drag.pending = false;
            const c = dragCenter(pt);
            if (c[0] == vals.num(.ix) and c[1] == vals.num(.iy)) return render();
            vals.setNum(.ix, c[0]);
            vals.setNum(.iy, c[1]);
            // the frame stays where it was dropped
            if (drag.frame) pic_view = dragView(c);
            compute();
            refresh();
        },
    }
}

// ---------------------------------------------------------------------------
// Picture

pub fn choosePicture() void {
    dialogs.start(.open_picture, null);
}

/// Loads a picture; the settings stay as they are.
pub fn openPicturePath(path: []const u8) void {
    refitView();
    var p = Picture.load(gpa, io, path) catch |e| {
        setStatus("Cannot open the picture: {s}", .{switch (e) {
            error.CannotDecode => "not a supported picture",
            error.FileNotFound => "file not found",
            else => @errorName(e),
        }});
        return;
    };
    picture.deinit(gpa);
    picture = p;
    p = undefined;
    picture_name.set(std.fs.path.basename(path));
    forgetLuminance();
    // the window stays; the new picture fills it
    fitPicture();
    setStatus("", .{});
    compute();
    updatePictureLabel();
    refresh();
}

fn updatePictureLabel() void {
    const l = settings.picture_label orelse return;
    const name = picture_name.get();
    lv.lv_label_set_text(l, st.zfmt("{s} ({d} × {d} px)", .{ if (name.len == 0) "Sample picture" else name, picture.w, picture.h }));
}

// ---------------------------------------------------------------------------
// Saving

pub fn chooseSave(kind: FileKind) void {
    if (geom == null) return;
    pending_save = kind;
    dialogs.start(if (kind == .svg) .save_svg else .save_gcode, kind.suggested());
}

/// The content of a file.
pub fn content(kind: FileKind) ![]u8 {
    const g = &(geom orelse return error.NothingComputed);
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    switch (kind) {
        .svg => try output.writeSvg(&out.writer, g),
        .laser => _ = try output.writeLaserGcode(&out.writer, g, laserParams()),
        .vbit => _ = try output.writeVBitGcode(&out.writer, g, vbitParams()),
    }
    return out.toOwnedSlice();
}

/// Writes the file; the extension is added when the name has none.
pub fn saveAs(kind: FileKind, path: []const u8) void {
    saveInner(kind, path) catch |e| return setStatus("Cannot save: {s}", .{@errorName(e)});
}

fn saveInner(kind: FileKind, path: []const u8) !void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const has_ext = std.fs.path.extension(path).len > 0;
    const full = if (has_ext) path else try std.fmt.bufPrint(&buf, "{s}{s}", .{ path, kind.ext() });
    const data = try content(kind);
    defer gpa.free(data);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = full, .data = data });
    setStatus("Saved {s}", .{std.fs.path.basename(full)});
}

// ---------------------------------------------------------------------------
// Zooming the picture with the mouse wheel

/// When the gray tones and the halftone are computed after zooming (ms,
/// `nowMs`): only once the wheel has stopped, since each takes a moment.
var compute_due: ?i64 = null;
const compute_delay_ms = 300;

fn nowMs() i64 {
    return std.Io.Clock.awake.now(io).toMilliseconds();
}

/// The wheel turned by `steps` with the pointer at (x, y) (screen pixels).
/// On the Picture page over the drawing it zooms the picture (changes its
/// width), keeping the point under the pointer in place; with Ctrl
/// (`workpiece_zoom`) it changes the size of the workpiece instead, keeping
/// its proportion and the picture point under the pointer at the same place
/// in the frame. Returns false when the wheel is not for the picture.
pub fn wheel(x: i32, y: i32, steps: f32, workpiece_zoom: bool) bool {
    if (page != .picture or canvas.obj == null or drag.on or steps == 0) return false;
    // a window (Help, a help box) or an open list is over the drawing
    if (lv.lv_obj_get_child_count(lv.lv_layer_top()) > 0) return false;
    var area: lv.lv_area_t = undefined;
    lv.lv_obj_get_coords(canvas.obj, &area);
    if (x < area.x1 or x > area.x2 or y < area.y1 or y > area.y2) return false;
    const v = views.last_view orelse return false;
    const size = workpiece();
    const pl = placement();
    // 10 % per step; in tenths of a mm like a typed width
    const f = std.math.pow(f64, 1.1, steps);
    if (workpiece_zoom) {
        zoomWorkpiece(v, size, pl, f, x - area.x1, y - area.y1);
        wheel_pending = true;
        compute_due = nowMs() + compute_delay_ms;
        return true;
    }
    const iw = std.math.clamp(fmt.roundHalfUp(10 * pl.iw * f) / 10, 1, 100000);
    const k = iw / pl.iw;
    // the point under the pointer (workpiece mm) and the picture's center
    const mx = (@as(f64, @floatFromInt(x - area.x1)) - v.ox) / v.sc;
    const my = (@as(f64, @floatFromInt(y - area.y1)) - v.oy) / v.sc;
    const cx = size[0] / 2 + pl.ix;
    const cy = size[1] / 2 - pl.iy;
    vals.setNum(.iw, iw);
    vals.setNum(.ix, fmt.roundHalfUp(10 * (mx + (cx - mx) * k - size[0] / 2)) / 10);
    vals.setNum(.iy, fmt.roundHalfUp(10 * (size[1] / 2 - (my + (cy - my) * k))) / 10);
    // drawn by the drag timer: a fast spin is drawn once per frame
    wheel_pending = true;
    compute_due = nowMs() + compute_delay_ms;
    return true;
}

/// Ctrl + wheel: the workpiece grows by about f around the pointer (canvas
/// pixel px, py); the picture keeps its size and place in mm.
fn zoomWorkpiece(v: views.View, size: [2]f64, pl: views.Placement, f: f64, px: i32, py: i32) void {
    const wf = settings.field(.width);
    const hf = settings.field(.height);
    // within the size limits of both fields, the proportion kept
    const lo = @max(wf.min.? / size[0], hf.min.? / size[1]);
    const hi = @min(wf.max.? / size[0], hf.max.? / size[1]);
    const W = fmt.roundHalfUp(10 * size[0] * std.math.clamp(f, lo, hi)) / 10;
    const H = fmt.roundHalfUp(10 * W * size[1] / size[0]) / 10;
    const k = W / size[0];
    if (k == 1) return;
    // the point under the pointer (workpiece mm) keeps its place in the
    // frame (it moves to k times its distance from the corner); the picture
    // keeps its place relative to that point
    const mx = (@as(f64, @floatFromInt(px)) - v.ox) / v.sc;
    const my = (@as(f64, @floatFromInt(py)) - v.oy) / v.sc;
    const cx = size[0] / 2 + pl.ix + mx * (k - 1);
    const cy = size[1] / 2 - pl.iy + my * (k - 1);
    vals.setNum(.width, W);
    vals.setNum(.height, H);
    vals.setNum(.ix, fmt.roundHalfUp(10 * (cx - W / 2)) / 10);
    vals.setNum(.iy, fmt.roundHalfUp(10 * (H / 2 - cy)) / 10);
    // the view keeps its scale: the frame grows on screen around the
    // pointer and the picture stays where it is
    if (pic_view) |*pv| {
        pv.ox += mx * v.sc * (1 - k);
        pv.oy += my * v.sc * (1 - k);
    }
}

/// The wheel changed the picture since it was last drawn
var wheel_pending = false;

/// Computes now what the wheel left for later (for the in-app test).
pub fn finishPending() void {
    if (compute_due == null) return;
    compute_due = null;
    compute();
    refresh();
}

fn onTimer(_: ?*lv.lv_timer_t) callconv(.c) void {
    if (compute_due) |due| if (nowMs() >= due) finishPending();
    // The drawing area changed size (window, settings panel, information): draw again
    if (view_box != null and canvas.obj != null) {
        const w = lv.lv_obj_get_content_width(view_box);
        const h = lv.lv_obj_get_content_height(view_box);
        if (w > 0 and h > 0 and (w != drawn_for[0] or h != drawn_for[1])) render();
    }
    if (dialogs.poll()) |r| {
        defer if (r.path) |p| gpa.free(p);
        if (r.err) |e| {
            setStatus("Cannot show the file dialog: {s}", .{e});
        } else if (r.path) |p| switch (r.kind) {
            .open_picture => openPicturePath(p),
            .save_svg, .save_gcode => saveAs(pending_save, p),
        };
    }
}
