//! Screens (LVGL).
//!
//! Layout: the page on the left (title and page tabs, the toolbar with the
//! save buttons, the drawing, information below it); the settings panel on
//! the right, which the "Settings" button opens and closes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const lv = @import("lvgl");
const sdl = @import("sdl3");
const st = @import("style.zig");
const dp = st.dp;

pub const app = @import("app.zig");
pub const settings = @import("settings.zig");
pub const views = @import("views.zig");
pub const help = @import("help.zig");
pub const core = @import("core");
pub const Page = app.Page;

var quit_requested = false;
/// The settings panel is open
var settings_open = true;

var main_area: ?*lv.lv_obj_t = null;
var settings_panel: ?*lv.lv_obj_t = null;

/// Objects the in-app test drives (null when not on screen)
pub const Refs = struct {
    tabs: [3]?*lv.lv_obj_t = @splat(null),
    suggest_btn: ?*lv.lv_obj_t = null,
    help_btn: ?*lv.lv_obj_t = null,
    settings_btn: ?*lv.lv_obj_t = null,
    save_btns: [3]?*lv.lv_obj_t = @splat(null),
};
pub var refs: Refs = .{};

pub fn init(allocator: Allocator, io: Io, window: ?*sdl.SDL_Window, ui_scale: f32) !void {
    st.frame_arena = .init(allocator);
    try app.init(allocator, io, window);
    // Wide windows start with the settings panel open
    settings_open = lv.lv_display_get_horizontal_resolution(lv.lv_display_get_default()) >= @as(i32, @intFromFloat(1000 * ui_scale));
    try build(ui_scale);
}

pub fn deinit() void {
    app.leave();
    app.deinit();
    // Delete widgets before the fonts they use
    // the help window and the boxes live on the top layer
    help.box = null;
    settings.help_box = null;
    lv.lv_obj_clean(lv.lv_layer_top());
    lv.lv_obj_clean(lv.lv_screen_active());
    st.destroyFonts();
    st.frame_arena.deinit();
}

/// Rebuilds the UI for a new scale; the current page is kept.
pub fn setScale(ui_scale: f32) !void {
    if (@abs(ui_scale - st.scale) < 0.01) return;
    app.leave();
    // the help window and the boxes live on the top layer
    help.box = null;
    settings.help_box = null;
    lv.lv_obj_clean(lv.lv_layer_top());
    lv.lv_obj_clean(lv.lv_screen_active());
    st.destroyFonts();
    try build(ui_scale);
}

pub fn onResize() void {
    lv.lv_obj_update_layout(lv.lv_screen_active());
    app.onResize();
}

pub fn shouldQuit() bool {
    return quit_requested;
}

pub fn requestQuit() void {
    quit_requested = true;
}

/// Esc: closes the settings panel. Returns true if it did something.
pub fn back() bool {
    if (help.close()) return true;
    if (settings.closeHelp()) return true;
    if (settings_open) {
        toggleSettings();
        return true;
    }
    return false;
}

/// Ctrl+O
pub fn openPictureShortcut() void {
    app.choosePicture();
}

/// A picture given on the command line.
pub fn openPicturePath(path: []const u8) void {
    app.openPicturePath(path);
}

pub fn settingsOpen() bool {
    return settings_open;
}

