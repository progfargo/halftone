//! The Help window: how to use the app, where the files start, what to do
//! before running a laser or a CNC, safety, and how to check the files.
//! Opened by the "Help" button; Esc or a click next to it closes it.

const std = @import("std");
const lv = @import("lvgl");
const st = @import("style.zig");
const dp = st.dp;

const Section = struct {
    title: [:0]const u8,
    /// paragraphs; a paragraph starting with "- " is a list item
    text: []const [:0]const u8,
};

pub const sections = [_]Section{
    .{ .title = "How it works", .text = &.{
        "1 · Picture: choose a picture and its width in mm (the height follows its proportion). Set the size of the workpiece: it is the orange frame over the picture. Drag the picture and zoom it to choose the part to engrave (see \"Picture page: zoom and pan\").",
        "2 · Gray tones: brightness, contrast, gamma and invert. The halftone follows these tones: dark parts get large marks, white parts stay plain wood.",
        "3 · Halftone: the pattern and the size of its marks, and the settings of the laser and the CNC. \"Suggested settings\" proposes tones and a pattern size for the chosen part of the picture; they are a starting point.",
        "The \"?\" next to every setting explains it. Save the file for your machine with the buttons at the top.",
    } },
    .{ .title = "Halftone patterns", .text = &.{
        "- Dots: round dots on a square grid; a dot's area follows the darkness. The classic halftone; with a V-bit every dot is one plunge.",
        "- Lines: straight parallel lines at the chosen angle; a line's width follows the darkness along it.",
        "- Wavy lines: the same along a wave (wave height and wavelength can be set).",
        "- Concentric circles and Spiral: around a center that can be moved, often best on the face or the subject. The spiral is one long line.",
        "- Crosshatch: 2-4 layers of lines at different angles; darker parts get more layers. Lines of the same width (one depth for a V-bit) or growing with the tone.",
        "- Squiggle: lines of one width that wave higher and more often where the picture is darker; where it is white the line stops. Gives many lines: a long job for a V-bit.",
        "- Maze: the walls of a maze on a square grid, one pitch a cell; a wall's width follows the darkness along it.",
        "Below the pattern the panel shows only the settings of the selected pattern.",
    } },
    .{ .title = "Picture page: zoom and pan", .text = &.{
        "The orange frame is the workpiece. Only the part of the picture inside it is engraved; where the picture does not reach, the wood stays plain.",
        "- Drag with the left mouse button: moves the picture under the frame. This changes the picture's \"Center x\" and \"Center y\".",
        "- Mouse wheel over the picture: the picture gets larger (wheel forward) or smaller (wheel back) around the pointer; the frame stays. This changes the picture's \"Width (mm)\". A larger picture puts a smaller part of it on the workpiece, with fewer picture pixels per mm (shown under the drawing).",
        "- Ctrl + drag (Cmd + drag on macOS): moves the frame over the picture; the picture stays. Like dragging the picture, this changes the picture's \"Center x\" and \"Center y\" (the picture's place relative to the frame).",
        "- Ctrl + wheel (Cmd + wheel on macOS): the frame gets larger or smaller around the pointer, its proportion kept; the picture stays. This changes the workpiece's width and height: if your plywood is already cut to size, type its size again afterwards.",
        "- \"Fill the workpiece\" makes the picture just cover the frame and centers it.",
        "- Gray tones and halftone are computed when you let go of the mouse or the wheel stops, so moving and zooming stay smooth.",
        "- In short: without Ctrl, drag and wheel act on the picture; with Ctrl, on the frame (the plywood).",
        "- The view stays as it is while you drag and zoom. It is fitted to the window again when the page opens, the window changes size, a value is typed, or a picture is opened.",
        "- Dragging and zooming work on the Picture page only. Elsewhere the wheel scrolls; over an open window (like this one) it scrolls the window. Esc closes a window or the settings panel.",
    } },
    .{ .title = "Where the files start", .text = &.{
        "- G-code (laser and V-bit): millimeters, X to the right, Y up. X0 Y0 is the bottom left corner of the workpiece frame: set the machine's work zero there before running the file.",
        "- V-bit: Z0 is the surface of the plywood. Touch off the bit on the surface (or use a sheet of paper) and zero Z there.",
        "- SVG: millimeters at actual size, origin at the top left. Import it at 100 % and check its size in the laser software before engraving.",
        "- The machining time shown is an estimate without acceleration; the real job usually takes longer.",
    } },
    .{ .title = "Laser: before you start", .text = &.{
        "- The G-code needs GRBL's laser mode: $32=1. Without it the laser keeps burning while it moves between marks.",
        "- \"S at full power\" must match the controller's $30 (often 1000, sometimes 255), or the power will be wrong.",
        "- Focus the laser on the surface of the plywood.",
        "- Burn a test on a scrap of the same plywood: a few dots and lines at the planned power and speed. Plywood burns very differently by wood and glue.",
        "- Run the frame (outline) of the job in your sender first to see where it will engrave.",
        "- \"Beam width\" decides how close the passes are. Measure a burned line on the test piece and enter its width.",
    } },
    .{ .title = "Laser: safety", .text = &.{
        "- Never leave a running laser alone. Plywood can catch fire; keep a fire extinguisher or a water spray within reach.",
        "- Burning plywood glue gives off harmful smoke. Use extraction to the outside or work in a well ventilated place.",
        "- Wear safety glasses rated (OD) for your laser's wavelength, and make sure people nearby do too. Never look into the beam.",
        "- Use air assist if you have it: fewer flames and less soot on the wood.",
        "- Do not engrave plywood with a plastic coating (PVC, vinyl): it gives off corrosive and toxic gas.",
    } },
    .{ .title = "CNC (V-bit): before you start", .text = &.{
        "- \"Bit angle\" must be the real angle of the bit: the depth of every mark is computed from it.",
        "- The top layer of plywood is often only 0.5-1 mm thick. Below it the glue line and the next layer show in another color. Set \"Deepest cut\" with this in mind.",
        "- Clamp the plywood flat; warped plywood makes uneven marks. Keep the clamps outside the frame and lower than \"Safe height\". The bit moves between marks at \"Travel height\": it must clear the surface everywhere.",
        "- Zero X and Y at the bottom left corner of the frame, and Z on the surface.",
        "- Do an air cut first: zero Z a few millimeters above the surface and run the file to watch the moves.",
        "- The file starts the spindle (M3) and waits 3 seconds. If your spindle is switched by hand, start it before running the file.",
        "- Feed and spindle speed depend on the bit; follow its maker's advice and try them on a scrap.",
    } },
    .{ .title = "CNC: safety", .text = &.{
        "- Wear eye and hearing protection. Use dust extraction or a dust mask: plywood dust is harmful to breathe.",
        "- Keep hands, hair and loose clothes away from the bit. Know where the emergency stop is.",
        "- Never leave a running machine alone.",
    } },
    .{ .title = "Checking the files", .text = &.{
        "Before the first run on wood, look at the file with one of these:",
        "- CAMotics (free, camotics.org): simulates the V-bit cutting the wood in 3D and shows the finished grooves. Open the V-bit G-code, set the tool to a V-bit with the same angle, and check the result and the moves.",
        "- NC Viewer (ncviewer.com, in the browser): shows the moves of any G-code file.",
        "- GRBL check mode: send $C, then the file. GRBL reads every line without moving and reports errors. Send $C again to leave it.",
        "- LaserGRBL or LightBurn: preview of the laser G-code or the SVG before burning.",
    } },
};

