//! The settings: the table of fields (label, kind, defaults, when each one
//! is shown), their values, and the settings panel built from the table.
//!
//! Values are kept as the text the fields show, so a field shows exactly what
//! the user typed; the calculation reads them as numbers.

const std = @import("std");
const lv = @import("lvgl");
const core = @import("core");
const Kind = core.pattern.Kind;
const st = @import("style.zig");
const dp = st.dp;
const app = @import("app.zig");

pub const Id = enum {
    file,
    iw,
    ih,
    ix,
    iy,
    fit,
    width,
    height,
    brightness,
    contrast,
    gamma,
    invert,
    kind,
    pitch,
    fill,
    angle,
    wave_amp,
    wave_len,
    hatch_layers,
    hatch_width,
    squiggle_width,
    squiggle_wave,
    cx,
    cy,
    min_size,
    beam,
    power,
    s_max,
    laser_feed,
    bit_angle,
    max_depth,
    safe_z,
    travel_z,
    cnc_feed,
    plunge,
    rpm,
};

pub const FieldKind = enum {
    num,
    select,
    check,
    file,
    /// a button that does something (`app.action`)
    button,
    /// computed value, shown read-only
    info,
};

pub const Opt = struct { value: []const u8, label: [:0]const u8 };

/// One setting. `kinds` limits it to some patterns (empty: always shown).
pub const Field = struct {
    id: Id,
    label: [:0]const u8,
    kind: FieldKind = .num,
    min: ?f64 = null,
    max: ?f64 = null,
    opts: []const Opt = &.{},
    kinds: []const Kind = &.{},
    /// what the setting does, shown by the "?" next to it
    help: [:0]const u8 = "",
};

/// A box of settings in the panel, shown on one page.
pub const Group = struct {
    title: [:0]const u8,
    page: app.Page,
    fields: []const Field,
};

const angled: []const Kind = &.{ .dots, .lines, .wavy, .hatch, .squiggle };
/// the patterns whose marks follow the largest mark
const filled: []const Kind = &.{ .dots, .lines, .wavy, .rings, .spiral, .hatch, .maze };
const centered: []const Kind = &.{ .rings, .spiral };

