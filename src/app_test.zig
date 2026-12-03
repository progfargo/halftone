//! In-app test (HALFTONE_TEST=1). Input goes through the same paths as real
//! use (pointer and keypad indevs); nothing is sent to the X server.
//!
//!   HALFTONE_TEST=1 SDL_VIDEO_DRIVER=offscreen HALFTONE_TEST_DIR=<tmp> \
//!   [HALFTONE_SHOT=<dir>] ./zig-out/bin/halftone
//!
//! Prints "test: ok" at the end. HALFTONE_SHOT saves screenshots (BMP).
//!
//! HALFTONE_SAMPLES=<dir> instead saves the README pictures (BMP): the
//! Halftone page, and the halftone of the sample picture for every pattern
//! with its suggested settings.

const std = @import("std");
const Io = std.Io;
const sdl = @import("sdl3");
const lv = @import("lvgl");
const ui = @import("ui");
const main = @import("main.zig");
const app = ui.app;
const core = ui.core;

var gpa: std.mem.Allocator = undefined;
var io: Io = undefined;
var dir: []const u8 = "";

fn settle() void {
    _ = lv.lv_timer_handler();
    lv.lv_refr_now(main.display);
}

fn tap(obj: ?*lv.lv_obj_t) !void {
    const o = obj orelse return error.TestObjectMissing;
    lv.lv_obj_scroll_to_view_recursive(o, false);
    lv.lv_obj_update_layout(lv.lv_screen_active());
    var area: lv.lv_area_t = undefined;
    lv.lv_obj_get_coords(o, &area);
    main.mouse_x = @divTrunc(area.x1 + area.x2, 2);
    main.mouse_y = @divTrunc(area.y1 + area.y2, 2);
    main.mouse_down = true;
    lv.lv_indev_read(main.pointer);
    main.mouse_down = false;
    lv.lv_indev_read(main.pointer);
    settle();
}

/// Presses on the middle of an object, moves by (dx, dy) in steps and releases.
fn dragBy(obj: ?*lv.lv_obj_t, dx: i32, dy: i32) !void {
    const o = obj orelse return error.TestObjectMissing;
    var area: lv.lv_area_t = undefined;
    lv.lv_obj_get_coords(o, &area);
    const x0 = @divTrunc(area.x1 + area.x2, 2);
    const y0 = @divTrunc(area.y1 + area.y2, 2);
    main.mouse_x = x0;
    main.mouse_y = y0;
    main.mouse_down = true;
    lv.lv_indev_read(main.pointer);
    for (1..7) |i| {
        main.mouse_x = x0 + @divTrunc(dx * @as(i32, @intCast(i)), 6);
        main.mouse_y = y0 + @divTrunc(dy * @as(i32, @intCast(i)), 6);
        lv.lv_indev_read(main.pointer);
    }
    main.mouse_down = false;
    lv.lv_indev_read(main.pointer);
    settle();
}

/// Drags the canvas by (dx, dy) with one pointer step per pixel, as a real
/// mouse sends them, and prints how long one step takes.
fn timedDrag(dx: i32, dy: i32) !void {
    const o = app.canvas.obj orelse return error.TestObjectMissing;
    var area: lv.lv_area_t = undefined;
    lv.lv_obj_get_coords(o, &area);
    const x0 = @divTrunc(area.x1 + area.x2, 2);
    const y0 = @divTrunc(area.y1 + area.y2, 2);
    main.mouse_x = x0;
    main.mouse_y = y0;
    main.mouse_down = true;
    lv.lv_indev_read(main.pointer);
    const n: i32 = 60;
    const t0 = Io.Clock.awake.now(io);
    var i: i32 = 1;
    while (i <= n) : (i += 1) {
        main.mouse_x = x0 + @divTrunc(dx * i, n);
        main.mouse_y = y0 + @divTrunc(dy * i, n);
        lv.lv_indev_read(main.pointer);
        // one frame: the drag timer draws the picture, LVGL the window
        app.drawDragNow();
        settle();
    }
    const t1 = Io.Clock.awake.now(io);
    main.mouse_down = false;
    lv.lv_indev_read(main.pointer);
    settle();
    const ms = @as(f64, @floatFromInt(t0.durationTo(t1).nanoseconds)) / 1e6;
    std.debug.print("test: drag frame {d:.1} ms\n", .{ms / @as(f64, @floatFromInt(n))});
}

