//! Steam .tex (LZ77/LZSS compressed ABGR 32-bit texture) decoder & encoder.
//! Verified against Data/ENG/Texture/title.tex & font.tex + AquaPlusEditor TEX.cs.

const std = @import("std");

pub const TexHeader = struct {
    unk_a: u32,
    unk_b: u32,
    width: u16,
    height: u16,
    compressed: bool,
};

pub const Texture = struct {
    header: TexHeader,
    /// Raw ABGR bytes (little-endian: R, G, B, A per pixel), top-down, width * height * 4 bytes
    rgba: []u8,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Texture) void {
        self.allocator.free(self.rgba);
    }
};

fn readU32LE(bytes: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, bytes[off..][0..4], .little);
}

fn readU16LE(bytes: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, bytes[off..][0..2], .little);
}

fn appendU32LE(list: *std.ArrayList(u8), allocator: std.mem.Allocator, val: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, val, .little);
    try list.appendSlice(allocator, &buf);
}

fn appendU16LE(list: *std.ArrayList(u8), allocator: std.mem.Allocator, val: u16) !void {
    var buf: [2]u8 = undefined;
    std.mem.writeInt(u16, &buf, val, .little);
    try list.appendSlice(allocator, &buf);
}

pub fn lzssDecompress(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    if (src.len < 16) return error.InvalidLz77;
    if (!std.mem.eql(u8, src[0..4], "LZ77")) return error.InvalidLz77;

    const out_size = readU32LE(src, 4);
    const op_count = readU32LE(src, 8);
    const data_off = readU32LE(src, 12);
    if (data_off < 16 or data_off > src.len) return error.InvalidLz77;

    const dst = try allocator.alloc(u8, out_size);
    errdefer allocator.free(dst);

    var flag_pos: usize = 16;
    var data_pos: usize = data_off;
    var cur_flag: u8 = 0;
    var bit_count: u8 = 0;
    var x: usize = 0;

    for (0..op_count) |_| {
        if (bit_count == 0) {
            if (flag_pos >= data_off) return error.InvalidLz77;
            cur_flag = src[flag_pos];
            flag_pos += 1;
            bit_count = 8;
        }

        if ((cur_flag & 0x80) != 0) {
            if (data_pos + 2 > src.len) return error.InvalidLz77;
            const offset: usize = src[data_pos];
            const amount: usize = @as(usize, src[data_pos + 1]) + 3;
            data_pos += 2;
            if (offset == 0 or offset > x or x + amount > dst.len) return error.InvalidLz77;
            for (0..amount) |i| {
                dst[x + i] = dst[x - offset + i];
            }
            x += amount;
        } else {
            if (data_pos >= src.len or x >= dst.len) return error.InvalidLz77;
            dst[x] = src[data_pos];
            x += 1;
            data_pos += 1;
        }

        cur_flag <<= 1;
        bit_count -= 1;
    }

    return dst;
}

pub fn lzssCompress(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var flags: std.ArrayList(u8) = .empty;
    defer flags.deinit(allocator);
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(allocator);

    var ops: u32 = 0;
    var cur_flag: u8 = 0;
    var bit_count: u3 = 0;
    var i: usize = 0;

    while (i < input.len) {
        const remaining = @min(@as(usize, 255), input.len - i);
        var best_off: usize = 0;
        var best_len: usize = 0;

        if (remaining >= 3) {
            const max_off = @min(@as(usize, 255), i);
            var off: usize = 3;
            while (off <= max_off) : (off += 1) {
                if (input[i - off] == input[i] and input[i - off + 1] == input[i + 1] and input[i - off + 2] == input[i + 2]) {
                    var match_len: usize = 3;
                    const cap = @min(remaining - 1, off);
                    while (match_len < cap and input[i - off + match_len] == input[i + match_len]) {
                        match_len += 1;
                    }
                    if (match_len > best_len) {
                        best_len = match_len;
                        best_off = off;
                        if (best_len >= 254) break;
                    }
                }
            }
        }

        if (best_len >= 3) {
            cur_flag |= @as(u8, 1) << (7 - bit_count);
            try data.append(allocator, @intCast(best_off));
            try data.append(allocator, @intCast(best_len - 3));
            i += best_len;
        } else {
            try data.append(allocator, input[i]);
            i += 1;
        }

        ops += 1;
        if (bit_count == 7) {
            try flags.append(allocator, cur_flag);
            cur_flag = 0;
            bit_count = 0;
        } else {
            bit_count += 1;
        }
    }

    if (bit_count != 0) {
        try flags.append(allocator, cur_flag);
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, "LZ77");
    try appendU32LE(&out, allocator, @intCast(input.len));
    try appendU32LE(&out, allocator, ops);
    try appendU32LE(&out, allocator, @intCast(16 + flags.items.len));
    try out.appendSlice(allocator, flags.items);
    try out.appendSlice(allocator, data.items);

    return out.toOwnedSlice(allocator);
}

pub fn decode(allocator: std.mem.Allocator, file_bytes: []const u8) !Texture {
    if (file_bytes.len < 32) return error.InvalidTex;
    if (!std.mem.eql(u8, file_bytes[0..12], "Texture     ")) return error.InvalidTex;

    const unk_a = readU32LE(file_bytes, 16);
    const unk_b = readU32LE(file_bytes, 20);
    const data_len = readU32LE(file_bytes, 24);
    const width = readU16LE(file_bytes, 28);
    const height = readU16LE(file_bytes, 30);

    if (32 + data_len > file_bytes.len) return error.InvalidTex;
    const payload = file_bytes[32 .. 32 + data_len];

    const compressed = payload.len >= 4 and std.mem.eql(u8, payload[0..4], "LZ77");
    const rgba = if (compressed)
        try lzssDecompress(allocator, payload)
    else blk: {
        const copy = try allocator.alloc(u8, payload.len);
        @memcpy(copy, payload);
        break :blk copy;
    };

    return .{
        .header = .{
            .unk_a = unk_a,
            .unk_b = unk_b,
            .width = width,
            .height = height,
            .compressed = compressed,
        },
        .rgba = rgba,
        .allocator = allocator,
    };
}