pub const groups = [_]Group{
    .{ .title = "Picture", .page = .picture, .fields = &.{
        .{ .id = .file, .help = "The picture to engrave: PNG, JPEG, BMP, GIF, TGA, PSD or PNM. Colors become gray tones; transparent parts count as white and are not engraved. Ctrl+O opens a picture too.", .label = "Picture", .kind = .file },
        .{ .id = .iw, .help = "How wide the picture is on the plywood, in mm. Its height follows from the picture's proportion. Make it wider than the workpiece to engrave only a part of the picture, then drag the picture to choose that part.", .label = "Width (mm)", .min = 1, .max = 100000 },
        .{ .id = .ih, .help = "The picture's height on the plywood, in mm. It follows from the width and the picture's proportion; change the width to change it.", .label = "Height (mm, from the proportion)", .kind = .info },
        .{ .id = .ix, .help = "Where the middle of the picture is, from the middle of the workpiece, in mm (positive: to the right). Dragging the picture changes it.", .label = "Center x (mm from the middle)" },
        .{ .id = .iy, .help = "Where the middle of the picture is, from the middle of the workpiece, in mm (positive: up). Dragging the picture changes it.", .label = "Center y (mm from the middle, up)" },
        .{ .id = .fit, .help = "Makes the picture just large enough to cover the whole workpiece, and centers it. A newly opened picture is placed this way.", .label = "Fill the workpiece", .kind = .button },
    } },
    .{ .title = "Workpiece (plywood)", .page = .picture, .fields = &.{
        .{ .id = .width, .help = "Width of the area to engrave on the plywood, in mm. It is the frame over the picture: only the part of the picture inside the frame is engraved.", .label = "Width (mm)", .min = 10, .max = 3000 },
        .{ .id = .height, .help = "Height of the area to engrave on the plywood, in mm. It is the frame over the picture: only the part of the picture inside the frame is engraved.", .label = "Height (mm)", .min = 10, .max = 3000 },
    } },
    .{ .title = "Gray tones", .page = .gray, .fields = &.{
        .{ .id = .brightness, .help = "Makes the whole picture lighter (positive) or darker (negative). Lighter means smaller marks and less engraving.", .label = "Brightness (-1 … 1)", .min = -1, .max = 1 },
        .{ .id = .contrast, .help = "Positive values push the tones away from middle gray: darks get darker, lights lighter. Negative values make the picture flatter. Raise it for pictures that look dull on wood.", .label = "Contrast (-1 … 1)", .min = -0.99, .max = 0.99 },
        .{ .id = .gamma, .help = "Changes the middle tones and keeps black and white. Above 1 the middle tones get darker (larger marks), below 1 lighter. Engraved plywood often looks darker than the picture; a gamma below 1 makes up for it.", .label = "Gamma", .min = 0.1, .max = 10 },
        .{ .id = .invert, .help = "Swaps light and dark: the light parts of the picture are engraved instead of the dark ones. For pictures on a dark background, or to engrave a negative.", .label = "Invert (engrave the light parts)", .kind = .check },
    } },
    .{ .title = "Halftone", .page = .halftone, .fields = &.{
        .{ .id = .kind, .help = "The shape of the marks. Dots: round dots on a square grid, their area follows the darkness. Lines: straight parallel lines, their width follows the darkness along them. Wavy lines: the same along a wave. Concentric circles: circles around a center. Spiral: one line winding out from a center. Crosshatch: layers of lines at different angles, more layers where the picture is darker. Squiggle: lines of one width that wave higher and faster where the picture is darker. Maze: the walls of a maze, their width follows the darkness. Below it are the settings of the selected pattern.", .label = "Pattern", .kind = .select, .opts = &.{
            .{ .value = "dots", .label = "Dots" },
            .{ .value = "lines", .label = "Lines" },
            .{ .value = "wavy", .label = "Wavy lines" },
            .{ .value = "rings", .label = "Concentric circles" },
            .{ .value = "spiral", .label = "Spiral" },
            .{ .value = "hatch", .label = "Crosshatch" },
            .{ .value = "squiggle", .label = "Squiggle" },
            .{ .value = "maze", .label = "Maze" },
        } },
        .{ .id = .pitch, .help = "Distance between the dots, lines, circles or spiral turns, in mm; for the squiggle, between the middles of its lines; for the maze, the size of a cell. Smaller shows more detail but takes longer and needs a thinner beam or a finer bit. To start: 1-2 mm for a laser, 2-4 mm for a V-bit.", .label = "Pitch (mm)", .min = 0.2, .max = 50 },
        .{ .id = .fill, .help = "Size of the mark where the picture is black, as a part of the pitch: the dot diameter or the line width. At 1 neighboring marks touch; below 1 a thin line of wood stays between them; above 1 dark areas merge. It is a part of the pitch so the tones stay the same when the pitch changes. Crosshatch: how much of the wood all the layers together engrave where the picture is black (0.9: nine tenths); each layer's lines are thinner.", .label = "Largest mark (× pitch)", .min = 0.05, .max = 1.5, .kinds = filled },
        .{ .id = .angle, .help = "Direction of the dot grid or of the lines, in degrees, counterclockwise. 45 is the classic halftone angle; 0 gives horizontal lines. Crosshatch: the direction of the first layer; the others are turned from it.", .label = "Angle (degrees)", .kinds = angled },
        .{ .id = .wave_amp, .help = "How far the wavy lines swing to each side, in mm.", .label = "Wave height (mm)", .min = 0, .max = 100, .kinds = &.{.wavy} },
        .{ .id = .wave_len, .help = "Length of one wave along the line, in mm.", .label = "Wavelength (mm)", .min = 0.5, .max = 1000, .kinds = &.{.wavy} },
        .{ .id = .hatch_layers, .help = "How many layers of lines there are. Each layer is turned by 180 degrees divided by the number of layers (2 layers: 0 and 90 degrees; 4 layers: 0, 45, 90 and 135). The lightest tones get only the first layer, the darkest all of them. More layers give more steps of tone.", .label = "Layers", .kind = .select, .kinds = &.{.hatch}, .opts = &.{
            .{ .value = "2", .label = "2 layers" },
            .{ .value = "3", .label = "3 layers" },
            .{ .value = "4", .label = "4 layers" },
        } },
        .{ .id = .hatch_width, .help = "Same width: all lines are equally wide, and the tone comes only from the number of layers: the classic engraving look, and with a V-bit every groove is cut at the same depth. Grows with the tone: within each layer the lines get wider with the darkness, for smoother tones.", .label = "Line width", .kind = .select, .kinds = &.{.hatch}, .opts = &.{
            .{ .value = "same", .label = "Same width" },
            .{ .value = "tone", .label = "Grows with the tone" },
        } },
        .{ .id = .squiggle_width, .help = "Width of the line, in mm; it is the same everywhere: the tone comes from how high and how often the line waves. With a V-bit every groove is cut at the same depth. About the beam width for a laser.", .label = "Line width (mm)", .min = 0.05, .max = 10, .kinds = &.{.squiggle} },
        .{ .id = .squiggle_wave, .help = "Length of one wave where the picture is black, in mm. Lighter parts wave less often and less high; where the picture is white the line stops. Shorter waves give darker blacks and more detail, but a longer job. About half the pitch to start.", .label = "Shortest wave (mm)", .min = 0.2, .max = 100, .kinds = &.{.squiggle} },
        .{ .id = .cx, .help = "Middle of the circles or the spiral, from the middle of the workpiece, in mm (positive: to the right). It often looks best on the face or the subject.", .label = "Center x (mm from the middle)", .kinds = centered },
        .{ .id = .cy, .help = "Middle of the circles or the spiral, from the middle of the workpiece, in mm (positive: up). It often looks best on the face or the subject.", .label = "Center y (mm from the middle, up)", .kinds = centered },
        .{ .id = .min_size, .help = "Marks smaller than this (dot diameter or line width, in mm) are left out, so the lightest parts stay plain wood. Set it to about the smallest mark the machine makes: the laser beam width, or what the V-bit cuts at a shallow depth.", .label = "Smallest mark (mm)", .min = 0.01, .max = 10 },
    } },
    .{ .title = "Laser", .page = .halftone, .fields = &.{
        .{ .id = .beam, .help = "Width of the line the laser burns, in mm (often 0.1-0.2 for a diode laser). Dots are filled with circles and wide lines with passes this far apart: too large leaves gaps, too small burns too much.", .label = "Beam width (mm)", .min = 0.02, .max = 2 },
        .{ .id = .power, .help = "Laser power while burning, in percent of full power. Try it on a piece of the same plywood first.", .label = "Power (%)", .min = 0, .max = 100 },
        .{ .id = .s_max, .help = "The S value the controller takes as full power (GRBL setting $30, usually 1000 or 255). The power percent is turned into S with it.", .label = "S at full power ($30)", .min = 1 },
        .{ .id = .laser_feed, .help = "Speed of the laser while burning, in mm per minute. Slower burns darker. Moves between marks run at the machine's rapid speed.", .label = "Speed (mm/min)", .min = 1 },
    } },
    .{ .title = "CNC (V-bit)", .page = .halftone, .fields = &.{
        .{ .id = .bit_angle, .help = "Angle of the V-bit's tip, in degrees (60 and 90 are common). A V-bit cuts as wide as its depth allows: with 90 degrees the width is twice the depth, with 60 about 1.15 times. Each mark's depth follows from its width and this angle.", .label = "Bit angle (degrees)", .min = 10, .max = 170 },
        .{ .id = .max_depth, .help = "The deepest the bit may cut, in mm. Marks that would need a deeper cut are cut at this depth and come out narrower. Keep it within the top layers of the plywood.", .label = "Deepest cut (mm)", .min = 0.05, .max = 20 },
        .{ .id = .safe_z, .help = "Height above the surface at the start and the end of the job, in mm: high enough to clear the clamps.", .label = "Safe height (mm)", .min = 0.5 },
        .{ .id = .travel_z, .help = "Height above the surface for moves between marks, in mm. Low saves time, but it must clear the surface everywhere.", .label = "Travel height (mm)", .min = 0.1 },
        .{ .id = .cnc_feed, .help = "Speed of the bit while cutting, in mm per minute.", .label = "Feed (mm/min)", .min = 1 },
        .{ .id = .plunge, .help = "Speed of the bit going down into the wood, in mm per minute. Usually slower than the feed.", .label = "Plunge feed (mm/min)", .min = 1 },
        .{ .id = .rpm, .help = "Spindle speed written to the file (M3 S...). Set 0 if the spindle speed is set by hand.", .label = "Spindle (rpm)", .min = 0 },
    } },
};