/// Where workpiece point (x, y) mm falls on the picture (0..1 across it)
fn pictureFraction(x: f64, y: f64) [2]f64 {
    const pl = app.placement();
    const size = app.workpiece();
    return .{ (x - pl.left(size[0])) / pl.iw, (y - pl.top(size[1])) / pl.ih };
}

fn shot(name: []const u8) void {
    const d = sdl.SDL_getenv("HALFTONE_SHOT") orelse return;
    settle();
    var buf: [512]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&buf, "{s}/{s}.bmp", .{ std.mem.span(d), name }, 0) catch return;
    const surf = sdl.SDL_CreateSurfaceFrom(main.frame_w, main.frame_h, sdl.SDL_PIXELFORMAT_XRGB8888, main.frame.ptr, main.frame_w * 4) orelse return;
    defer sdl.SDL_DestroySurface(surf);
    _ = sdl.SDL_SaveBMP(surf, path.ptr);
}

/// Saves the window, or only the part under `obj`, as a BMP in `dir_`.
fn saveBmp(dir_: []const u8, name: []const u8, obj: ?*lv.lv_obj_t) !void {
    settle();
    var x: i32 = 0;
    var y: i32 = 0;
    var w: i32 = main.frame_w;
    var h: i32 = main.frame_h;
    if (obj) |o| {
        var area: lv.lv_area_t = undefined;
        lv.lv_obj_get_coords(o, &area);
        x = @max(0, area.x1);
        y = @max(0, area.y1);
        w = @min(main.frame_w, area.x2 + 1) - x;
        h = @min(main.frame_h, area.y2 + 1) - y;
    }
    var buf: [512]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buf, "{s}/{s}.bmp", .{ dir_, name }, 0);
    const start: usize = @intCast(y * main.frame_w + x);
    const surf = sdl.SDL_CreateSurfaceFrom(w, h, sdl.SDL_PIXELFORMAT_XRGB8888, @ptrCast(main.frame[start..].ptr), main.frame_w * 4) orelse return error.TestSurface;
    defer sdl.SDL_DestroySurface(surf);
    if (!sdl.SDL_SaveBMP(surf, path.ptr)) return error.TestSaveBmp;
}

/// The README pictures: the Halftone page and every pattern on the sample
/// picture with its suggested settings.
fn samples(out: []const u8) !void {
    try tap(ui.refs.tabs[2]);
    try expect(app.page == .halftone, "Halftone tab");
    for (std.enums.values(core.pattern.Kind), 0..) |k, i| {
        try choose(control(.kind), @intCast(i));
        try tap(ui.refs.suggest_btn);
        if (app.refs_apply != null) try tap(app.refs_apply) else _ = ui.back();
        try expect(ui.settings.help_box == null and app.patternParams().kind == k, "suggested settings applied");
        if (k == .dots) try saveBmp(out, "halftone_page", null);
        var name: [32]u8 = undefined;
        try saveBmp(out, try std.fmt.bufPrint(&name, "sample_{s}", .{@tagName(k)}), app.canvas.obj);
        std.debug.print("test: sample {s}\n", .{@tagName(k)});
    }
}

fn expect(ok: bool, comptime what: []const u8) !void {
    if (!ok) {
        std.debug.print("test: FAILED: {s}\n", .{what});
        return error.TestFailed;
    }
}

/// Replaces a text field's content by typing, then presses Enter.
fn typeInto(ta: ?*lv.lv_obj_t, text: []const u8) !void {
    try tap(ta);
    lv.lv_textarea_set_text(ta, "");
    main.typeText(text);
    main.pushKey(lv.LV_KEY_ENTER);
    main.flushKeys();
    settle();
}

