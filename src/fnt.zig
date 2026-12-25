//! Steam Font.fnt reader, writer & Vietnamese glyph injector using Win32 GDI.
//! Supports:
//!   - Unifying ASCII (0x21..0x7E) + all 134 Vietnamese diacritic characters from one font
//!   - Exporting `viethoa_widths.bin` (per-character proportional advance widths for dinput8.dll)
//!   - Both proportional (left-aligned) and monospace (centered) glyph placement

const std = @import("std");

pub const GlyphEntry = struct {
    utf8_key: [4]u8,
    u: f32,
    v: f32,
};

pub const WidthEntry = extern struct {
    key: u32,
    scale_bits: u32, // IEEE-754 f32 bit pattern (advance_px / 32.0f)
};

pub const FontFile = struct {
    font_size: u32,
    entries: []GlyphEntry,
    unk_a: u32,
    unk_b: u32,
    tex_width: u16,
    tex_height: u16,
    /// Raw BGRA/ARGB 32-bit pixels (tex_width * tex_height * 4 bytes)
    pixels: []u8,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *FontFile) void {
        self.allocator.free(self.entries);
        self.allocator.free(self.pixels);
    }
};

/// Standard 134 Vietnamese diacritic characters (uppercase + lowercase)
pub const vietnamese_chars: []const u8 =
    "ÀÁÂÃÈÉÊÌÍÒÓÔÕÙÚÝ" ++
    "àáâãèéêìíòóôõùúý" ++
    "ĂăĐđĨĩŨũƠơƯư" ++
    "ẠạẢảẤấẦầẨẩẪẫẬậ" ++
    "ẮắẰằẲẳẴẵẶặ" ++
    "ẸẹẺẻẼẽẾếỀềỂểỄễỆệ" ++
    "ỈỉỊịỌọỎỏỐốỒồỔổỖỗỘộ" ++
    "ỚớỜờỞởỠỡỢợỤụỦủ" ++
    "ỨứỪừỬửỮữỰựỲỳỴỵỶỷỸỹ";

fn readU32LE(bytes: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, bytes[off..][0..4], .little);
}

fn readU16LE(bytes: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, bytes[off..][0..2], .little);
}