comptime {
    @setEvalBranchQuota(10000);
    for (&groups) |*g| for (g.fields) |*f| {
        if (f.help.len == 0) @compileError("no help text for setting " ++ @tagName(f.id));
    };
}

pub fn field(id: Id) *const Field {
    inline for (&groups) |*g| {
        for (g.fields) |*f| if (f.id == id) return f;
    }
    unreachable;
}

// ---------------------------------------------------------------------------
// Values

/// The text of one field
pub const Text = struct {
    buf: [64]u8 = undefined,
    len: u8 = 0,

    pub fn get(t: *const Text) []const u8 {
        return t.buf[0..t.len];
    }

    pub fn set(t: *Text, s: []const u8) void {
        const n = @min(s.len, t.buf.len);
        @memcpy(t.buf[0..n], s[0..n]);
        t.len = @intCast(n);
    }
};

pub const Values = struct {
    texts: std.EnumArray(Id, Text) = .initFill(.{}),

    pub fn get(v: *const Values, id: Id) []const u8 {
        return v.texts.getPtrConst(id).get();
    }

    pub fn set(v: *Values, id: Id, s: []const u8) void {
        v.texts.getPtr(id).set(s);
    }

    pub fn setNum(v: *Values, id: Id, x: f64) void {
        var buf: [64]u8 = undefined;
        v.set(id, core.format.numText(&buf, x));
    }

    pub fn num(v: *const Values, id: Id) f64 {
        return core.format.parseNum(v.get(id));
    }

    pub fn flag(v: *const Values, id: Id) bool {
        return std.mem.eql(u8, v.get(id), "true");
    }

    /// An option field as its enum (the default if the text is not one of them)
    pub fn choice(v: *const Values, comptime E: type, id: Id, def: E) E {
        return std.meta.stringToEnum(E, v.get(id)) orelse def;
    }
};

