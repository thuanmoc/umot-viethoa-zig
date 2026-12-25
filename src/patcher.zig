const std = @import("std");

pub const Patch = struct {
    name: []const u8,
    file_offset: usize,
    rva: usize,
    original: []const u8,
    patched: []const u8,
};

/// Verified patches for Utawarerumono: Mask of Truth [Steam v1] (AppID: 1151440)
/// PE .text section: VA = 0x1000, RawPtr = 0x400 => Delta = +0xC00
pub const v1_patches = [_]Patch{
    .{
        .name = "always_use_fnt",
        .file_offset = 0xD73BD,
        .rva = 0xD7FBD,
        .original = &.{0x74},
        .patched = &.{0xEB},
    },
    .{
        .name = "always_half_width",
        .file_offset = 0xD7FB2,
        .rva = 0xD8BB2,
        .original = &.{ 0x77, 0x06 },
        .patched = &.{ 0x90, 0x90 },
    },
};

pub const PatchStatus = enum {
    original,
    patched,
    unknown,
};

pub fn checkPatch(data: []const u8, patch: Patch) PatchStatus {
    const end = patch.file_offset + patch.original.len;
    if (end > data.len) return .unknown;
    const slice = data[patch.file_offset..end];
    if (std.mem.eql(u8, slice, patch.original)) return .original;
    if (std.mem.eql(u8, slice, patch.patched)) return .patched;
    return .unknown;
}

pub fn applyPatch(data: []u8, patch: Patch) !bool {
    const status = checkPatch(data, patch);
    switch (status) {
        .patched => return false, // Already patched
        .original => {
            @memcpy(data[patch.file_offset..][0..patch.patched.len], patch.patched);
            return true;
        },
        .unknown => return error.UnexpectedBytes,
    }
}

pub fn revertPatch(data: []u8, patch: Patch) !bool {
    const status = checkPatch(data, patch);
    switch (status) {
        .original => return false, // Already original
        .patched => {
            @memcpy(data[patch.file_offset..][0..patch.original.len], patch.original);
            return true;
        },
        .unknown => return error.UnexpectedBytes,
    }
}