fn readF32LE(bytes: []const u8, off: usize) f32 {
    const bits = readU32LE(bytes, off);
    return @bitCast(bits);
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

fn appendF32LE(list: *std.ArrayList(u8), allocator: std.mem.Allocator, val: f32) !void {
    const bits: u32 = @bitCast(val);
    try appendU32LE(list, allocator, bits);
}

fn alignUp(val: usize, alignment: usize) usize {
    const rem = val % alignment;
    if (rem == 0) return val;
    return val + (alignment - rem);
}

/// Encode a UTF-8 codepoint into the 4-byte reversed key used by Steam Font.fnt
pub fn encodeUtf8Key(cp: u21) [4]u8 {
    var tmp: [4]u8 = .{ 0, 0, 0, 0 };
    const len = std.unicode.utf8Encode(cp, &tmp) catch return .{ 0, 0, 0, 0 };
    var key: [4]u8 = .{ 0, 0, 0, 0 };
    for (0..len) |i| {
        key[i] = tmp[len - 1 - i];
    }
    return key;
}

pub fn keyToU32(key: [4]u8) u32 {
    return std.mem.readInt(u32, &key, .little);
}

pub fn parse(allocator: std.mem.Allocator, data: []const u8) !FontFile {
    if (data.len < 24) return error.InvalidFnt;
    if (!std.mem.eql(u8, data[0..12], "Table       ")) return error.InvalidFnt;

    const table_len = readU32LE(data, 12);
    const font_size = readU32LE(data, 16);
    const entry_count = readU32LE(data, 20);
    if (24 + entry_count * 12 > data.len) return error.InvalidFnt;

    const entries = try allocator.alloc(GlyphEntry, entry_count);
    errdefer allocator.free(entries);

    for (0..entry_count) |i| {
        const off = 24 + i * 12;
        entries[i] = .{
            .utf8_key = data[off..][0..4].*,
            .u = readF32LE(data, off + 4),
            .v = readF32LE(data, off + 8),
        };
    }

    const tex_pos = alignUp(table_len, 8);
    if (tex_pos + 32 > data.len) return error.InvalidFnt;
    if (!std.mem.eql(u8, data[tex_pos..][0..12], "Texture     ")) return error.InvalidFnt;

    const unk_a = readU32LE(data, tex_pos + 16);
    const unk_b = readU32LE(data, tex_pos + 20);
    const tex_size = readU32LE(data, tex_pos + 24);
    const tex_width = readU16LE(data, tex_pos + 28);
    const tex_height = readU16LE(data, tex_pos + 30);

    const pix_start = tex_pos + 32;
    if (pix_start + tex_size > data.len) return error.InvalidFnt;

    const pixels = try allocator.alloc(u8, tex_size);
    errdefer allocator.free(pixels);
    @memcpy(pixels, data[pix_start .. pix_start + tex_size]);

    return .{
        .font_size = font_size,
        .entries = entries,
        .unk_a = unk_a,
        .unk_b = unk_b,
        .tex_width = tex_width,
        .tex_height = tex_height,
        .pixels = pixels,
        .allocator = allocator,
    };
}

pub fn serialize(allocator: std.mem.Allocator, fnt: *const FontFile) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    const table_len: u32 = @intCast(24 + fnt.entries.len * 12);
    try out.appendSlice(allocator, "Table       ");
    try appendU32LE(&out, allocator, table_len);
    try appendU32LE(&out, allocator, fnt.font_size);
    try appendU32LE(&out, allocator, @intCast(fnt.entries.len));

    for (fnt.entries) |e| {
        try out.appendSlice(allocator, &e.utf8_key);
        try appendF32LE(&out, allocator, e.u);
        try appendF32LE(&out, allocator, e.v);
    }

    const padded_table = alignUp(out.items.len, 8);
    if (padded_table > out.items.len) {
        try out.appendNTimes(allocator, 0, padded_table - out.items.len);
    }

    const tex_size: u32 = @intCast(fnt.pixels.len);
    const tex_section_len: u32 = 32 + tex_size;
    try out.appendSlice(allocator, "Texture     ");
    try appendU32LE(&out, allocator, tex_section_len);
    try appendU32LE(&out, allocator, fnt.unk_a);
    try appendU32LE(&out, allocator, fnt.unk_b);
    try appendU32LE(&out, allocator, tex_size);
    try appendU16LE(&out, allocator, fnt.tex_width);
    try appendU16LE(&out, allocator, fnt.tex_height);
    try out.appendSlice(allocator, fnt.pixels);

    return out.toOwnedSlice(allocator);
}

// ============================================================
// Win32 GDI glyph rasterizer (no external dependencies)
// ============================================================

const HDC = *opaque {};
const HFONT = *opaque {};
const HGDIOBJ = *opaque {};
const HWND = ?*opaque {};
const DWORD = u32;
const UINT = u32;
const BOOL = c_int;

const GGO_GRAY8_BITMAP: UINT = 6;
const GDI_ERROR: DWORD = 0xFFFFFFFF;
const DEFAULT_CHARSET: DWORD = 1;
const OUT_TT_PRECIS: DWORD = 4;
const CLIP_DEFAULT_PRECIS: DWORD = 0;
const ANTIALIASED_QUALITY: DWORD = 4;
const DEFAULT_PITCH: DWORD = 0;

const FIXED = extern struct {
    fract: u16,
    value: i16,
};

const MAT2 = extern struct {
    eM11: FIXED,
    eM12: FIXED,
    eM21: FIXED,
    eM22: FIXED,
};

const POINT = extern struct {
    x: i32,
    y: i32,
};

const GLYPHMETRICS = extern struct {
    gmBlackBoxX: UINT,
    gmBlackBoxY: UINT,
    gmptGlyphOrigin: POINT,
    gmCellIncX: i16,
    gmCellIncY: i16,
};