const defaults = [_]struct { Id, []const u8 }{
    .{ .width, "200" },     .{ .height, "250" },   .{ .iw, "200" },      .{ .ix, "0" },
    .{ .iy, "0" },          .{ .brightness, "0" }, .{ .contrast, "0" },  .{ .gamma, "1" },
    .{ .invert, "false" },  .{ .kind, "dots" },    .{ .pitch, "2" },     .{ .fill, "0.95" },
    .{ .angle, "45" },      .{ .wave_amp, "1" },   .{ .wave_len, "10" }, .{ .hatch_layers, "3" }, .{ .hatch_width, "same" }, .{ .squiggle_width, "0.3" }, .{ .squiggle_wave, "1" }, .{ .cx, "0" },
    .{ .cy, "0" },          .{ .min_size, "0.2" }, .{ .beam, "0.15" },   .{ .power, "80" },
    .{ .s_max, "1000" },    .{ .laser_feed, "3000" }, .{ .bit_angle, "90" }, .{ .max_depth, "1.5" },
    .{ .safe_z, "5" },      .{ .travel_z, "1" },   .{ .cnc_feed, "1000" }, .{ .plunge, "300" },
    .{ .rpm, "18000" },
};

pub fn defaultValues() Values {
    var v: Values = .{};
    for (defaults) |d| v.set(d[0], d[1]);
    return v;
}

/// Is the field shown for the selected pattern?
pub fn visible(f: *const Field, v: *const Values) bool {
    if (f.kinds.len == 0) return true;
    const k = v.choice(Kind, .kind, .dots);
    return std.mem.indexOfScalar(Kind, f.kinds, k) != null;
}

/// A typed number kept within the field's limits; null if it is not a number.
pub fn clampValue(f: *const Field, text: []const u8) ?f64 {
    const x = std.fmt.parseFloat(f64, std.mem.trim(u8, text, " ")) catch return null;
    if (!std.math.isFinite(x)) return null;
    var y = x;
    if (f.min) |m| y = @max(y, m);
    if (f.max) |m| y = @min(y, m);
    return y;
}

// ---------------------------------------------------------------------------
// The panel

/// Widgets of the panel (null when not on screen)
pub var rows: std.EnumArray(Id, ?*lv.lv_obj_t) = .initFill(null);
pub var controls: std.EnumArray(Id, ?*lv.lv_obj_t) = .initFill(null);
/// Name of the picture file next to the "Choose…" button
pub var picture_label: ?*lv.lv_obj_t = null;
/// The "?" of each field and the open help box (for the test and Esc)
pub var help_icons: std.EnumArray(Id, ?*lv.lv_obj_t) = .initFill(null);
pub var help_box: ?*lv.lv_obj_t = null;