/// The open window (for the test and Esc)
pub var box: ?*lv.lv_obj_t = null;
/// Its scrolling text (for the test)
pub var body_obj: ?*lv.lv_obj_t = null;

pub fn show() void {
    if (box != null) return;
    // a dim backdrop over the whole window; a click on it closes the help
    const back = lv.lv_obj_create(lv.lv_layer_top());
    lv.lv_obj_remove_style_all(back);
    lv.lv_obj_set_size(back, lv.lv_pct(100), lv.lv_pct(100));
    lv.lv_obj_set_style_bg_color(back, lv.lv_color_black(), 0);
    lv.lv_obj_set_style_bg_opa(back, lv.LV_OPA_40, 0);
    lv.lv_obj_set_clickable(back, true);
    _ = lv.lv_obj_add_event_cb(back, onBackdrop, lv.LV_EVENT_CLICKED, null);
    box = back;

    const panel = lv.lv_obj_create(back);
    lv.lv_obj_set_size(panel, dp(720), lv.lv_pct(86));
    lv.lv_obj_set_style_max_width(panel, lv.lv_pct(92), 0);
    lv.lv_obj_center(panel);
    lv.lv_obj_set_style_radius(panel, dp(10), 0);
    lv.lv_obj_set_style_border_width(panel, 0, 0);
    lv.lv_obj_set_style_pad_all(panel, 0, 0);
    lv.lv_obj_set_style_pad_row(panel, 0, 0);
    lv.lv_obj_set_flex_flow(panel, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_scrollable(panel, false);

    // title row
    const head = st.box(panel, lv.LV_FLEX_FLOW_ROW);
    lv.lv_obj_set_style_pad_all(head, dp(16), 0);
    lv.lv_obj_set_style_bg_color(head, lv.lv_color_hex(st.color_bg), 0);
    lv.lv_obj_set_style_bg_opa(head, lv.LV_OPA_COVER, 0);
    const t = st.title(head, "Help");
    lv.lv_obj_set_width(t, 1);
    lv.lv_obj_set_flex_grow(t, 1);
    _ = st.outlineButton(head, lv.LV_SYMBOL_CLOSE ++ "  Close", onClose, null);

    // the text scrolls
    const body = lv.lv_obj_create(panel);
    lv.lv_obj_remove_style_all(body);
    lv.lv_obj_set_width(body, lv.lv_pct(100));
    // a height to grow from, so the text scrolls inside instead of growing the body
    lv.lv_obj_set_height(body, 1);
    lv.lv_obj_set_flex_grow(body, 1);
    lv.lv_obj_set_flex_flow(body, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_pad_all(body, dp(18), 0);
    lv.lv_obj_set_style_pad_row(body, dp(6), 0);
    lv.lv_obj_set_scroll_dir(body, lv.LV_DIR_VER);
    body_obj = body;
    for (sections, 0..) |sec, i| {
        const h = st.bold(body, sec.title.ptr);
        lv.lv_obj_set_style_text_font(h, st.font_title, 0);
        if (i > 0) lv.lv_obj_set_style_pad_top(h, dp(14), 0);
        for (sec.text) |para| {
            const item = std.mem.startsWith(u8, para, "- ");
            const l = st.label(body, if (item) (st.zfmt("•  {s}", .{para[2..]})) else para.ptr);
            lv.lv_obj_set_style_text_line_space(l, dp(3), 0);
            if (item) lv.lv_obj_set_style_pad_left(l, dp(10), 0);
        }
    }
    // at the end of the text
    const note = st.muted(body, "Written with Claude Code.");
    lv.lv_obj_set_style_pad_top(note, dp(20), 0);
    lv.lv_obj_set_style_text_align(note, lv.LV_TEXT_ALIGN_CENTER, 0);
}

/// Closes the window; returns true if it was open.
pub fn close() bool {
    const b = box orelse return false;
    box = null;
    lv.lv_obj_delete_async(b);
    return true;
}

fn onClose(_: ?*lv.lv_event_t) callconv(.c) void {
    _ = close();
}

fn onBackdrop(e: ?*lv.lv_event_t) callconv(.c) void {
    // only a click on the backdrop itself, not on the window
    if (lv.lv_event_get_target(e) == lv.lv_event_get_current_target(e)) _ = close();
}