extern "user32" fn GetDC(hWnd: HWND) callconv(.winapi) ?HDC;
extern "user32" fn ReleaseDC(hWnd: HWND, hDC: HDC) callconv(.winapi) c_int;
extern "gdi32" fn CreateCompatibleDC(hdc: ?HDC) callconv(.winapi) ?HDC;
extern "gdi32" fn DeleteDC(hdc: HDC) callconv(.winapi) BOOL;
extern "gdi32" fn CreateFontW(
    cHeight: c_int,
    cWidth: c_int,
    cEscapement: c_int,
    cOrientation: c_int,
    cWeight: c_int,
    bItalic: DWORD,
    bUnderline: DWORD,
    bStrikeOut: DWORD,
    iCharSet: DWORD,
    iOutPrecision: DWORD,
    iClipPrecision: DWORD,
    iQuality: DWORD,
    iPitchAndFamily: DWORD,
    pszFaceName: [*:0]const u16,
) callconv(.winapi) ?HFONT;
extern "gdi32" fn SelectObject(hdc: HDC, h: HGDIOBJ) callconv(.winapi) ?HGDIOBJ;
extern "gdi32" fn DeleteObject(ho: HGDIOBJ) callconv(.winapi) BOOL;
extern "gdi32" fn GetGlyphOutlineW(
    hdc: HDC,
    uChar: UINT,
    fuFormat: UINT,
    lpgm: *GLYPHMETRICS,
    cjBuffer: DWORD,
    pvBuffer: ?*anyopaque,
    lpmat2: *const MAT2,
) callconv(.winapi) DWORD;

const identity_mat = MAT2{
    .eM11 = .{ .fract = 0, .value = 1 },
    .eM12 = .{ .fract = 0, .value = 0 },
    .eM21 = .{ .fract = 0, .value = 0 },
    .eM22 = .{ .fract = 0, .value = 1 },
};

fn clearCell(pixels: []u8, tex_w: usize, gx: usize, gy: usize, cell: usize) void {
    for (0..cell) |dy| {
        const row_off = (gy + dy) * tex_w + gx;
        for (0..cell) |dx| {
            const off = (row_off + dx) * 4;
            pixels[off + 0] = 0xFF;
            pixels[off + 1] = 0xFF;
            pixels[off + 2] = 0xFF;
            pixels[off + 3] = 0x00;
        }
    }
}

/// Returns the glyph's proportional advance width in pixels (at `cell` scale).
fn renderGlyph(
    hdc: HDC,
    allocator: std.mem.Allocator,
    glyph_buf: *std.ArrayList(u8),
    pixels: []u8,
    tex_w: usize,
    gx: usize,
    gy: usize,
    cell: usize,
    cp: u21,
    left_align: bool,
) !f32 {
    clearCell(pixels, tex_w, gx, gy, cell);

    var gm: GLYPHMETRICS = undefined;
    const sz = GetGlyphOutlineW(hdc, @intCast(cp), GGO_GRAY8_BITMAP, &gm, 0, null, &identity_mat);
    if (sz == GDI_ERROR or sz == 0) {
        // Space or invisible glyph: still report its real advance
        const adv: f32 = if (sz != GDI_ERROR and gm.gmCellIncX > 0) @floatFromInt(gm.gmCellIncX) else 7.0;
        return adv;
    }

    try glyph_buf.resize(allocator, sz);
    const sz2 = GetGlyphOutlineW(hdc, @intCast(cp), GGO_GRAY8_BITMAP, &gm, sz, glyph_buf.items.ptr, &identity_mat);
    if (sz2 == GDI_ERROR) return 16.0;

    const stride = alignUp(gm.gmBlackBoxX, 4);
    const baseline_y: i32 = @intCast(cell - 8); // y = 24 prevents descender (g/p/q/y/j/ỵ) clipping at y=31
    const half_w: i32 = @intCast(cell / 2);

    var dst_x0: i32 = 0;
    if (left_align) {
        // Use TRUE GDI bearing origin (do NOT clamp origin to 0!) so accented letters
        // like `ì`, `ề`, `ổ`, `ừ` align their base letter stem identically to `i`, `e`, `o`, `u`!
        dst_x0 = 2 + gm.gmptGlyphOrigin.x;
    } else {
        // Monospace mode: center cleanly in half-width cell [0..15]
        const bw: i32 = @intCast(gm.gmBlackBoxX);
        dst_x0 = @divTrunc(half_w - bw, 2);
        if (dst_x0 < 0) dst_x0 = 0;
    }
    const dst_y0: i32 = baseline_y - gm.gmptGlyphOrigin.y;

    for (0..gm.gmBlackBoxY) |row| {
        const dy = dst_y0 + @as(i32, @intCast(row));
        // Keep a 1px transparent guard at top (y=0) and bottom (y=31) to prevent GPU bilinear UV bleeding
        if (dy < 1 or dy >= @as(i32, @intCast(cell)) - 1) continue;
        for (0..gm.gmBlackBoxX) |col| {
            const dx = dst_x0 + @as(i32, @intCast(col));
            if (dx < 0 or dx >= @as(i32, @intCast(cell))) continue;

            const g8 = glyph_buf.items[row * stride + col];
            if (g8 == 0) continue;
            const alpha_u32: u32 = @min(255, (@as(u32, g8) * 255) / 64);
            const off = ((gy + @as(usize, @intCast(dy))) * tex_w + (gx + @as(usize, @intCast(dx)))) * 4;
            pixels[off + 0] = 0xFF;
            pixels[off + 1] = 0xFF;
            pixels[off + 2] = 0xFF;
            pixels[off + 3] = @intCast(alpha_u32);
        }
    }

    const raw_adv: f32 = @floatFromInt(@max(3, gm.gmCellIncX));
    return raw_adv; // exact GDI natural advance width (no artificial +1px gap!)
}