fn idData(id: Id) ?*anyopaque {
    return @ptrFromInt(@as(usize, @intFromEnum(id)) + 1);
}

fn dataId(e: ?*lv.lv_event_t) Id {
    return @enumFromInt(@intFromPtr(lv.lv_event_get_user_data(e)) - 1);
}

pub fn clear() void {
    rows = .initFill(null);
    controls = .initFill(null);
    help_icons = .initFill(null);
    picture_label = null;
}

/// Builds the settings of a page into the panel.
pub fn build(panel: ?*lv.lv_obj_t, v: *const Values, page: app.Page) void {
    clear();
    for (&groups) |*g| {
        if (g.page != page) continue;
        const box = lv.lv_obj_create(panel);
        lv.lv_obj_set_size(box, lv.lv_pct(100), lv.LV_SIZE_CONTENT);
        lv.lv_obj_set_flex_flow(box, lv.LV_FLEX_FLOW_COLUMN);
        lv.lv_obj_set_style_pad_all(box, dp(10), 0);
        lv.lv_obj_set_style_pad_row(box, dp(6), 0);
        lv.lv_obj_set_style_radius(box, dp(8), 0);
        lv.lv_obj_set_style_border_width(box, dp(1), 0);
        lv.lv_obj_set_style_border_color(box, lv.lv_color_hex(0xE2E5EA), 0);
        lv.lv_obj_set_scrollable(box, false);
        _ = st.bold(box, g.title.ptr);
        for (g.fields) |*f| buildField(box, f);
    }
    sync(v);
}

fn row(parent: ?*lv.lv_obj_t, f: *const Field) ?*lv.lv_obj_t {
    const r = st.box(parent, lv.LV_FLEX_FLOW_ROW);
    const l = lv.lv_label_create(r);
    lv.lv_label_set_text(l, f.label.ptr);
    lv.lv_label_set_long_mode(l, lv.LV_LABEL_LONG_MODE_WRAP);
    lv.lv_obj_set_width(l, 1);
    lv.lv_obj_set_flex_grow(l, 1);
    helpIcon(r, f);
    rows.set(f.id, r);
    return r;
}

// ---------------------------------------------------------------------------
// Help

/// Font Awesome "circle-question" (the icon font is the fallback of the text fonts)
const icon_question = "\u{F059}";

/// A "?" that shows the field's help.
fn helpIcon(parent: ?*lv.lv_obj_t, f: *const Field) void {
    const b = lv.lv_button_create(parent);
    lv.lv_obj_remove_style_all(b);
    lv.lv_obj_set_style_pad_all(b, dp(3), 0);
    lv.lv_obj_set_style_text_color(b, lv.lv_color_hex(0xA0A6B0), 0);
    lv.lv_obj_set_style_text_color(b, lv.lv_color_hex(st.color_primary), lv.LV_STATE_PRESSED);
    lv.lv_obj_set_style_text_font(b, st.font_small, 0);
    const l = lv.lv_label_create(b);
    lv.lv_label_set_text(l, icon_question);
    _ = lv.lv_obj_add_event_cb(b, onHelp, lv.LV_EVENT_CLICKED, idData(f.id));
    // the "?" does not take keyboard focus away from the fields
    lv.lv_group_remove_obj(b);
    help_icons.set(f.id, b);
}

fn onHelp(e: ?*lv.lv_event_t) callconv(.c) void {
    showHelp(dataId(e));
}

/// Opens a box with the field's name and help.
pub fn showHelp(id: Id) void {
    const f = field(id);
    _ = openBox(f.label.ptr, f.help.ptr);
}

