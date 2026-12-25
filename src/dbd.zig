//! DBD (DataBase table) parser & rebuilder for Utawarerumono: Mask of Truth [Steam]
//! Verified against Data/ENG/DataBase.sdat (ItemData, ActiveSkillData, PassiveSkillData,
//! ReactionSkillData, ChainData, CoopAttackData, DictionaryData, MusicData, StageData,
//! StageExData, StateData, EventMemoirsData, UnitData).
//!
//! Layout:
//!   u32le count
//!   [records: fixed-size structs of u32le fields, spanning bytes 4..str_start]
//!   [string pool: contiguous NUL-terminated UTF-8 strings from str_start..EOF]

const std = @import("std");

pub const DbdString = struct {
    off_pos: u32,
    text: []const u8,
};

pub const DbdTable = struct {
    str_start: u32,
    strings: []DbdString,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *DbdTable) void {
        self.allocator.free(self.strings);
    }
};

fn readU32LE(bytes: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, bytes[off..][0..4], .little);
}

fn isPrintableUtf8(s: []const u8) bool {
    if (s.len == 0) return false;
    if (!std.unicode.utf8ValidateSlice(s)) return false;
    for (s) |b| {
        if (b < 0x20 and b != '\n' and b != '\r' and b != '\t') return false;
    }
    return true;
}

fn findStrStart(data: []const u8, count: u32) ?u32 {
    if (count == 0 or data.len < 16) return null;
    const record_step: usize = @as(usize, count) * 4;
    const scan_limit = @min(data.len, 512);

    var i: usize = 4;
    while (i + 4 <= scan_limit) : (i += 4) {
        const val = readU32LE(data, i);
        if (val <= 4 or val >= data.len) continue;
        if (val % 4 != 0) continue;
        if (val > data.len - 2) continue;
        if ((@as(usize, val) - 4) % record_step != 0) continue;

        const rest = data[val..];
        const nul = std.mem.indexOfScalar(u8, rest, 0) orelse continue;
        if (!isPrintableUtf8(rest[0..nul])) continue;

        return val;
    }
    return null;
}

pub fn isTargetDbd(filename: []const u8) bool {
    const targets = [_][]const u8{
        "ActiveSkillData.bin",
        "ChainData.bin",
        "CoopAttackData.bin",
        "DictionaryData.bin",
        "EventMemoirsData.bin",
        "ItemData.bin",
        "MusicData.bin",
        "PassiveSkillData.bin",
        "ReactionSkillData.bin",
        "StageData.bin",
        "StageExData.bin",
        "StateData.bin",
        "SummonUnitData.bin",
        "TransformUnitData.bin",
        "WeaponData.bin",
    };
    for (targets) |t| {
        if (std.ascii.eqlIgnoreCase(filename, t)) return true;
    }
    return false;
}

pub fn parse(allocator: std.mem.Allocator, data: []const u8) !DbdTable {
    if (data.len < 16) return error.InvalidDbd;
    const count = readU32LE(data, 0);
    const str_start = findStrStart(data, count) orelse return error.NoStringTable;

    // Collect valid string-start offsets inside the string pool
    var valid_starts = std.AutoHashMap(u32, void).init(allocator);
    defer valid_starts.deinit();

    var pos: usize = str_start;
    try valid_starts.put(@intCast(pos), {});
    while (pos + 1 < data.len) : (pos += 1) {
        if (data[pos] == 0) {
            const next = pos + 1;
            if (next < data.len and data[next] != 0) {
                try valid_starts.put(@intCast(next), {});
            }
        }
    }

    var list: std.ArrayList(DbdString) = .empty;
    errdefer list.deinit(allocator);

    var ptr: usize = 4;
    while (ptr + 4 <= str_start) : (ptr += 4) {
        const off = readU32LE(data, ptr);
        if (off < str_start or off >= data.len) continue;
        if (!valid_starts.contains(off)) continue;

        const rest = data[off..];
        const nul = std.mem.indexOfScalar(u8, rest, 0) orelse continue;
        const text = rest[0..nul];
        if (!isPrintableUtf8(text)) continue;

        try list.append(allocator, .{
            .off_pos = @intCast(ptr),
            .text = text,
        });
    }

    return .{
        .str_start = str_start,
        .strings = try list.toOwnedSlice(allocator),
        .allocator = allocator,
    };
}

/// Rebuild a DBD file keeping struct bytes 0..str_start intact and rewriting string pointers.
/// Caller owns returned slice.
pub fn rebuild(
    allocator: std.mem.Allocator,
    orig: []const u8,
    table: *const DbdTable,
    new_texts: []const []const u8,
) ![]u8 {
    if (table.strings.len != new_texts.len) return error.LengthMismatch;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, orig[0..table.str_start]);

    for (table.strings, new_texts) |entry, txt| {
        const new_off: u32 = @intCast(out.items.len);
        std.mem.writeInt(u32, out.items[entry.off_pos..][0..4], new_off, .little);
        try out.appendSlice(allocator, txt);
        try out.append(allocator, 0);
    }

    return out.toOwnedSlice(allocator);
}