pub const PatchResult = struct {
    added: usize,
    replaced: usize,
    widths: []WidthEntry,
};

fn widthLessThan(_: void, a: WidthEntry, b: WidthEntry) bool {
    return a.key < b.key;
}

/// Serialize sorted width table for dinput8.dll:
///   u32 count, followed by count * (u32 key, u32 f32_scale_bits)
pub fn serializeWidths(allocator: std.mem.Allocator, widths: []const WidthEntry) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try appendU32LE(&out, allocator, @intCast(widths.len));
    for (widths) |w| {
        try appendU32LE(&out, allocator, w.key);
        try appendU32LE(&out, allocator, w.scale_bits);
    }
    return out.toOwnedSlice(allocator);
}

pub fn patchVietnamese(
    allocator: std.mem.Allocator,
    fnt: *FontFile,
    font_name_utf8: []const u8,
    px_height: i32,
    unify_ascii: bool,
    weight: c_int,
    left_align: bool,
) !PatchResult {
    const cell: usize = fnt.font_size;
    const cell_f: f32 = @floatFromInt(cell);
    const cols: usize = fnt.tex_width / cell;

    var key_to_idx = std.AutoHashMap([4]u8, usize).init(allocator);
    defer key_to_idx.deinit();
    for (fnt.entries, 0..) |e, i| {
        try key_to_idx.put(e.utf8_key, i);
    }

    var missing: std.ArrayList(u21) = .empty;
    defer missing.deinit(allocator);

    var it = (try std.unicode.Utf8View.init(vietnamese_chars)).iterator();
    while (it.nextCodepoint()) |cp| {
        const key = encodeUtf8Key(cp);
        if (!key_to_idx.contains(key)) {
            try missing.append(allocator, cp);
        }
    }

    if (unify_ascii) {
        var cp: u21 = 0x21;
        while (cp <= 0x7E) : (cp += 1) {
            const key = encodeUtf8Key(cp);
            if (!key_to_idx.contains(key)) {
                try missing.append(allocator, cp);
            }
        }
    }

    const total_slots_needed = fnt.entries.len + missing.items.len;
    const rows_needed = (total_slots_needed + cols - 1) / cols;
    const old_height: usize = fnt.tex_height;
    const new_height: usize = @max(old_height, rows_needed * cell);

    const new_pix_size = @as(usize, fnt.tex_width) * new_height * 4;
    const new_pixels = try allocator.alloc(u8, new_pix_size);
    errdefer allocator.free(new_pixels);

    var p: usize = 0;
    while (p < new_pix_size) : (p += 4) {
        new_pixels[p + 0] = 0xFF;
        new_pixels[p + 1] = 0xFF;
        new_pixels[p + 2] = 0xFF;
        new_pixels[p + 3] = 0x00;
    }
    @memcpy(new_pixels[0..fnt.pixels.len], fnt.pixels);

    const new_h_f: f32 = @floatFromInt(new_height);
    const old_h_f: f32 = @floatFromInt(old_height);
    const new_entries = try allocator.alloc(GlyphEntry, fnt.entries.len + missing.items.len);
    errdefer allocator.free(new_entries);

    for (fnt.entries, 0..) |e, i| {
        const y_px = @round(e.v * old_h_f);
        new_entries[i] = .{
            .utf8_key = e.utf8_key,
            .u = e.u,
            .v = y_px / new_h_f,
        };
    }

    const screen_dc = GetDC(null);
    defer if (screen_dc) |dc| {
        _ = ReleaseDC(null, dc);
    };
    const hdc = CreateCompatibleDC(screen_dc) orelse return error.GdiError;
    defer _ = DeleteDC(hdc);

    const font_name_w = try std.unicode.utf8ToUtf16LeAllocZ(allocator, font_name_utf8);
    defer allocator.free(font_name_w);

    const hfont = CreateFontW(
        -px_height,
        0,
        0,
        0,
        weight,
        0,
        0,
        0,
        DEFAULT_CHARSET,
        OUT_TT_PRECIS,
        CLIP_DEFAULT_PRECIS,
        ANTIALIASED_QUALITY,
        DEFAULT_PITCH,
        font_name_w.ptr,
    ) orelse return error.GdiError;
    defer _ = DeleteObject(@ptrCast(hfont));

    const old_obj = SelectObject(hdc, @ptrCast(hfont));
    defer if (old_obj) |o| {
        _ = SelectObject(hdc, o);
    };

    const tex_w: usize = fnt.tex_width;
    const tex_w_f: f32 = @floatFromInt(tex_w);

    var glyph_buf: std.ArrayList(u8) = .empty;
    defer glyph_buf.deinit(allocator);

    var widths: std.ArrayList(WidthEntry) = .empty;
    errdefer widths.deinit(allocator);

    // Measure space character ' ' for proportional spacing (tighter factor matches native look)
    var space_gm: GLYPHMETRICS = undefined;
    _ = GetGlyphOutlineW(hdc, ' ', GGO_GRAY8_BITMAP, &space_gm, 0, null, &identity_mat);
    const space_raw: f32 = if (space_gm.gmCellIncX > 0) @floatFromInt(space_gm.gmCellIncX) else 7.0;
    const space_adv: f32 = space_raw * 0.52;
    try widths.append(allocator, .{
        .key = keyToU32(encodeUtf8Key(' ')),
        .scale_bits = @bitCast(space_adv / cell_f),
    });

    // 1. Replace existing printable ASCII & Vietnamese glyphs if unify_ascii
    var replaced_count: usize = 0;
    if (unify_ascii) {
        var cp: u21 = 0x21;
        while (cp <= 0x7E) : (cp += 1) {
            const key = encodeUtf8Key(cp);
            if (key_to_idx.get(key)) |idx| {
                const e = new_entries[idx];
                const gx: usize = @intFromFloat(@round(e.u * tex_w_f));
                const gy: usize = @intFromFloat(@round(e.v * new_h_f));
                const adv = try renderGlyph(hdc, allocator, &glyph_buf, new_pixels, tex_w, gx, gy, cell, cp, left_align);
                try widths.append(allocator, .{ .key = keyToU32(key), .scale_bits = @bitCast(adv / cell_f) });
                replaced_count += 1;
            }
        }
        var it2 = (try std.unicode.Utf8View.init(vietnamese_chars)).iterator();
        while (it2.nextCodepoint()) |vcp| {
            const key = encodeUtf8Key(vcp);
            if (key_to_idx.get(key)) |idx| {
                const e = new_entries[idx];
                const gx: usize = @intFromFloat(@round(e.u * tex_w_f));
                const gy: usize = @intFromFloat(@round(e.v * new_h_f));
                const adv = try renderGlyph(hdc, allocator, &glyph_buf, new_pixels, tex_w, gx, gy, cell, vcp, left_align);
                try widths.append(allocator, .{ .key = keyToU32(key), .scale_bits = @bitCast(adv / cell_f) });
                replaced_count += 1;
            }
        }
    }

    // 2. Append missing glyphs
    for (missing.items, 0..) |cp, idx| {
        const slot = fnt.entries.len + idx;
        const gx = (slot % cols) * cell;
        const gy = (slot / cols) * cell;
        const key = encodeUtf8Key(cp);

        new_entries[slot] = .{
            .utf8_key = key,
            .u = @as(f32, @floatFromInt(gx)) / tex_w_f,
            .v = @as(f32, @floatFromInt(gy)) / new_h_f,
        };

        const adv = try renderGlyph(hdc, allocator, &glyph_buf, new_pixels, tex_w, gx, gy, cell, cp, left_align);
        try widths.append(allocator, .{ .key = keyToU32(key), .scale_bits = @bitCast(adv / cell_f) });
    }

    std.mem.sort(WidthEntry, widths.items, {}, widthLessThan);

    allocator.free(fnt.entries);
    allocator.free(fnt.pixels);
    fnt.entries = new_entries;
    fnt.pixels = new_pixels;
    fnt.tex_height = @intCast(new_height);

    return .{
        .added = missing.items.len,
        .replaced = replaced_count,
        .widths = try widths.toOwnedSlice(allocator),
    };
}