fn build(ui_scale: f32) !void {
    st.scale = ui_scale;
    try st.createFonts();
    refs = .{};

    const disp = lv.lv_display_get_default();
    const theme = lv.lv_theme_default_init(disp, lv.lv_color_hex(st.color_primary), lv.lv_color_hex(st.color_danger), false, st.font_normal);
    lv.lv_display_set_theme(disp, theme);

    const scr = lv.lv_screen_active();
    lv.lv_obj_set_style_text_font(scr, st.font_normal, 0);
    lv.lv_obj_set_style_text_font(lv.lv_layer_top(), st.font_normal, 0);
    lv.lv_obj_set_style_text_color(scr, lv.lv_color_hex(st.color_text), 0);
    lv.lv_obj_set_style_bg_color(scr, lv.lv_color_hex(st.color_bg), 0);
    lv.lv_obj_set_flex_flow(scr, lv.LV_FLEX_FLOW_ROW);
    lv.lv_obj_set_style_pad_all(scr, 0, 0);
    lv.lv_obj_set_style_pad_column(scr, 0, 0);
    lv.lv_obj_set_scrollable(scr, false);

    main_area = lv.lv_obj_create(scr);
    lv.lv_obj_remove_style_all(main_area);
    lv.lv_obj_set_height(main_area, lv.lv_pct(100));
    lv.lv_obj_set_width(main_area, 1);
    lv.lv_obj_set_flex_grow(main_area, 1);
    lv.lv_obj_set_flex_flow(main_area, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_pad_all(main_area, dp(16), 0);
    lv.lv_obj_set_style_pad_row(main_area, dp(12), 0);
    lv.lv_obj_set_scrollable(main_area, false);

    settings_panel = lv.lv_obj_create(scr);
    lv.lv_obj_set_size(settings_panel, dp(340), lv.lv_pct(100));
    lv.lv_obj_set_flex_flow(settings_panel, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_radius(settings_panel, 0, 0);
    lv.lv_obj_set_style_border_width(settings_panel, 0, 0);
    lv.lv_obj_set_style_pad_all(settings_panel, dp(14), 0);
    lv.lv_obj_set_style_pad_row(settings_panel, dp(10), 0);
    lv.lv_obj_set_style_shadow_width(settings_panel, dp(14), 0);
    lv.lv_obj_set_style_shadow_opa(settings_panel, lv.LV_OPA_10, 0);
    lv.lv_obj_set_scroll_dir(settings_panel, lv.LV_DIR_VER);

    showPage();
}

fn onTab(e: ?*lv.lv_event_t) callconv(.c) void {
    const p: Page = @enumFromInt(@intFromPtr(lv.lv_event_get_user_data(e)) - 1);
    selectPage(p);
}

/// Shows one of the three steps.
pub fn selectPage(p: Page) void {
    markTabs(p);
    app.setPage(p);
}

fn markTabs(p: Page) void {
    for (refs.tabs, 0..) |t, i| {
        if (i == @intFromEnum(p)) lv.lv_obj_add_state(t, lv.LV_STATE_CHECKED) else lv.lv_obj_remove_state(t, lv.LV_STATE_CHECKED);
    }
}

fn tab(parent: ?*lv.lv_obj_t, p: Page) ?*lv.lv_obj_t {
    const b = lv.lv_button_create(parent);
    lv.lv_obj_remove_style_all(b);
    lv.lv_obj_set_style_pad_ver(b, dp(8), 0);
    lv.lv_obj_set_style_pad_hor(b, dp(14), 0);
    lv.lv_obj_set_style_radius(b, dp(8), 0);
    lv.lv_obj_set_style_text_color(b, lv.lv_color_hex(st.color_muted), 0);
    lv.lv_obj_set_style_bg_color(b, lv.lv_color_hex(st.color_menu_active), lv.LV_STATE_CHECKED);
    lv.lv_obj_set_style_bg_opa(b, lv.LV_OPA_COVER, lv.LV_STATE_CHECKED);
    lv.lv_obj_set_style_text_color(b, lv.lv_color_hex(st.color_primary), lv.LV_STATE_CHECKED);
    lv.lv_obj_set_style_bg_color(b, lv.lv_color_hex(0xE2E5EA), lv.LV_STATE_PRESSED);
    lv.lv_obj_set_style_bg_opa(b, lv.LV_OPA_COVER, lv.LV_STATE_PRESSED);
    const l = lv.lv_label_create(b);
    lv.lv_label_set_text(l, p.label());
    lv.lv_obj_set_style_text_font(l, st.font_bold, 0);
    _ = lv.lv_obj_add_event_cb(b, onTab, lv.LV_EVENT_CLICKED, @ptrFromInt(@as(usize, @intFromEnum(p)) + 1));
    return b;
}

fn onSave(e: ?*lv.lv_event_t) callconv(.c) void {
    app.chooseSave(@enumFromInt(@intFromPtr(lv.lv_event_get_user_data(e)) - 1));
}

fn onHelp(_: ?*lv.lv_event_t) callconv(.c) void {
    help.show();
}

fn onSuggest(_: ?*lv.lv_event_t) callconv(.c) void {
    app.showSuggestion();
}

fn onToggleSettings(_: ?*lv.lv_event_t) callconv(.c) void {
    toggleSettings();
}

fn toggleSettings() void {
    settings_open = !settings_open;
    lv.lv_obj_set_hidden(settings_panel, !settings_open);
    // the drawing gets the freed width
    app.onResize();
}

fn showPage() void {
    app.leave();
    _ = st.frame_arena.reset(.retain_capacity);
    lv.lv_obj_clean(main_area);
    lv.lv_obj_clean(settings_panel);
    lv.lv_obj_set_hidden(settings_panel, !settings_open);

    // Title and the three steps
    const head = st.box(main_area, lv.LV_FLEX_FLOW_ROW);
    const t = st.title(head, "halftone");
    lv.lv_obj_set_width(t, lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_style_pad_right(t, dp(12), 0);
    for (std.enums.values(Page), 0..) |p, i| refs.tabs[i] = tab(head, p);
    markTabs(app.page);

    // Toolbar: the files, status, settings
    const bar = st.box(main_area, lv.LV_FLEX_FLOW_ROW);
    refs.save_btns[0] = st.button(bar, lv.LV_SYMBOL_SAVE ++ "  SVG (laser)", onSave, @ptrFromInt(1 + @as(usize, @intFromEnum(app.FileKind.svg))));
    refs.save_btns[1] = st.outlineButton(bar, lv.LV_SYMBOL_SAVE ++ "  G-code (laser)", onSave, @ptrFromInt(1 + @as(usize, @intFromEnum(app.FileKind.laser))));
    refs.save_btns[2] = st.outlineButton(bar, lv.LV_SYMBOL_SAVE ++ "  G-code (V-bit)", onSave, @ptrFromInt(1 + @as(usize, @intFromEnum(app.FileKind.vbit))));
    const status = st.muted(bar, "");
    lv.lv_obj_set_width(status, 1);
    lv.lv_obj_set_flex_grow(status, 1);
    lv.lv_obj_set_style_text_align(status, lv.LV_TEXT_ALIGN_RIGHT, 0);
    refs.help_btn = st.outlineButton(bar, "\u{F059}  Help", onHelp, null);
    refs.settings_btn = st.outlineButton(bar, lv.LV_SYMBOL_SETTINGS ++ "  Settings", onToggleSettings, null);

    const view = st.card(main_area);
    lv.lv_obj_set_width(view, lv.lv_pct(100));
    lv.lv_obj_set_flex_grow(view, 1);
    lv.lv_obj_set_style_pad_all(view, 0, 0);
    lv.lv_obj_set_style_clip_corner(view, true, 0);
    lv.lv_obj_set_style_bg_color(view, lv.lv_color_hex(0x2B2722), 0);

    // Under the drawing: settings suggested for the picture and the pattern
    const under = st.box(main_area, lv.LV_FLEX_FLOW_ROW);
    refs.suggest_btn = st.outlineButton(under, "\u{F0D0}  Suggested settings", onSuggest, null);

    // Information under the drawing: scrolls when it is long
    const info = lv.lv_obj_create(main_area);
    lv.lv_obj_remove_style_all(info);
    lv.lv_obj_set_size(info, lv.lv_pct(100), lv.LV_SIZE_CONTENT);
    lv.lv_obj_set_style_max_height(info, lv.lv_pct(30), 0);
    lv.lv_obj_set_flex_flow(info, lv.LV_FLEX_FLOW_COLUMN);
    lv.lv_obj_set_style_pad_row(info, dp(4), 0);
    lv.lv_obj_set_scroll_dir(info, lv.LV_DIR_VER);

    // Settings panel head
    const phead = st.box(settings_panel, lv.LV_FLEX_FLOW_ROW);
    const pt = st.title(phead, "Settings");
    lv.lv_obj_set_width(pt, 1);
    lv.lv_obj_set_flex_grow(pt, 1);
    const close = lv.lv_button_create(phead);
    lv.lv_obj_remove_style_all(close);
    lv.lv_obj_set_style_pad_all(close, dp(6), 0);
    const cl = lv.lv_label_create(close);
    lv.lv_label_set_text(cl, lv.LV_SYMBOL_CLOSE);
    _ = lv.lv_obj_add_event_cb(close, onToggleSettings, lv.LV_EVENT_CLICKED, null);

    app.show(.{ .view = view, .info = info, .status = status, .panel = settings_panel });
}