/// Opens a box over the window with a title and a text (one at a time;
/// Esc or a click next to it closes it).
pub fn openBox(title: [*:0]const u8, text: [*:0]const u8) ?*lv.lv_obj_t {
    _ = closeHelp();
    const m = lv.lv_msgbox_create(null);
    help_box = m;
    lv.lv_obj_set_width(m, dp(460));
    lv.lv_obj_set_style_radius(m, dp(10), 0);
    const t = lv.lv_msgbox_add_title(m, title);
    lv.lv_obj_set_style_text_font(t, st.font_bold, 0);
    const txt = lv.lv_msgbox_add_text(m, text);
    lv.lv_obj_set_style_text_line_space(txt, dp(3), 0);
    _ = lv.lv_msgbox_add_close_button(m);
    _ = lv.lv_obj_add_event_cb(m, onHelpDeleted, lv.LV_EVENT_DELETE, null);
    // a click next to the box closes it too
    const backdrop = lv.lv_obj_get_parent(m);
    if (backdrop != lv.lv_layer_top()) _ = lv.lv_obj_add_event_cb(backdrop, onBackdrop, lv.LV_EVENT_CLICKED, null);
    return m;
}

/// Closes the help box; returns true if one was open.
pub fn closeHelp() bool {
    const m = help_box orelse return false;
    lv.lv_msgbox_close(m);
    help_box = null;
    return true;
}

fn onHelpDeleted(_: ?*lv.lv_event_t) callconv(.c) void {
    help_box = null;
}

fn onBackdrop(e: ?*lv.lv_event_t) callconv(.c) void {
    // only a click on the backdrop itself, not on the box
    if (lv.lv_event_get_target(e) == lv.lv_event_get_current_target(e)) _ = closeHelp();
}

fn buildField(parent: ?*lv.lv_obj_t, f: *const Field) void {
    switch (f.kind) {
        .check => {
            // The checkbox draws its own text on one line; a separate label wraps long texts
            const r = st.box(parent, lv.LV_FLEX_FLOW_ROW);
            lv.lv_obj_set_flex_align(r, lv.LV_FLEX_ALIGN_START, lv.LV_FLEX_ALIGN_START, lv.LV_FLEX_ALIGN_START);
            const cb = lv.lv_checkbox_create(r);
            lv.lv_checkbox_set_text(cb, "");
            _ = lv.lv_obj_add_event_cb(cb, onValueChanged, lv.LV_EVENT_VALUE_CHANGED, idData(f.id));
            const l = lv.lv_label_create(r);
            lv.lv_label_set_text(l, f.label.ptr);
            lv.lv_label_set_long_mode(l, lv.LV_LABEL_LONG_MODE_WRAP);
            lv.lv_obj_set_width(l, 1);
            lv.lv_obj_set_flex_grow(l, 1);
            lv.lv_obj_set_clickable(l, true);
            _ = lv.lv_obj_add_event_cb(l, onCheckLabel, lv.LV_EVENT_CLICKED, idData(f.id));
            helpIcon(r, f);
            rows.set(f.id, r);
            controls.set(f.id, cb);
        },
        .file => {
            const r = st.box(parent, lv.LV_FLEX_FLOW_ROW);
            const b = st.smallButton(r, lv.LV_SYMBOL_DIRECTORY ++ "  Choose…", onChoosePicture, null);
            helpIcon(r, f);
            controls.set(f.id, b);
            rows.set(f.id, r);
            picture_label = st.muted(parent, "");
        },
        .select => {
            const r = st.box(parent, lv.LV_FLEX_FLOW_COLUMN);
            lv.lv_obj_set_style_pad_row(r, dp(4), 0);
            const head = st.box(r, lv.LV_FLEX_FLOW_ROW);
            const hl = st.label(head, f.label.ptr);
            lv.lv_obj_set_width(hl, lv.LV_SIZE_CONTENT);
            helpIcon(head, f);
            var buf: [512]u8 = undefined;
            var n: usize = 0;
            for (f.opts, 0..) |o, i| {
                if (i > 0) {
                    buf[n] = '\n';
                    n += 1;
                }
                @memcpy(buf[n .. n + o.label.len], o.label);
                n += o.label.len;
            }
            buf[n] = 0;
            const dd = lv.lv_dropdown_create(r);
            lv.lv_dropdown_set_options(dd, @ptrCast(&buf));
            lv.lv_obj_set_width(dd, lv.lv_pct(100));
            lv.lv_obj_set_style_radius(dd, dp(6), 0);
            _ = lv.lv_obj_add_event_cb(dd, onValueChanged, lv.LV_EVENT_VALUE_CHANGED, idData(f.id));
            rows.set(f.id, r);
            controls.set(f.id, dd);
        },
        .info => {
            const r = row(parent, f);
            const l = lv.lv_label_create(r);
            lv.lv_obj_set_width(l, dp(96));
            lv.lv_obj_set_style_pad_hor(l, dp(9), 0);
            controls.set(f.id, l);
        },
        .button => {
            const r = st.box(parent, lv.LV_FLEX_FLOW_ROW);
            lv.lv_obj_set_flex_align(r, lv.LV_FLEX_ALIGN_END, lv.LV_FLEX_ALIGN_CENTER, lv.LV_FLEX_ALIGN_CENTER);
            const b = st.smallButton(r, f.label.ptr, onButton, idData(f.id));
            helpIcon(r, f);
            rows.set(f.id, r);
            controls.set(f.id, b);
        },
        .num => {
            const r = row(parent, f);
            const ta = lv.lv_textarea_create(r);
            lv.lv_textarea_set_one_line(ta, true);
            lv.lv_textarea_set_max_length(ta, 24);
            lv.lv_textarea_set_accepted_chars(ta, "0123456789.-");
            lv.lv_obj_set_width(ta, dp(96));
            lv.lv_obj_set_style_radius(ta, dp(6), 0);
            lv.lv_obj_set_style_pad_ver(ta, dp(5), 0);
            lv.lv_obj_set_style_pad_hor(ta, dp(8), 0);
            // Numbers are taken on Enter or when the field is left
            _ = lv.lv_obj_add_event_cb(ta, onValueChanged, lv.LV_EVENT_READY, idData(f.id));
            _ = lv.lv_obj_add_event_cb(ta, onValueChanged, lv.LV_EVENT_DEFOCUSED, idData(f.id));
            controls.set(f.id, ta);
        },
    }
}

