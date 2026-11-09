//! The calculation, without UI: gray tones, halftone patterns and the
//! engraving files.

pub const format = @import("format.zig");
pub const tone = @import("tone.zig");
pub const pattern = @import("pattern.zig");
pub const output = @import("output.zig");
pub const suggest = @import("suggest.zig");
pub const check = @import("check.zig");

test {
    _ = format;
    _ = tone;
    _ = pattern;
    _ = output;
    _ = suggest;
    _ = check;
}
