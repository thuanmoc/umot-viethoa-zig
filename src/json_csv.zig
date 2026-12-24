//! JSON & CSV serialization helpers for Vietnamese translation workflow.

const std = @import("std");

pub const TranslationEntry = struct {
    file: []const u8,
    index: usize,
    off_pos: u32,
    original: []const u8,
    translation: []const u8,
};

pub fn writeJsonEscaped(list: *std.ArrayList(u8), allocator: std.mem.Allocator, s: []const u8) !void {
    try list.append(allocator, '"');
    for (s) |ch| {
        switch (ch) {
            '"' => try list.appendSlice(allocator, "\\\""),
            '\\' => try list.appendSlice(allocator, "\\\\"),
            '\n' => try list.appendSlice(allocator, "\\n"),
            '\r' => try list.appendSlice(allocator, "\\r"),
            '\t' => try list.appendSlice(allocator, "\\t"),
            0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => {
                var tmp: [6]u8 = undefined;
                const esc = try std.fmt.bufPrint(&tmp, "\\u{x:0>4}", .{ch});
                try list.appendSlice(allocator, esc);
            },
            else => try list.append(allocator, ch),
        }
    }
    try list.append(allocator, '"');
}

pub fn serializeJson(allocator: std.mem.Allocator, entries: []const TranslationEntry) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, "[\n");
    for (entries, 0..) |e, i| {
        var hdr: [128]u8 = undefined;
        try out.appendSlice(allocator, "  {");
        try out.appendSlice(allocator, "\"file\": ");
        try writeJsonEscaped(&out, allocator, e.file);
        const mid = try std.fmt.bufPrint(&hdr, ", \"index\": {d}, \"off_pos\": {d}, \"original\": ", .{ e.index, e.off_pos });
        try out.appendSlice(allocator, mid);
        try writeJsonEscaped(&out, allocator, e.original);
        try out.appendSlice(allocator, ", \"translation\": ");
        try writeJsonEscaped(&out, allocator, e.translation);
        if (i + 1 < entries.len) {
            try out.appendSlice(allocator, "},\n");
        } else {
            try out.appendSlice(allocator, "}\n");
        }
    }
    try out.appendSlice(allocator, "]\n");
    return out.toOwnedSlice(allocator);
}

fn writeCsvField(list: *std.ArrayList(u8), allocator: std.mem.Allocator, s: []const u8) !void {
    try list.append(allocator, '"');
    for (s) |ch| {
        if (ch == '"') {
            try list.appendSlice(allocator, "\"\"");
        } else {
            try list.append(allocator, ch);
        }
    }
    try list.append(allocator, '"');
}

pub fn serializeCsv(allocator: std.mem.Allocator, entries: []const TranslationEntry) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    // UTF-8 BOM for Excel compatibility with Vietnamese diacritics
    try out.appendSlice(allocator, "\xEF\xBB\xBFfile,index,off_pos,original,translation\r\n");
    for (entries) |e| {
        try writeCsvField(&out, allocator, e.file);
        var buf: [64]u8 = undefined;
        const mid = try std.fmt.bufPrint(&buf, ",{d},{d},", .{ e.index, e.off_pos });
        try out.appendSlice(allocator, mid);
        try writeCsvField(&out, allocator, e.original);
        try out.append(allocator, ',');
        try writeCsvField(&out, allocator, e.translation);
        try out.appendSlice(allocator, "\r\n");
    }
    return out.toOwnedSlice(allocator);
}

pub const ParsedEntries = struct {
    parsed: std.json.Parsed([]TranslationEntry),
};

pub fn parseJson(allocator: std.mem.Allocator, json_bytes: []const u8) !std.json.Parsed([]TranslationEntry) {
    return std.json.parseFromSlice([]TranslationEntry, allocator, json_bytes, .{
        .ignore_unknown_fields = true,
    });
}

fn readCsvField(allocator: std.mem.Allocator, src: []const u8, pos: *usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    if (pos.* < src.len and src[pos.*] == '"') {
        pos.* += 1; // skip opening quote
        while (pos.* < src.len) {
            const ch = src[pos.*];
            if (ch == '"') {
                if (pos.* + 1 < src.len and src[pos.* + 1] == '"') {
                    try out.append(allocator, '"');
                    pos.* += 2;
                } else {
                    pos.* += 1; // skip closing quote
                    break;
                }
            } else {
                try out.append(allocator, ch);
                pos.* += 1;
            }
        }
        // skip trailing delimiter if comma
        if (pos.* < src.len and src[pos.*] == ',') pos.* += 1;
    } else {
        while (pos.* < src.len and src[pos.*] != ',' and src[pos.*] != '\r' and src[pos.*] != '\n') {
            try out.append(allocator, src[pos.*]);
            pos.* += 1;
        }
        if (pos.* < src.len and src[pos.*] == ',') pos.* += 1;
    }

    return out.toOwnedSlice(allocator);
}

fn skipLineEnd(src: []const u8, pos: *usize) void {
    if (pos.* < src.len and src[pos.*] == '\r') pos.* += 1;
    if (pos.* < src.len and src[pos.*] == '\n') pos.* += 1;
}

pub const OwnedEntries = struct {
    items: []TranslationEntry,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *OwnedEntries) void {
        self.arena.deinit();
    }
};

/// Parse RFC-4180 CSV exported by serializeCsv (header: file,index,off_pos,original,translation).
/// Handles UTF-8 BOM, quoted fields, escaped quotes, and multiline strings.
pub fn parseCsv(backing_allocator: std.mem.Allocator, raw_bytes: []const u8) !OwnedEntries {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    errdefer arena.deinit();
    const alloc = arena.allocator();

    var src = raw_bytes;
    if (src.len >= 3 and src[0] == 0xEF and src[1] == 0xBB and src[2] == 0xBF) {
        src = src[3..];
    }

    var list: std.ArrayList(TranslationEntry) = .empty;
    var pos: usize = 0;

    // Skip header line
    while (pos < src.len and src[pos] != '\n') pos += 1;
    skipLineEnd(src, &pos);

    while (pos < src.len) {
        if (src[pos] == '\r' or src[pos] == '\n') {
            skipLineEnd(src, &pos);
            continue;
        }
        const file = try readCsvField(alloc, src, &pos);
        const idx_str = try readCsvField(alloc, src, &pos);
        const off_str = try readCsvField(alloc, src, &pos);
        const original = try readCsvField(alloc, src, &pos);
        const translation = try readCsvField(alloc, src, &pos);
        skipLineEnd(src, &pos);

        const idx = std.fmt.parseInt(usize, std.mem.trim(u8, idx_str, " \t"), 10) catch 0;
        const off_pos = std.fmt.parseInt(u32, std.mem.trim(u8, off_str, " \t"), 10) catch continue;

        try list.append(alloc, .{
            .file = file,
            .index = idx,
            .off_pos = off_pos,
            .original = original,
            .translation = translation,
        });
    }

    return .{
        .items = try list.toOwnedSlice(alloc),
        .arena = arena,
    };
}