fn choose(dd: ?*lv.lv_obj_t, index: u32) !void {
    if (dd == null) return error.TestObjectMissing;
    lv.lv_dropdown_set_selected(dd, index);
    _ = lv.lv_obj_send_event(dd, lv.LV_EVENT_VALUE_CHANGED, null);
    settle();
}

fn control(id: ui.settings.Id) ?*lv.lv_obj_t {
    return ui.settings.controls.get(id);
}

fn isVisible(id: ui.settings.Id) bool {
    const r = ui.settings.rows.get(id) orelse return false;
    return !lv.lv_obj_is_hidden(r);
}

fn geom() *const core.pattern.Geometry {
    return &app.geom.?;
}

/// Saves a file (as after the save dialog) and reads it back.
fn saveAndRead(kind: app.FileKind, name: []const u8) ![]u8 {
    var buf: [512]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, name });
    app.saveAs(kind, path);
    if (!std.mem.startsWith(u8, app.status_text, "Saved")) {
        std.debug.print("test: save failed: {s}\n", .{app.status_text});
        return error.TestSaveFailed;
    }
    var full_buf: [512]u8 = undefined;
    const full = if (std.fs.path.extension(path).len > 0) path else try std.fmt.bufPrint(&full_buf, "{s}{s}", .{ path, kind.ext() });
    return Io.Dir.cwd().readFileAlloc(io, full, gpa, .limited(200 * 1024 * 1024));
}