/// Export the raw Font.fnt atlas as a top-down 32-bit BGRA BMP (lossless alpha).
pub fn exportAtlasBmp(allocator: std.mem.Allocator, fnt: *const FontFile) ![]u8 {
    const w: usize = fnt.tex_width;
    const h: usize = fnt.tex_height;
    const pix_size: usize = w * h * 4;
    const file_size: u32 = @intCast(54 + pix_size);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, file_size);

    try out.appendSlice(allocator, "BM");
    try appendU32LE(&out, allocator, file_size);
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 54);

    try appendU32LE(&out, allocator, 40);
    try appendU32LE(&out, allocator, @intCast(w));
    const neg_h: i32 = -@as(i32, @intCast(h));
    var nh_buf: [4]u8 = undefined;
    std.mem.writeInt(i32, &nh_buf, neg_h, .little);
    try out.appendSlice(allocator, &nh_buf);
    try appendU16LE(&out, allocator, 1);
    try appendU16LE(&out, allocator, 32);
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, @intCast(pix_size));
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 0);
    try appendU32LE(&out, allocator, 0);

    try out.appendSlice(allocator, fnt.pixels);
    return out.toOwnedSlice(allocator);
}

/// Replace Font.fnt atlas pixels from a 32-bit BGRA BMP (supports top-down and bottom-up).
/// Dimensions must match the Font.fnt atlas exactly to keep UV table valid.
pub fn importAtlasBmp(fnt: *FontFile, bmp_bytes: []const u8) !void {
    if (bmp_bytes.len < 54 or bmp_bytes[0] != 'B' or bmp_bytes[1] != 'M') return error.InvalidBmp;
    const pix_off = readU32LE(bmp_bytes, 10);
    const w_raw = std.mem.readInt(i32, bmp_bytes[18..22], .little);
    const h_raw = std.mem.readInt(i32, bmp_bytes[22..26], .little);
    const bpp = readU16LE(bmp_bytes, 28);
    if (bpp != 32 or w_raw <= 0 or h_raw == 0) return error.UnsupportedBmp;

    const w: usize = @intCast(w_raw);
    const top_down = h_raw < 0;
    const h: usize = @intCast(if (top_down) -h_raw else h_raw);
    if (w != fnt.tex_width or h != fnt.tex_height) return error.DimensionMismatch;

    const pix_size = w * h * 4;
    if (pix_off + pix_size > bmp_bytes.len) return error.InvalidBmp;

    if (top_down) {
        @memcpy(fnt.pixels, bmp_bytes[pix_off .. pix_off + pix_size]);
    } else {
        for (0..h) |y| {
            const src_row = pix_off + (h - 1 - y) * w * 4;
            const dst_row = y * w * 4;
            @memcpy(fnt.pixels[dst_row .. dst_row + w * 4], bmp_bytes[src_row .. src_row + w * 4]);
        }
    }
}