/// Write a top-down 32-bit BGRA BMP file (swaps R/B from TEX's RGBA order).
pub fn writeBmp(allocator: std.mem.Allocator, tex: *const Texture) ![]u8 {
    const w: usize = tex.header.width;
    const h: usize = tex.header.height;
    const pix_size: usize = w * h * 4;
    const file_size: u32 = @intCast(54 + pix_size);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, file_size);

    // BITMAPFILEHEADER (14 bytes)
    try out.appendSlice(allocator, "BM");
    try appendU32LE(&out, allocator, file_size);
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 54);

    // BITMAPINFOHEADER (40 bytes)
    try appendU32LE(&out, allocator, 40);
    try appendU32LE(&out, allocator, @intCast(w));
    // Negative height = top-down bitmap
    const neg_h: i32 = -@as(i32, @intCast(h));
    var nh_buf: [4]u8 = undefined;
    std.mem.writeInt(i32, &nh_buf, neg_h, .little);
    try out.appendSlice(allocator, &nh_buf);
    try appendU16LE(&out, allocator, 1); // planes
    try appendU16LE(&out, allocator, 32); // bpp
    try appendU32LE(&out, allocator, 0); // BI_RGB
    try appendU32LE(&out, allocator, @intCast(pix_size));
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 0);

    // Swap R <-> B (TEX stores R,G,B,A; BMP stores B,G,R,A)
    var i: usize = 0;
    while (i + 3 < tex.rgba.len) : (i += 4) {
        try out.append(allocator, tex.rgba[i + 2]);
        try out.append(allocator, tex.rgba[i + 1]);
        try out.append(allocator, tex.rgba[i + 0]);
        try out.append(allocator, tex.rgba[i + 3]);
    }

    return out.toOwnedSlice(allocator);
}

/// Encode raw 32-bit BGRA BMP back into Steam .tex (LZ77 compressed).
/// If `orig_tex` is provided, preserves its exact header flags (unk_a, unk_b)
/// and any trailing metadata sections (such as "Parts       ") with 8-byte alignment!
pub fn encodeFromBmp(allocator: std.mem.Allocator, bmp_bytes: []const u8, orig_tex: ?[]const u8) ![]u8 {
    if (bmp_bytes.len < 54 or bmp_bytes[0] != 'B' or bmp_bytes[1] != 'M') return error.InvalidBmp;

    const pix_off = readU32LE(bmp_bytes, 10);
    const w_raw = std.mem.readInt(i32, bmp_bytes[18..22], .little);
    const h_raw = std.mem.readInt(i32, bmp_bytes[22..26], .little);
    const bpp = readU16LE(bmp_bytes, 28);
    if (bpp != 32 or w_raw <= 0 or h_raw == 0) return error.UnsupportedBmp;

    const w: usize = @intCast(w_raw);
    const top_down = h_raw < 0;
    const h: usize = @intCast(if (top_down) -h_raw else h_raw);
    const pix_size = w * h * 4;
    if (pix_off + pix_size > bmp_bytes.len) return error.InvalidBmp;

    var unk_a: u32 = 0x00004000;
    var unk_b: u32 = 0x08100000;
    var trailing: []const u8 = &.{};
    if (orig_tex) |orig| {
        if (orig.len >= 32 and std.mem.eql(u8, orig[0..12], "Texture     ")) {
            const orig_sec_len = readU32LE(orig, 12);
            unk_a = readU32LE(orig, 16);
            unk_b = readU32LE(orig, 20);
            const rem = orig_sec_len % 8;
            const tail_start = if (rem == 0) orig_sec_len else orig_sec_len + (8 - rem);
            if (tail_start < orig.len) {
                trailing = orig[tail_start..];
            }
        }
    }

    const rgba = try allocator.alloc(u8, pix_size);
    defer allocator.free(rgba);

    for (0..h) |y| {
        const src_y = if (top_down) y else (h - 1 - y);
        const src_row = pix_off + src_y * w * 4;
        const dst_row = y * w * 4;
        for (0..w) |x| {
            const s = src_row + x * 4;
            const d = dst_row + x * 4;
            rgba[d + 0] = bmp_bytes[s + 2]; // R
            rgba[d + 1] = bmp_bytes[s + 1]; // G
            rgba[d + 2] = bmp_bytes[s + 0]; // B
            rgba[d + 3] = bmp_bytes[s + 3]; // A
        }
    }

    const compressed = try lzssCompress(allocator, rgba);
    defer allocator.free(compressed);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    const total_len: u32 = @intCast(32 + compressed.len);
    try out.appendSlice(allocator, "Texture     ");
    try appendU32LE(&out, allocator, total_len);
    try appendU32LE(&out, allocator, unk_a);
    try appendU32LE(&out, allocator, unk_b);
    try appendU32LE(&out, allocator, @intCast(compressed.len));
    try appendU16LE(&out, allocator, @intCast(w));
    try appendU16LE(&out, allocator, @intCast(h));
    try out.appendSlice(allocator, compressed);

    if (trailing.len > 0) {
        const rem = out.items.len % 8;
        if (rem != 0) {
            try out.appendNTimes(allocator, 0, 8 - rem);
        }
        try out.appendSlice(allocator, trailing);
    }

    return out.toOwnedSlice(allocator);
}