pub fn run(allocator: std.mem.Allocator, io_: Io) !void {
    gpa = allocator;
    io = io_;
    dir = if (sdl.SDL_getenv("HALFTONE_TEST_DIR")) |d| std.mem.span(d) else return error.SetHalftoneTestDir;
    const cwd = Io.Dir.cwd();
    cwd.deleteTree(io, dir) catch {};
    try cwd.createDirPath(io, dir);

    settle();
    if (sdl.SDL_getenv("HALFTONE_SAMPLES")) |d| {
        try samples(std.mem.span(d));
        std.debug.print("test: ok\n", .{});
        return;
    }
    try expect(app.page == .picture, "opens on the picture");
    try expect(control(.iw) != null and control(.width) != null and control(.kind) == null, "Picture page: picture and workpiece settings only");
    try expect(app.geom != null and geom().dots.items.len > 1000, "sample picture has dots");
    std.debug.print("test: sample picture computed in {d} ms\n", .{app.compute_ms});
    shot("01_picture");

    // --- The workpiece is a window over the picture ---
    {
        const pl = app.placement();
        const size = app.workpiece();
        try expect(size[0] == 200 and size[1] == 250, "workpiece size from the settings");
        try expect(pl.ix == 0 and pl.iy == 0 and pl.iw >= size[0] and pl.ih >= size[1] - 0.1, "picture fills the window");
        // drag right and up: the picture's center moves the same way
        const g0 = app.gray.?.px[app.gray.?.px.len / 2];
        const sc = ui.views.last_view.?.sc;
        try timedDrag(60, -40);
        const want_x = @round(10 * 60 / sc) / 10;
        const want_y = @round(10 * 40 / sc) / 10;
        try expect(@abs(app.placement().ix - want_x) < 0.11 and @abs(app.placement().iy - want_y) < 0.11, "picture dragged");
        try expect(app.gray.?.px[app.gray.?.px.len / 2] != g0, "gray tones follow the picture");
        try expect(ui.views.last_view.?.sc == sc, "the window stays put");
        shot("01_picture_dragged");
        // a press without moving changes nothing
        try dragBy(app.canvas.obj, 0, 0);
        try expect(@abs(app.placement().ix - want_x) < 0.11, "click does not move");
        // the picture larger: a part of it fills the window
        try typeInto(control(.iw), "600");
        try expect(app.placement().iw == 600, "picture width typed");
        const ih = app.placement().ih;
        try expect(app.vals.num(.ih) == @round(10 * ih) / 10, "height follows the width");
        const shown = std.mem.span(lv.lv_label_get_text(control(.ih)));
        try expect(std.mem.eql(u8, shown, app.vals.get(.ih)), "height shown, not typed");
        shot("01_picture_zoomed");
        try tap(control(.fit));
        try expect(app.placement().ix == 0 and app.placement().iw < 600, "Fill the workpiece");

        // the mouse wheel zooms the picture around the pointer
        var area: lv.lv_area_t = undefined;
        lv.lv_obj_get_coords(app.canvas.obj, &area);
        const v = ui.views.last_view.?;
        const px = area.x1 + @as(i32, @intFromFloat(v.ox + 50 * v.sc)); // 50 mm, 60 mm into the workpiece
        const py = area.y1 + @as(i32, @intFromFloat(v.oy + 60 * v.sc));
        const w0 = app.placement().iw;
        const g1 = app.gray.?.px[app.gray.?.px.len / 2];
        // the picture point under the pointer, as a fraction of the picture
        const before = pictureFraction(50, 60);
        const t0 = Io.Clock.awake.now(io);
        try expect(app.wheel(px, py, 3, false), "wheel over the picture");
        app.drawDragNow();
        settle();
        const t1 = Io.Clock.awake.now(io);
        std.debug.print("test: wheel step {d} ms\n", .{@divTrunc(t0.durationTo(t1).nanoseconds, std.time.ns_per_ms)});
        try expect(@abs(app.placement().iw - w0 * 1.331) < 0.1, "zoomed in 3 steps");
        const after = pictureFraction(50, 60);
        try expect(@abs(after[0] - before[0]) < 0.005 and @abs(after[1] - before[1]) < 0.005, "the point under the pointer stays");
        try expect(app.gray.?.px[app.gray.?.px.len / 2] == g1, "computed only when the wheel stops");
        app.finishPending();
        try expect(app.gray.?.px[app.gray.?.px.len / 2] != g1, "computed after the wheel");
        shot("01_picture_wheel");
        try expect(app.wheel(px, py, -3, false) and @abs(app.placement().iw - w0) < 0.3, "zoomed out again");
        try expect(!app.wheel(area.x1 - 5, py, 1, false), "wheel outside the drawing scrolls");
        ui.help.show();
        try expect(!app.wheel(px, py, 1, false), "wheel over the Help window scrolls it");
        _ = ui.help.close();
        settle();
        app.finishPending();

        // Ctrl + wheel: the workpiece grows, its proportion kept; the picture
        // point under the pointer stays at the same place in the frame
        {
            const size0 = app.workpiece();
            const v1 = ui.views.last_view.?;
            const qx = area.x1 + @as(i32, @intFromFloat(v1.ox + 50 * v1.sc));
            const qy = area.y1 + @as(i32, @intFromFloat(v1.oy + 60 * v1.sc));
            const pic_pt = pictureFraction(50, 60);
            const iw0 = app.placement().iw;
            // the picture's place on screen before
            const pl0 = app.placement();
            const pic_x0 = v1.X(pl0.left(size0[0]));
            const pic_y0 = v1.Y(pl0.top(size0[1]));
            try expect(app.wheel(qx, qy, 2, true), "Ctrl + wheel over the picture");
            app.drawDragNow();
            {
                // on screen: the picture stays, the frame grows
                const v2 = ui.views.last_view.?;
                const s1 = app.workpiece();
                const pl1 = app.placement();
                try expect(v2.sc == v1.sc, "same scale: the picture keeps its size on screen");
                try expect(@abs(v2.X(pl1.left(s1[0])) - pic_x0) < 1 and @abs(v2.Y(pl1.top(s1[1])) - pic_y0) < 1, "the picture stays in place on screen");
                try expect(@abs(s1[0] * v2.sc - size0[0] * v1.sc * 1.21) < 2, "the frame grew on screen");
            }
            const size1 = app.workpiece();
            try expect(@abs(size1[0] - size0[0] * 1.21) < 0.1 and @abs(size1[1] / size1[0] - size0[1] / size0[0]) < 0.001, "workpiece grew, proportion kept");
            try expect(app.placement().iw == iw0, "picture size kept");
            const k = size1[0] / size0[0];
            const moved = pictureFraction(50 * k, 60 * k);
            try expect(@abs(moved[0] - pic_pt[0]) < 0.003 and @abs(moved[1] - pic_pt[1]) < 0.003, "the picture point under the pointer stays in place in the frame");
            app.finishPending();
            try expect(app.gray.?.width == size1[0] and app.geom.?.height == size1[1], "computed for the new size");
            shot("01_workpiece_wheel");
            try expect(app.wheel(qx, qy, -2, true), "Ctrl + wheel back");
            app.finishPending();
            try expect(@abs(app.workpiece()[0] - size0[0]) < 0.3, "workpiece size back");
            try typeInto(control(.width), "200");
            try typeInto(control(.height), "250");
        }

        // Ctrl + drag: the frame moves over the picture, the picture stays on screen
        {
            const v1 = ui.views.last_view.?;
            const size1 = app.workpiece();
            const pl1 = app.placement();
            const pic_x = v1.X(pl1.left(size1[0]));
            const pic_y = v1.Y(pl1.top(size1[1]));
            app.ctrl_held = true;
            try dragBy(app.canvas.obj, 60, 30);
            app.ctrl_held = false;
            const v2 = ui.views.last_view.?;
            const pl2 = app.placement();
            try expect(@abs(pl2.ix - (pl1.ix - 60 / v1.sc)) < 0.11 and @abs(pl2.iy - (pl1.iy + 30 / v1.sc)) < 0.11, "Ctrl + drag moved the frame");
            try expect(@abs(v2.X(pl2.left(size1[0])) - pic_x) < 1 and @abs(v2.Y(pl2.top(size1[1])) - pic_y) < 1, "the picture stays on screen");
            try expect(@abs(v2.ox - (v1.ox + 60)) < 1 and @abs(v2.oy - (v1.oy + 30)) < 1, "the frame stays where it was dropped");
            shot("01_frame_dragged");
        }
        try tap(control(.fit));
    }
    try tap(ui.refs.tabs[1]);
    try expect(app.page == .gray, "Gray tones tab");
    shot("02_gray");

    // --- Gray tones: contrast changes the tones ---
    const g0 = app.gray.?.px[app.gray.?.px.len / 2];
    try typeInto(control(.contrast), "0.5");
    try expect(app.vals.num(.contrast) == 0.5, "contrast typed");
    try expect(app.gray.?.px[app.gray.?.px.len / 2] != g0, "gray tones changed");
    shot("02_gray_contrast");
    try typeInto(control(.contrast), "7");
    try expect(app.vals.num(.contrast) == 0.99, "contrast kept within its limits");
    try typeInto(control(.contrast), "0");

    // --- Every pattern ---
    try tap(ui.refs.tabs[2]);
    try expect(app.page == .halftone, "Halftone tab");
    try expect(control(.kind) != null and control(.iw) == null, "Halftone page: its own settings");
    shot("03_halftone_dots");
    // the picture is moved on the Picture page only
    {
        const ix0 = app.placement().ix;
        try dragBy(app.canvas.obj, -30, 0);
        try expect(app.placement().ix == ix0, "no drag on the halftone");
    }
    const kinds = std.enums.values(core.pattern.Kind);
    for (kinds, 0..) |k, i| {
        try choose(control(.kind), @intCast(i));
        try expect(app.patternParams().kind == k, "pattern chosen");
        const s = geom().stats();
        if (k == .dots) try expect(s.dots > 1000 and s.paths == 0, "dots") else try expect(s.paths > 10 and s.length > 1000, "lines");
        try expect(isVisible(.angle) == k.usesAngle(), "angle shown for grids and lines");
        try expect(isVisible(.cx) == k.usesCenter(), "center shown for circles and spiral");
        try expect(isVisible(.wave_amp) == (k == .wavy), "wave settings for wavy lines");
        try expect(isVisible(.hatch_layers) == (k == .hatch), "layers for crosshatch");
        try expect(isVisible(.squiggle_wave) == (k == .squiggle) and isVisible(.fill) == (k != .squiggle), "squiggle: its own line width and wave");
        var name: [32]u8 = undefined;
        shot(std.fmt.bufPrint(&name, "04_{s}", .{@tagName(k)}) catch "04");
    }

    // --- Crosshatch: layers and line width ---
    {
        try choose(control(.kind), 5);
        try choose(control(.hatch_layers), 0); // 2 layers
        const len2 = geom().stats().length;
        try choose(control(.hatch_layers), 2); // 4 layers
        try expect(app.patternParams().hatch_layers == 4 and geom().stats().length > len2, "more layers, more lines");
        shot("04_hatch_4_layers");
        try expect(app.patternParams().hatch_same_width, "same width by default");
        try choose(control(.hatch_width), 1);
        try expect(!app.patternParams().hatch_same_width, "width grows with the tone");
        shot("04_hatch_tone_width");
        try choose(control(.hatch_width), 0);
        try choose(control(.hatch_layers), 1);
    }

    // --- Squiggle: shorter waves, more line ---
    {
        try choose(control(.kind), 6);
        const len1 = geom().stats().length;
        try typeInto(control(.squiggle_wave), "0.5");
        try expect(app.patternParams().squiggle_wave == 0.5 and geom().stats().length > len1, "shorter waves, more line");
        shot("04_squiggle_short_waves");
        try typeInto(control(.squiggle_wave), "1");
    }

    // --- Pattern settings ---
    try choose(control(.kind), 3); // concentric circles
    const len0 = geom().stats().length;
    try typeInto(control(.pitch), "4");
    try expect(app.patternParams().pitch == 4 and geom().stats().length < len0 * 0.7, "wider pitch, fewer circles");
    try typeInto(control(.cx), "30");
    try expect(app.patternParams().cx == 30, "center moved");
    shot("05_rings_moved");
    try typeInto(control(.cx), "abc");
    try expect(app.patternParams().cx == 30, "not a number: value kept");

    // --- Workpiece size ---
    try tap(ui.refs.tabs[0]);
    try typeInto(control(.width), "120");
    try typeInto(control(.height), "60");
    const size = app.workpiece();
    try expect(size[0] == 120 and size[1] == 60 and geom().width == 120 and geom().height == 60, "window size typed");
    try tap(ui.refs.tabs[2]);

    // --- Invert ---
    const cov0 = geom().stats().coverage;
    try tap(ui.refs.tabs[1]);
    try tap(control(.invert));
    try expect(app.vals.flag(.invert) and @abs(geom().stats().coverage - cov0) > 0.05, "invert changes the engraving");
    try tap(control(.invert));
    try tap(ui.refs.tabs[2]);

    // --- A picture from a file ---
    {
        var path_buf: [512]u8 = undefined;
        const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/picture.bmp", .{dir}, 0);
        const surf = sdl.SDL_CreateSurface(40, 20, sdl.SDL_PIXELFORMAT_XRGB8888) orelse return error.TestSurface;
        defer sdl.SDL_DestroySurface(surf);
        _ = sdl.SDL_FillSurfaceRect(surf, null, 0xFFFFFF);
        var r: sdl.SDL_Rect = .{ .x = 10, .y = 5, .w = 20, .h = 10 };
        _ = sdl.SDL_FillSurfaceRect(surf, &r, 0x000000);
        if (!sdl.SDL_SaveBMP(surf, path.ptr)) return error.TestSaveBmp;
        app.openPicturePath(path);
        settle();
        try expect(std.mem.eql(u8, app.picture_name.get(), "picture.bmp") and app.picture.w == 40, "picture loaded");
        try expect(app.workpiece()[1] == 60 and app.placement().iw == 120, "the window stays, the new picture fills it");
        // black only in the middle: nothing engraved near the corners
        for (geom().pts.items) |q| {
            if (q.x < 20 and q.y < 10) return expect(false, "white corner left plain");
        }
        shot("06_picture_file");
        app.openPicturePath("no/such/file.png");
        try expect(std.mem.startsWith(u8, app.status_text, "Cannot open the picture"), "missing file reported");
    }

    // --- Files ---
    {
        const svg = try saveAndRead(.svg, "out.svg");
        defer gpa.free(svg);
        try expect(std.mem.indexOf(u8, svg, "width=\"120.000mm\" height=\"60.000mm\"") != null, "SVG at actual size");
        try expect(std.mem.count(u8, svg, "<path ") == geom().pathCount(), "SVG has every line");
    }
    {
        const g = try saveAndRead(.laser, "laser");
        defer gpa.free(g);
        try expect(std.mem.startsWith(u8, g, "; Halftone, laser") and std.mem.indexOf(u8, g, "M4 S0") != null, "laser G-code (extension added)");
        try expect(std.mem.endsWith(u8, g, "M2\n"), "laser G-code ends");
        try expect(std.mem.eql(u8, app.status_text, "Saved laser.gcode"), "saved message");
    }
    {
        const g = try saveAndRead(.vbit, "vbit.nc");
        defer gpa.free(g);
        try expect(std.mem.startsWith(u8, g, "; Halftone, V-bit") and std.mem.indexOf(u8, g, "M3 S18000") != null, "V-bit G-code");
    }
    shot("07_saved");

    // --- Dots on the file picture, V-bit depth limit warning ---
    try choose(control(.kind), 0);
    try typeInto(control(.pitch), "2");
    try expect(core.output.estimateVBit(geom(), app.vbitParams()).limited == 0, "90 degree bit: within the deepest cut");
    try typeInto(control(.max_depth), "0.5");
    try expect(app.vbitParams().max_depth == 0.5, "deepest cut typed");
    try expect(core.output.estimateVBit(geom(), app.vbitParams()).limited > 0, "dots limited by the depth");
    shot("08_depth_warning");

    // --- Suggested settings ---
    {
        try tap(ui.refs.tabs[2]);
        try choose(control(.kind), 4); // spiral
        try typeInto(control(.pitch), "7");
        try tap(ui.refs.suggest_btn);
        try expect(ui.settings.help_box != null and app.refs_apply != null, "suggestion offered");
        shot("11_suggestion");
        try tap(app.refs_apply);
        try expect(ui.settings.help_box == null, "suggestion box closed");
        try expect(app.vals.num(.pitch) == core.suggest.suggestPitch(app.workpiece()[0], app.workpiece()[1]), "suggested pitch applied");
        try expect(std.mem.eql(u8, app.status_text, "Suggested settings applied"), "applied message");
        // asked again: nothing left to change
        try tap(ui.refs.suggest_btn);
        try expect(ui.settings.help_box != null and app.refs_apply == null, "nothing more to suggest");
        try expect(ui.back(), "Esc closes the suggestion");
        shot("12_spiral_suggested");
        try choose(control(.kind), 0);
    }

    // --- The Help window ---
    try tap(ui.refs.help_btn);
    try expect(ui.help.box != null, "Help opened");
    shot("13_help_window");
    lv.lv_obj_update_layout(lv.lv_layer_top());
    try expect(lv.lv_obj_get_scroll_bottom(ui.help.body_obj) > 0, "Help text scrolls");
    lv.lv_obj_scroll_to_y(ui.help.body_obj, 100000, false);
    shot("13_help_window_end");
    try expect(ui.back() and ui.help.box == null, "Esc closes Help");
    settle();
    try tap(ui.refs.help_btn);
    try expect(ui.help.close() and ui.help.box == null, "Help closed");
    settle();

    // --- Help of a setting ---
    try tap(ui.settings.help_icons.get(.pitch));
    try expect(ui.settings.help_box != null, "help opened");
    shot("10_help");
    try expect(ui.back() and ui.settings.help_box == null, "Esc closes the help");
    try tap(ui.settings.help_icons.get(.kind));
    try expect(ui.settings.help_box != null, "help of the pattern");
    try expect(ui.settings.closeHelp() and ui.settings.help_box == null, "help closed");

    // --- The settings panel opens and closes ---
    const was_open = ui.settingsOpen();
    try tap(ui.refs.settings_btn);
    try expect(ui.settingsOpen() != was_open, "Settings button toggles the panel");
    if (!ui.settingsOpen()) try tap(ui.refs.settings_btn);
    try expect(ui.back() and !ui.settingsOpen(), "Esc closes the panel");
    shot("09_no_panel");
    try tap(ui.refs.settings_btn);

    std.debug.print("test: ok\n", .{});
}
