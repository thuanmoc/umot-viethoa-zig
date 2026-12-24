//! STSC / CSTS script parser & rebuilder for Utawarerumono: Mask of Truth [Steam]
//! Verified against Data/ENG/ScriptEvent.sdat (41_01_000S.BIN: 527 strings)
//!
//! String references are encoded as:
//!   u16le opcode in 0x0050..0x0053, followed immediately by u32le offset to UTF-8 NUL-terminated string.

const std = @import("std");

pub const magic_stsc = "STSC";
pub const editor_signature = "\x00VietHoaStrTable\x00";

pub const ScriptString = struct {
    /// Byte offset inside the script where the u32le string pointer sits
    off_pos: u32,
    /// Original opcode (0x50..0x53)
    opcode: u16,
    /// Original UTF-8 string bytes (slice into script buffer)
    text: []const u8,
};

pub fn isStsc(data: []const u8) bool {
    return data.len >= 16 and std.mem.eql(u8, data[0..4], magic_stsc);
}

pub fn getInternalName(data: []const u8) ?[]const u8 {
    if (!isStsc(data)) return null;
    if (data.len <= 0x0C) return null;
    const slice = data[0x0C..];
    const nul = std.mem.indexOfScalar(u8, slice, 0) orelse return null;
    if (nul == 0 or nul > 64) return null;
    return slice[0..nul];
}

fn findWritePos(script: []const u8) usize {
    if (std.mem.indexOf(u8, script, editor_signature)) |idx| {
        return idx;
    }
    return script.len;
}

fn isValidStringStart(b: u8) bool {
    // Allow printable ASCII, UTF-8 multi-byte leading bytes (0xC2..0xF4), or control bytes like \t
    if (b >= 0x20 and b <= 0x7E) return true;
    if (b >= 0xC2 and b <= 0xF4) return true;
    return false;
}

/// Extract all translatable STSC strings with their pointer locations.
/// Returned slices point directly into `script`. Caller must free returned slice.
pub fn extractStrings(allocator: std.mem.Allocator, script: []const u8) ![]ScriptString {
    if (!isStsc(script)) return error.InvalidScript;

    var list: std.ArrayList(ScriptString) = .empty;
    errdefer list.deinit(allocator);

    const scan_limit = findWritePos(script);
    if (scan_limit < 8) return list.toOwnedSlice(allocator);

    // Restrict scanning to before the string table starts when possible
    var str_table_start: usize = scan_limit;
    var i: usize = 0;
    while (i + 6 <= scan_limit) : (i += 1) {
        const op = std.mem.readInt(u16, script[i..][0..2], .little);
        if (op < 0x0050 or op > 0x0053) continue;

        const off_pos = i + 2;
        const off = std.mem.readInt(u32, script[off_pos..][0..4], .little);
        if (off <= i or off >= script.len) continue;
        if (off == 0) continue;

        // Byte right before the string must be 0x00 (previous string NUL) or 0x01 (flag)
        if (script[off - 1] > 0x01) continue;
        const first = script[off];
        if (first == 0x00 or !isValidStringStart(first)) continue;

        // Find terminating NUL
        const rest = script[off..];
        const nul = std.mem.indexOfScalar(u8, rest, 0) orelse continue;
        if (nul == 0) continue;

        // Guard: ignore pointers past the first discovered string table if they fall inside code
        if (off < str_table_start) {
            // Confirm it's valid UTF-8 before lowering str_table_start
            if (std.unicode.utf8ValidateSlice(rest[0..nul])) {
                str_table_start = off;
            } else {
                continue;
            }
        }

        // Verify valid UTF-8
        const text = rest[0..nul];
        if (!std.unicode.utf8ValidateSlice(text)) continue;

        try list.append(allocator, .{
            .off_pos = @intCast(off_pos),
            .opcode = op,
            .text = text,
        });
        i += 5;
    }

    return list.toOwnedSlice(allocator);
}

/// Rebuild an STSC script with updated UTF-8 strings.
/// `new_texts.len` must match `entries.len`.
/// Caller owns returned slice.
pub fn rebuildScript(
    allocator: std.mem.Allocator,
    script: []const u8,
    entries: []const ScriptString,
    new_texts: []const []const u8,
) ![]u8 {
    if (entries.len != new_texts.len) return error.LengthMismatch;

    const write_pos = findWritePos(script);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, script[0..write_pos]);
    try out.appendSlice(allocator, editor_signature);

    for (entries, new_texts) |entry, txt| {
        const new_off: u32 = @intCast(out.items.len);
        std.mem.writeInt(u32, out.items[entry.off_pos..][0..4], new_off, .little);
        try out.appendSlice(allocator, txt);
        try out.append(allocator, 0);
    }

    return out.toOwnedSlice(allocator);
}