fn optionIndex(f: *const Field, value: []const u8) u32 {
    for (f.opts, 0..) |o, i| if (std.mem.eql(u8, o.value, value)) return @intCast(i);
    return 0;
}

/// Writes the values into the fields and shows only the fields that apply.
pub fn sync(v: *const Values) void {
    var it = controls.iterator();
    while (it.next()) |e| {
        const c = e.value.* orelse continue;
        const f = field(e.key);
        const text = v.get(e.key);
        var buf: [72]u8 = undefined;
        switch (f.kind) {
            .check => if (std.mem.eql(u8, text, "true")) lv.lv_obj_add_state(c, lv.LV_STATE_CHECKED) else lv.lv_obj_remove_state(c, lv.LV_STATE_CHECKED),
            .select => lv.lv_dropdown_set_selected(c, optionIndex(f, text)),
            .num => {
                const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{text}, 0) catch continue;
                if (!std.mem.eql(u8, std.mem.span(lv.lv_textarea_get_text(c)), z)) lv.lv_textarea_set_text(c, z.ptr);
            },
            .info => {
                const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{text}, 0) catch continue;
                lv.lv_label_set_text(c, z.ptr);
            },
            .file, .button => {},
        }
        if (rows.get(e.key)) |r| lv.lv_obj_set_hidden(r, !visible(f, v));
    }
}

fn onValueChanged(e: ?*lv.lv_event_t) callconv(.c) void {
    const id = dataId(e);
    const c = controls.get(id) orelse return;
    const f = field(id);
    const text: []const u8 = switch (f.kind) {
        .check => if (lv.lv_obj_has_state(c, lv.LV_STATE_CHECKED)) "true" else "false",
        .select => f.opts[lv.lv_dropdown_get_selected(c)].value,
        .num => std.mem.trim(u8, std.mem.span(lv.lv_textarea_get_text(c)), " "),
        else => return,
    };
    app.changed(id, text);
}

/// Clicking the text of a checkbox toggles it
fn onCheckLabel(e: ?*lv.lv_event_t) callconv(.c) void {
    const c = controls.get(dataId(e)) orelse return;
    if (lv.lv_obj_has_state(c, lv.LV_STATE_CHECKED)) lv.lv_obj_remove_state(c, lv.LV_STATE_CHECKED) else lv.lv_obj_add_state(c, lv.LV_STATE_CHECKED);
    _ = lv.lv_obj_send_event(c, lv.LV_EVENT_VALUE_CHANGED, null);
}

fn onButton(e: ?*lv.lv_event_t) callconv(.c) void {
    app.action(dataId(e));
}

fn onChoosePicture(_: ?*lv.lv_event_t) callconv(.c) void {
    app.choosePicture();
}
