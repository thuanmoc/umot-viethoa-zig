//! Steam PAK (.sdat) archive reader & writer for Utawarerumono: Mask of Truth
//! Format (verified against Data/ENG/ScriptEvent.sdat):
//!   Section 1: 12-byte name ("Filename    "), u32le total_section_len (includes 16-byte header)
//!              followed by u32le[count] relative offsets (from data start) and null-terminated UTF-8 names
//!              padded with 0x00 to 8-byte boundary
//!   Section 2: 12-byte name ("Pack        "), u32le total_section_len (includes 16-byte header)
//!              followed by u32le count, then count * (u32le offset, u32le length)
//!              padded with 0x00 to 16-byte boundary
//!   Payload:   raw entry bytes at each entry's offset (16-byte aligned)

const std = @import("std");

pub const SectionHeader = struct {
    name: [12]u8,
    total_len: u32,
};

pub const Entry = struct {
    filename: []const u8,
    offset: u32,
    length: u32,
    data: []const u8,
};

pub const OutEntry = struct {
    filename: []const u8,
    data: []const u8,
};

pub const Archive = struct {
    entries: []Entry,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Archive) void {
        self.allocator.free(self.entries);
    }
};

fn readU32LE(bytes: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, bytes[off..][0..4], .little);
}

fn appendU32LE(list: *std.ArrayList(u8), allocator: std.mem.Allocator, val: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, val, .little);
    try list.appendSlice(allocator, &buf);
}

fn alignUp(val: usize, alignment: usize) usize {
    const rem = val % alignment;
    if (rem == 0) return val;
    return val + (alignment - rem);
}

fn padTo(list: *std.ArrayList(u8), allocator: std.mem.Allocator, alignment: usize) !void {
    const target = alignUp(list.items.len, alignment);
    if (target > list.items.len) {
        try list.appendNTimes(allocator, 0, target - list.items.len);
    }
}

pub fn parse(allocator: std.mem.Allocator, file_bytes: []const u8) !Archive {
    if (file_bytes.len < 16) return error.InvalidPak;

    const sec1_name = file_bytes[0..12];
    if (!std.mem.eql(u8, sec1_name, "Filename    ")) {
        return error.UnsupportedPakFormat;
    }
    const sec1_total_len = readU32LE(file_bytes, 12);
    if (sec1_total_len < 16 or sec1_total_len > file_bytes.len) {
        return error.InvalidPak;
    }

    const sec1_data = file_bytes[16..sec1_total_len];
    if (sec1_data.len < 4) return error.InvalidPak;

    const first_name_off = readU32LE(sec1_data, 0);
    if (first_name_off % 4 != 0 or first_name_off > sec1_data.len) {
        return error.InvalidPak;
    }
    const count: usize = first_name_off / 4;

    const sec2_pos = alignUp(sec1_total_len, 8);
    if (sec2_pos + 20 > file_bytes.len) return error.InvalidPak;

    const sec2_name = file_bytes[sec2_pos..][0..12];
    if (!std.mem.eql(u8, sec2_name, "Pack        ")) {
        return error.InvalidPak;
    }
    const sec2_count = readU32LE(file_bytes, sec2_pos + 16);
    if (sec2_count != count) return error.InvalidPak;

    const table_start = sec2_pos + 20;
    if (table_start + count * 8 > file_bytes.len) return error.InvalidPak;

    const entries = try allocator.alloc(Entry, count);
    errdefer allocator.free(entries);

    for (0..count) |i| {
        const name_off = readU32LE(sec1_data, i * 4);
        if (name_off >= sec1_data.len) return error.InvalidPak;
        const name_slice = sec1_data[name_off..];
        const nul_idx = std.mem.indexOfScalar(u8, name_slice, 0) orelse return error.InvalidPak;

        const entry_off = readU32LE(file_bytes, table_start + i * 8);
        const entry_len = readU32LE(file_bytes, table_start + i * 8 + 4);
        if (@as(usize, entry_off) + @as(usize, entry_len) > file_bytes.len) {
            return error.InvalidPak;
        }

        entries[i] = .{
            .filename = name_slice[0..nul_idx],
            .offset = entry_off,
            .length = entry_len,
            .data = file_bytes[entry_off .. entry_off + entry_len],
        };
    }

    return .{
        .entries = entries,
        .allocator = allocator,
    };
}

/// Serialize entries into Steam PAK (.sdat) format.
/// Caller owns returned slice.
pub fn build(allocator: std.mem.Allocator, entries: []const OutEntry) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    // Build Section 1: "Filename    "
    var names_buf: std.ArrayList(u8) = .empty;
    defer names_buf.deinit(allocator);

    const offsets_size: usize = entries.len * 4;
    for (entries) |e| {
        try names_buf.appendSlice(allocator, e.filename);
        try names_buf.append(allocator, 0);
    }

    const sec1_total_len: u32 = @intCast(16 + offsets_size + names_buf.items.len);
    try out.appendSlice(allocator, "Filename    ");
    try appendU32LE(&out, allocator, sec1_total_len);

    var cur_name_off: usize = offsets_size;
    for (entries) |e| {
        try appendU32LE(&out, allocator, @intCast(cur_name_off));
        cur_name_off += e.filename.len + 1;
    }
    try out.appendSlice(allocator, names_buf.items);
    try padTo(&out, allocator, 8);

    // Build Section 2: "Pack        "
    const sec2_total_len: u32 = @intCast(16 + 4 + entries.len * 8);
    try out.appendSlice(allocator, "Pack        ");
    try appendU32LE(&out, allocator, sec2_total_len);
    try appendU32LE(&out, allocator, @intCast(entries.len));

    const payload_start = alignUp(out.items.len + entries.len * 8, 16);
    var cur_data_off: usize = payload_start;
    for (entries) |e| {
        try appendU32LE(&out, allocator, @intCast(cur_data_off));
        try appendU32LE(&out, allocator, @intCast(e.data.len));
        cur_data_off = alignUp(cur_data_off + e.data.len, 16);
    }
    try padTo(&out, allocator, 16);

    // Write payload entries
    for (entries) |e| {
        try out.appendSlice(allocator, e.data);
        try padTo(&out, allocator, 16);
    }

    return out.toOwnedSlice(allocator);
}
