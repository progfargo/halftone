const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // ReleaseSafe by default: safety checks stay on, and the drawings (every
    // pixel of the window) and the halftone are fast enough to drag and zoom
    // the picture smoothly. Zig picks the code optimization of the whole
    // program from the root module, so a faster mode for single modules
    // does not help. -Doptimize=Debug for a debugger.
    const optimize = b.option(std.builtin.Optimize, "optimize", "Prioritize performance, safety, or binary size (default: ReleaseSafe)") orelse
        @as(std.builtin.Optimize, switch (b.graph.release_mode) {
            .off, .any, .safe => .safe,
            .fast => .fast,
            .small => .small,
        });

    // SDL3 (allyourcodebase/SDL package)
    const sdl_dep = b.dependency("sdl", .{ .target = target, .optimize = optimize });

    // LVGL sources
    const lvgl_dep = b.dependency("lvgl", .{});
    // LVGL is always optimized: at -O0 drawing the window takes several
    // times longer and dragging the picture stutters.
    const c_flags: []const []const u8 = &.{ "-std=gnu11", "-DLV_CONF_INCLUDE_SIMPLE", "-Wno-gcc-install-dir-libstdcxx", "-O2" };

    const lvgl_lib = b.addLibrary(.{
        .name = "lvgl",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    lvgl_lib.root_module.addIncludePath(b.path("lvconf"));
    lvgl_lib.root_module.addIncludePath(lvgl_dep.path(""));
    lvgl_lib.root_module.addCSourceFiles(.{
        .root = lvgl_dep.path(""),
        .files = findLvglSources(b, b.pathJoin(&.{
            lvgl_dep.builder.root.root_dir.path orelse ".",
            lvgl_dep.builder.root.sub_path,
            "src",
        })),
        .flags = c_flags,
    });

    // C helpers for LVGL fields Zig cannot reach (bit fields), and canvas drawing
    lvgl_lib.root_module.addCSourceFile(.{ .file = b.path("src/lv_helpers.c"), .flags = c_flags });
    lvgl_lib.root_module.addCSourceFile(.{ .file = b.path("src/draw.c"), .flags = c_flags });

    // Picture files with stb_image / stb_image_write. Always optimized:
    // decoding and encoding large pictures takes seconds at -O0.
    const stb_dep = b.dependency("stb", .{});
    lvgl_lib.root_module.addIncludePath(stb_dep.path(""));
    lvgl_lib.root_module.addCSourceFile(.{ .file = b.path("src/image.c"), .flags = &.{ "-std=gnu11", "-O2" } });

    // lvgl.h -> Zig
    const lvgl_c = b.addTranslateC(.{
        .root_source_file = lvgl_dep.path("lvgl.h"),
        .target = target,
        .optimize = optimize,
    });
    lvgl_c.addIncludePath(b.path("lvconf"));
    lvgl_c.addIncludePath(lvgl_dep.path(""));
    lvgl_c.defineCMacro("LV_CONF_INCLUDE_SIMPLE", null);
    const lvgl_module = lvgl_c.createModule();
    const sdl_module = sdl_dep.module("sdl3");

    // The calculation (no UI)
    const core_module = b.createModule(.{
        .root_source_file = b.path("src/core/core.zig"),
        .target = target,
        .optimize = optimize,
    });

    const ui_module = b.createModule(.{
        .root_source_file = b.path("src/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lvgl", .module = lvgl_module },
            .{ .name = "sdl3", .module = sdl_module },
            .{ .name = "core", .module = core_module },
        },
    });
    ui_module.addAnonymousImport("font_regular", .{ .root_source_file = b.path("assets/Montserrat-Regular.ttf") });
    ui_module.addAnonymousImport("font_semibold", .{ .root_source_file = b.path("assets/Montserrat-SemiBold.ttf") });
    // Icons: LVGL's LV_SYMBOL_* codes are Font Awesome code points
    ui_module.addAnonymousImport("font_icons", .{ .root_source_file = b.path("assets/FontAwesome-Solid-900.ttf") });
    // The picture the app opens with
    ui_module.addAnonymousImport("sample_picture", .{ .root_source_file = b.path("assets/sample_portrait.jpg") });

    const main_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "sdl3", .module = sdl_module },
            .{ .name = "lvgl", .module = lvgl_module },
            .{ .name = "ui", .module = ui_module },
        },
    });
    main_module.linkLibrary(lvgl_lib);
    main_module.linkLibrary(sdl_dep.artifact("SDL3"));

    const exe = b.addExecutable(.{ .name = "halftone", .root_module = main_module });
    // Windows: a GUI program, no console window next to it
    if (target.result.os.tag == .windows) exe.subsystem = .windows;
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the app").dependOn(&run_cmd.step);

    // Unit tests of the calculation
    const core_test_module = b.createModule(.{
        .root_source_file = b.path("src/core/core.zig"),
        .target = target,
        .optimize = optimize,
    });
    const core_tests = b.addTest(.{ .root_module = core_test_module });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(core_tests).step);
}

/// Finds all .c files under LVGL's src/ directory.
fn findLvglSources(b: *std.Build, src_dir_path: []const u8) []const []const u8 {
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, src_dir_path, .{ .iterate = true }) catch
        @panic("cannot open the LVGL src directory");
    defer dir.close(b.graph.io);

    var walker = dir.walk(b.graph.arena) catch @panic("OOM");
    defer walker.deinit();

    var list: std.ArrayList([]const u8) = .empty;
    while (walker.next(b.graph.io) catch @panic("cannot scan LVGL src")) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.path, ".c")) {
            list.append(b.graph.arena, b.fmt("src/{s}", .{entry.path})) catch @panic("OOM");
        }
    }
    return list.items;
}
