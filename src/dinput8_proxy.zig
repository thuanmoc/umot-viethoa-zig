//! Proxy DLL for DINPUT8.dll (x86-windows)
//! Runtime memory patcher & hooker for Utawarerumono: Mask of Truth [Steam v1]
//! Does NOT modify the game executable on disk.
//!
//! Supported hooks (verified on Steam v1, ImageBase 0x00400000, .text VA-Raw = +0xC00):
//!   1. always_use_fnt:    RVA 0xD7FBD (file 0xD73BD): 0x74 -> 0xEB
//!   2. char_scale /       RVA 0xD8BB2 (file 0xD7FB2): 8-byte trampoline
//!      proportional:      Uses `ESI` (reversed UTF-8 key) to look up exact per-character
//!                         width from `viethoa_widths.bin` when proportional=1!
//!                         Falls back to `char_scale` when proportional=0 or key not in table.
//!   3. line_scale:        RVA 0xD80AC (file 0xD74AC): 6-byte trampoline
//!                         Multiplies line spacing by `line_scale` (default 1.00f).
//!
//! Reads optional settings from `viethoa.ini` and logs to `viethoa_hook.log`.

const std = @import("std");
const win = std.os.windows;
const pak = @import("pak.zig");
const csts = @import("csts.zig");
const dbd = @import("dbd.zig");
const json_csv = @import("json_csv.zig");

const HMODULE = *opaque {};
const HANDLE = *anyopaque;
const FARPROC = *const anyopaque;
const DWORD = u32;
const BOOL = c_int;
const LPWSTR = [*]u16;
const LPCWSTR = [*:0]const u16;
const LPCSTR = [*:0]const u8;

const PAGE_EXECUTE_READWRITE: DWORD = 0x40;
const MEM_COMMIT: DWORD = 0x1000;
const MEM_RESERVE: DWORD = 0x2000;
const DLL_PROCESS_ATTACH: DWORD = 1;
const DLL_PROCESS_DETACH: DWORD = 0;

const GENERIC_READ: DWORD = 0x80000000;
const GENERIC_WRITE: DWORD = 0x40000000;
const FILE_SHARE_READ: DWORD = 0x00000001;
const OPEN_EXISTING: DWORD = 3;
const CREATE_ALWAYS: DWORD = 2;
const FILE_ATTRIBUTE_NORMAL: DWORD = 0x00000080;
const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));

extern "kernel32" fn GetModuleHandleW(lpModuleName: ?LPCWSTR) callconv(.winapi) ?HMODULE;
extern "kernel32" fn GetSystemDirectoryW(lpBuffer: LPWSTR, uSize: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn LoadLibraryW(lpLibFileName: LPCWSTR) callconv(.winapi) ?HMODULE;
extern "kernel32" fn FreeLibrary(hLibModule: HMODULE) callconv(.winapi) BOOL;
extern "kernel32" fn GetProcAddress(hModule: HMODULE, lpProcName: LPCSTR) callconv(.winapi) ?FARPROC;
extern "kernel32" fn VirtualProtect(lpAddress: *anyopaque, dwSize: usize, flNewProtect: DWORD, lpflOldProtect: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn VirtualAlloc(lpAddress: ?*anyopaque, dwSize: usize, flAllocationType: DWORD, flProtect: DWORD) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FlushInstructionCache(hProcess: ?*anyopaque, lpBaseAddress: ?*const anyopaque, dwSize: usize) callconv(.winapi) BOOL;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) *anyopaque;
extern "kernel32" fn CreateFileA(
    lpFileName: LPCSTR,
    dwDesiredAccess: DWORD,
    dwShareMode: DWORD,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: DWORD,
    dwFlagsAndAttributes: DWORD,
    hTemplateFile: ?HANDLE,
) callconv(.winapi) HANDLE;
extern "kernel32" fn ReadFile(
    hFile: HANDLE,
    lpBuffer: [*]u8,
    nNumberOfBytesToRead: DWORD,
    lpNumberOfBytesRead: ?*DWORD,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(
    hFile: HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: DWORD,
    lpNumberOfBytesWritten: ?*DWORD,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) BOOL;
const INVALID_FILE_ATTRIBUTES: DWORD = 0xFFFFFFFF;
const FILE_ATTRIBUTE_DIRECTORY: DWORD = 0x10;

extern "kernel32" fn GetFileAttributesA(lpFileName: LPCSTR) callconv(.winapi) DWORD;
extern "kernel32" fn GetFileAttributesW(lpFileName: LPCWSTR) callconv(.winapi) DWORD;
extern "kernel32" fn GetFileSize(hFile: HANDLE, lpFileSizeHigh: ?*DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetTempPathA(nBufferLength: DWORD, lpBuffer: [*]u8) callconv(.winapi) DWORD;
extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;

var g_redir_script_a: [512]u8 = undefined;
var g_redir_script_len: usize = 0;
var g_redir_script_w: [512]u16 = undefined;
var g_redir_script_wlen: usize = 0;

var g_redir_db_a: [512]u8 = undefined;
var g_redir_db_len: usize = 0;
var g_redir_db_w: [512]u16 = undefined;
var g_redir_db_wlen: usize = 0;

const CreateFileAFn = *const fn (LPCSTR, DWORD, DWORD, ?*anyopaque, DWORD, DWORD, ?HANDLE) callconv(.winapi) HANDLE;
const CreateFileWFn = *const fn (LPCWSTR, DWORD, DWORD, ?*anyopaque, DWORD, DWORD, ?HANDLE) callconv(.winapi) HANDLE;

var orig_CreateFileA: ?CreateFileAFn = null;
var orig_CreateFileW: ?CreateFileWFn = null;

fn fileExistsA(path: [*:0]const u8) bool {
    const attr = GetFileAttributesA(path);
    return attr != INVALID_FILE_ATTRIBUTES and (attr & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

fn fileExistsW(path: [*:0]const u16) bool {
    const attr = GetFileAttributesW(path);
    return attr != INVALID_FILE_ATTRIBUTES and (attr & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

fn isSep(c: u8) bool {
    return c == '\\' or c == '/';
}

fn eqIgnoreCaseByte(a: u8, b: u8) bool {
    const la = if (a >= 'A' and a <= 'Z') a + 32 else a;
    const lb = if (b >= 'A' and b <= 'Z') b + 32 else b;
    return la == lb;
}

/// If `path` references `Data\ENG\<rel>` or `Data\<rel>` and `Data\VI\<rel>` exists,
/// writes `Data\VI\<rel>` into `out_buf` and returns true.
fn tryRedirectPathA(path: [*:0]const u8, out_buf: *[512]u8) bool {
    const s = std.mem.span(path);
    // Avoid redirecting already-redirected Data\VI\ paths
    var i: usize = 0;
    while (i + 5 < s.len) : (i += 1) {
        if ((i == 0 or isSep(s[i - 1])) and
            eqIgnoreCaseByte(s[i], 'd') and
            eqIgnoreCaseByte(s[i + 1], 'a') and
            eqIgnoreCaseByte(s[i + 2], 't') and
            eqIgnoreCaseByte(s[i + 3], 'a') and
            isSep(s[i + 4]))
        {
            var rel_start = i + 5;
            // Skip "VI\" if already redirected
            if (rel_start + 3 <= s.len and eqIgnoreCaseByte(s[rel_start], 'v') and eqIgnoreCaseByte(s[rel_start + 1], 'i') and isSep(s[rel_start + 2])) {
                return false;
            }
            // Strip "ENG\" so Data\ENG\Texture\title.tex -> Data\VI\Texture\title.tex
            if (rel_start + 4 <= s.len and
                eqIgnoreCaseByte(s[rel_start], 'e') and
                eqIgnoreCaseByte(s[rel_start + 1], 'n') and
                eqIgnoreCaseByte(s[rel_start + 2], 'g') and
                isSep(s[rel_start + 3]))
            {
                rel_start += 4;
            }
            const rel = s[rel_start..];
            // Exact file+off_pos cached CSV->SDAT redirect (handles duplicate strings per scene!)
            if (g_redir_script_len > 0 and std.ascii.eqlIgnoreCase(rel, "ScriptEvent.sdat")) {
                @memcpy(out_buf[0 .. g_redir_script_len + 1], g_redir_script_a[0 .. g_redir_script_len + 1]);
                return true;
            }
            if (g_redir_db_len > 0 and std.ascii.eqlIgnoreCase(rel, "DataBase.sdat")) {
                @memcpy(out_buf[0 .. g_redir_db_len + 1], g_redir_db_a[0 .. g_redir_db_len + 1]);
                return true;
            }
            const prefix = "Data\\VI\\";
            if (prefix.len + rel.len + 1 > out_buf.len) return false;
            @memcpy(out_buf[0..prefix.len], prefix);
            @memcpy(out_buf[prefix.len .. prefix.len + rel.len], rel);
            out_buf[prefix.len + rel.len] = 0;
            return fileExistsA(@ptrCast(out_buf));
        }
    }
    return false;
}

fn tryRedirectPathW(path: [*:0]const u16, out_buf: *[512]u16) bool {
    var len: usize = 0;
    while (path[len] != 0 and len < 500) : (len += 1) {}
    const s = path[0..len];

    var i: usize = 0;
    while (i + 5 < s.len) : (i += 1) {
        if ((i == 0 or s[i - 1] == '\\' or s[i - 1] == '/') and
            eqIgnoreCaseByte(@truncate(s[i]), 'd') and s[i] < 128 and
            eqIgnoreCaseByte(@truncate(s[i + 1]), 'a') and s[i + 1] < 128 and
            eqIgnoreCaseByte(@truncate(s[i + 2]), 't') and s[i + 2] < 128 and
            eqIgnoreCaseByte(@truncate(s[i + 3]), 'a') and s[i + 3] < 128 and
            (s[i + 4] == '\\' or s[i + 4] == '/'))
        {
            var rel_start = i + 5;
            if (rel_start + 3 <= s.len and eqIgnoreCaseByte(@truncate(s[rel_start]), 'v') and eqIgnoreCaseByte(@truncate(s[rel_start + 1]), 'i') and (s[rel_start + 2] == '\\' or s[rel_start + 2] == '/')) {
                return false;
            }
            if (rel_start + 4 <= s.len and
                eqIgnoreCaseByte(@truncate(s[rel_start]), 'e') and
                eqIgnoreCaseByte(@truncate(s[rel_start + 1]), 'n') and
                eqIgnoreCaseByte(@truncate(s[rel_start + 2]), 'g') and
                (s[rel_start + 3] == '\\' or s[rel_start + 3] == '/'))
            {
                rel_start += 4;
            }
            const rel = s[rel_start..];
            // Exact file+off_pos cached CSV->SDAT redirect (handles duplicate strings per scene!)
            if (g_redir_script_wlen > 0 and rel.len == 16 and eqIgnoreCaseByte(@truncate(rel[0]), 's') and eqIgnoreCaseByte(@truncate(rel[6]), 'e') and eqIgnoreCaseByte(@truncate(rel[12]), 's')) {
                @memcpy(out_buf[0 .. g_redir_script_wlen + 1], g_redir_script_w[0 .. g_redir_script_wlen + 1]);
                return true;
            }
            if (g_redir_db_wlen > 0 and rel.len == 13 and eqIgnoreCaseByte(@truncate(rel[0]), 'd') and eqIgnoreCaseByte(@truncate(rel[4]), 'b') and eqIgnoreCaseByte(@truncate(rel[9]), 's')) {
                @memcpy(out_buf[0 .. g_redir_db_wlen + 1], g_redir_db_w[0 .. g_redir_db_wlen + 1]);
                return true;
            }
            const prefix = [_]u16{ 'D', 'a', 't', 'a', '\\', 'V', 'I', '\\' };
            if (prefix.len + rel.len + 1 > out_buf.len) return false;
            @memcpy(out_buf[0..prefix.len], &prefix);
            @memcpy(out_buf[prefix.len .. prefix.len + rel.len], rel);
            out_buf[prefix.len + rel.len] = 0;
            return fileExistsW(@ptrCast(out_buf));
        }
    }
    return false;
}

fn hookedCreateFileA(
    lpFileName: LPCSTR,
    dwDesiredAccess: DWORD,
    dwShareMode: DWORD,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: DWORD,
    dwFlagsAndAttributes: DWORD,
    hTemplateFile: ?HANDLE,
) callconv(.winapi) HANDLE {
    const orig = orig_CreateFileA orelse return INVALID_HANDLE_VALUE;
    var redir: [512]u8 = undefined;
    if (tryRedirectPathA(lpFileName, &redir)) {
        return orig(@ptrCast(&redir), dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwCreationDisposition, dwFlagsAndAttributes, hTemplateFile);
    }
    return orig(lpFileName, dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwCreationDisposition, dwFlagsAndAttributes, hTemplateFile);
}

fn hookedCreateFileW(
    lpFileName: LPCWSTR,
    dwDesiredAccess: DWORD,
    dwShareMode: DWORD,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: DWORD,
    dwFlagsAndAttributes: DWORD,
    hTemplateFile: ?HANDLE,
) callconv(.winapi) HANDLE {
    const orig = orig_CreateFileW orelse return INVALID_HANDLE_VALUE;
    var redir: [512]u16 = undefined;
    if (tryRedirectPathW(lpFileName, &redir)) {
        return orig(@ptrCast(&redir), dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwCreationDisposition, dwFlagsAndAttributes, hTemplateFile);
    }
    return orig(lpFileName, dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwCreationDisposition, dwFlagsAndAttributes, hTemplateFile);
}

fn hookIatCreateFile(base_addr: usize) void {
    const base_ptr: [*]const u8 = @ptrFromInt(base_addr);
    const pe_off = std.mem.readInt(u32, base_ptr[0x3C..][0..4], .little);
    const opt_start = pe_off + 24;
    const import_rva = std.mem.readInt(u32, base_ptr[opt_start + 104 ..][0..4], .little);
    if (import_rva == 0) return;

    var desc_addr = base_addr + import_rva;
    var hooked_a = false;
    var hooked_w = false;

    while (true) : (desc_addr += 20) {
        const desc: [*]const u32 = @ptrFromInt(desc_addr);
        const name_rva = desc[3];
        if (name_rva == 0) break;

        const dll_name: [*:0]const u8 = @ptrFromInt(base_addr + name_rva);
        const dll_span = std.mem.span(dll_name);
        if (dll_span.len < 8) continue;
        if (!eqIgnoreCaseByte(dll_span[0], 'k') or !eqIgnoreCaseByte(dll_span[6], '3')) continue;

        const orig_thunk_rva = if (desc[0] != 0) desc[0] else desc[4];
        const iat_rva = desc[4];
        const orig_thunk: [*]const u32 = @ptrFromInt(base_addr + orig_thunk_rva);
        const iat: [*]u32 = @ptrFromInt(base_addr + iat_rva);

        var idx: usize = 0;
        while (orig_thunk[idx] != 0) : (idx += 1) {
            const entry = orig_thunk[idx];
            if ((entry & 0x80000000) != 0) continue; // ordinal import
            const imp_name: [*:0]const u8 = @ptrFromInt(base_addr + entry + 2);
            const name_slice = std.mem.span(imp_name);

            if (std.mem.eql(u8, name_slice, "CreateFileA")) {
                orig_CreateFileA = @ptrFromInt(iat[idx]);
                const new_val: u32 = @intCast(@intFromPtr(&hookedCreateFileA));
                var buf: [4]u8 = undefined;
                std.mem.writeInt(u32, &buf, new_val, .little);
                if (patchBytes(@intFromPtr(&iat[idx]), &buf)) hooked_a = true;
            } else if (std.mem.eql(u8, name_slice, "CreateFileW")) {
                orig_CreateFileW = @ptrFromInt(iat[idx]);
                const new_val: u32 = @intCast(@intFromPtr(&hookedCreateFileW));
                var buf: [4]u8 = undefined;
                std.mem.writeInt(u32, &buf, new_val, .little);
                if (patchBytes(@intFromPtr(&iat[idx]), &buf)) hooked_w = true;
            }
        }
    }
    logFmt("[viethoa] OK    IAT Data\\VI redirect: CreateFileA={} CreateFileW={}\r\n", .{ hooked_a, hooked_w });
}

const DirectInput8CreateFn = *const fn (
    hinst: ?*anyopaque,
    dwVersion: DWORD,
    riidltf: *const anyopaque,
    ppvOut: *?*anyopaque,
    punkOuter: ?*anyopaque,
) callconv(.winapi) i32;

var real_dinput8: ?HMODULE = null;
var real_create_fn: ?DirectInput8CreateFn = null;

// Static globals accessed directly by trampolines
var g_default_char_scale_bits: u32 = @bitCast(@as(f32, 0.50));
var g_cur_char_scale_bits: u32 = @bitCast(@as(f32, 0.50));
var g_line_scale: f32 = 0.85;
var g_space_scale: f32 = 0.19; // ~6.0px for 24px font (game default was 0.50 = 16px!)
var g_proportional: bool = false;

// Live JSON string lookup table (FNV-1a open-addressing hash map, pure integer = XMM-safe!)
const LIVE_MAP_CAP: usize = 131072; // power of 2, holds up to 70k+ entries cleanly
const LiveEntry = extern struct {
    hash: u32, // 0 = empty slot
    orig_ptr: ?[*:0]const u8,
    trans_ptr: ?[*:0]const u8,
};
var g_live_map: ?[*]LiveEntry = null;
var g_live_count: usize = 0;

fn fnv1a(s: [*:0]const u8) u32 {
    var h: u32 = 2166136261;
    var i: usize = 0;
    while (s[i] != 0) : (i += 1) {
        h ^= s[i];
        h *%= 16777619;
    }
    return if (h == 0) 1 else h;
}

fn cstrEql(a: [*:0]const u8, b: [*:0]const u8) bool {
    var i: usize = 0;
    while (true) : (i += 1) {
        if (a[i] != b[i]) return false;
        if (a[i] == 0) return true;
    }
}

/// Pure integer HashMap lookup (ZERO XMM/FPU instructions -> 100% XMM-safe!)
export fn lookupLiveTranslation(src: ?[*:0]const u8) callconv(.c) ?[*:0]const u8 {
    const s = src orelse return null;
    if (s[0] == 0) return s;
    const map = g_live_map orelse return s;
    if (g_live_count == 0) return s;

    const h = fnv1a(s);
    const mask = LIVE_MAP_CAP - 1;
    var idx: usize = h & mask;
    var probes: usize = 0;
    while (probes < 128) : (probes += 1) {
        const e = map[idx];
        if (e.hash == 0) return s;
        if (e.hash == h) {
            if (e.orig_ptr) |op| {
                if (cstrEql(op, s)) return e.trans_ptr orelse s;
            }
        }
        idx = (idx + 1) & mask;
    }
    return s;
}

const MAX_WIDTHS = 1024;
const WidthPair = extern struct {
    key: u32,
    scale_bits: u32,
};
var g_widths: [MAX_WIDTHS]WidthPair = undefined;
var g_widths_count: usize = 0;

/// Pure integer binary search (zero XMM/FPU instructions -> 100% XMM-safe!)
export fn getCharScaleBits(char_key: u32) callconv(.c) u32 {
    if (g_proportional and g_widths_count > 0) {
        var lo: usize = 0;
        var hi: usize = g_widths_count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const k = g_widths[mid].key;
            if (k == char_key) {
                return g_widths[mid].scale_bits;
            } else if (k < char_key) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
    }
    return g_default_char_scale_bits;
}

const Config = struct {
    always_use_fnt: bool = true,
    always_half_width: bool = true,
    proportional: bool = true,
    char_scale: f32 = 0.50,
    space_scale: f32 = 0.19,
    line_scale: f32 = 1.00,
    live_json: bool = false,
};

var log_handle: ?HANDLE = null;

fn logOpen() void {
    const h = CreateFileA("viethoa_hook.log", GENERIC_WRITE, FILE_SHARE_READ, null, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, null);
    if (h != INVALID_HANDLE_VALUE) log_handle = h;
}

fn logClose() void {
    if (log_handle) |h| {
        _ = CloseHandle(h);
        log_handle = null;
    }
}

fn logWrite(msg: []const u8) void {
    const h = log_handle orelse return;
    var written: DWORD = 0;
    _ = WriteFile(h, msg.ptr, @intCast(msg.len), &written, null);
}

fn logFmt(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    logWrite(msg);
}

fn trimLine(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

fn loadConfig() Config {
    var cfg = Config{};
    const h = CreateFileA("viethoa.ini", GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) {
        logWrite("[viethoa] viethoa.ini not found, using defaults\r\n");
        return cfg;
    }
    defer _ = CloseHandle(h);

    var buf: [2048]u8 = undefined;
    var bytes_read: DWORD = 0;
    if (ReadFile(h, &buf, buf.len, &bytes_read, null) == 0) return cfg;

    var lines = std.mem.splitScalar(u8, buf[0..bytes_read], '\n');
    while (lines.next()) |raw_line| {
        const line = trimLine(raw_line);
        if (line.len == 0 or line[0] == '#' or line[0] == ';' or line[0] == '[') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = trimLine(line[0..eq]);
        const val = trimLine(line[eq + 1 ..]);

        if (std.mem.eql(u8, key, "always_use_fnt")) {
            cfg.always_use_fnt = std.mem.eql(u8, val, "1") or std.mem.eql(u8, val, "true");
        } else if (std.mem.eql(u8, key, "always_half_width")) {
            cfg.always_half_width = std.mem.eql(u8, val, "1") or std.mem.eql(u8, val, "true");
        } else if (std.mem.eql(u8, key, "proportional")) {
            cfg.proportional = std.mem.eql(u8, val, "1") or std.mem.eql(u8, val, "true");
        } else if (std.mem.eql(u8, key, "char_scale")) {
            cfg.char_scale = std.fmt.parseFloat(f32, val) catch cfg.char_scale;
        } else if (std.mem.eql(u8, key, "space_scale")) {
            cfg.space_scale = std.fmt.parseFloat(f32, val) catch cfg.space_scale;
        } else if (std.mem.eql(u8, key, "line_scale")) {
            cfg.line_scale = std.fmt.parseFloat(f32, val) catch cfg.line_scale;
        } else if (std.mem.eql(u8, key, "live_json")) {
            cfg.live_json = std.mem.eql(u8, val, "1") or std.mem.eql(u8, val, "true");
        }
    }
    return cfg;
}

fn loadWidthsFile() void {
    var h = CreateFileA("Data\\VI\\viethoa_widths.bin", GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) {
        h = CreateFileA("viethoa_widths.bin", GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    }
    if (h == INVALID_HANDLE_VALUE) {
        logWrite("[viethoa] INFO  viethoa_widths.bin not found, proportional table empty\r\n");
        g_widths_count = 0;
        return;
    }
    defer _ = CloseHandle(h);

    var hdr: [4]u8 = undefined;
    var read_hdr: DWORD = 0;
    if (ReadFile(h, &hdr, 4, &read_hdr, null) == 0 or read_hdr != 4) return;
    const count = @min(MAX_WIDTHS, std.mem.readInt(u32, &hdr, .little));

    var read_body: DWORD = 0;
    const byte_len: DWORD = @intCast(count * 8);
    const dst: [*]u8 = @ptrCast(&g_widths);
    if (ReadFile(h, dst, byte_len, &read_body, null) != 0 and read_body == byte_len) {
        g_widths_count = count;
        logFmt("[viethoa] OK    loaded {d} proportional width entries from viethoa_widths.bin\r\n", .{count});
    }
}

fn patchBytes(addr: usize, data: []const u8) bool {
    const ptr: [*]u8 = @ptrFromInt(addr);
    var old_protect: DWORD = 0;
    if (VirtualProtect(ptr, data.len, PAGE_EXECUTE_READWRITE, &old_protect) == 0) return false;
    @memcpy(ptr[0..data.len], data);
    var dummy: DWORD = 0;
    _ = VirtualProtect(ptr, data.len, old_protect, &dummy);
    _ = FlushInstructionCache(GetCurrentProcess(), ptr, data.len);
    return true;
}

fn writeJmpRel32(buf: [*]u8, from_addr: usize, to_addr: usize) void {
    buf[0] = 0xE9;
    const rel: i32 = @intCast(@as(isize, @intCast(to_addr)) - @as(isize, @intCast(from_addr + 5)));
    std.mem.writeInt(i32, buf[1..5], rel, .little);
}

fn writeCallRel32(buf: [*]u8, from_addr: usize, to_addr: usize) void {
    buf[0] = 0xE8;
    const rel: i32 = @intCast(@as(isize, @intCast(to_addr)) - @as(isize, @intCast(from_addr + 5)));
    std.mem.writeInt(i32, buf[1..5], rel, .little);
}

const ExeVersion = enum {
    unknown,
    mot_v1,
    mot_v2,
    mod_v1,
    mod_v2,
};

const ExeOffsets = struct {
    version: ExeVersion,
    always_use_fnt: usize,
    char_scale_hook: usize,
    space_scale_hook: usize,
    line_scale_hook: usize,
    live_json_hook: usize,
    live_prologue: [8]u8,
    has_menu_table: bool,
};

const mot_live_prologue = [8]u8{ 0x83, 0xEC, 0x3C, 0x53, 0x8B, 0x5C, 0x24, 0x44 };
const mod_live_prologue = [8]u8{ 0x83, 0xEC, 0x34, 0x53, 0x8B, 0x5C, 0x24, 0x3C };

const mot_v1_offsets = ExeOffsets{
    .version = .mot_v1,
    .always_use_fnt = 0xD7FBD,
    .char_scale_hook = 0xD8BB2,
    .space_scale_hook = 0xD85D7,
    .line_scale_hook = 0xD80AC,
    .live_json_hook = 0xD6A77,
    .live_prologue = mot_live_prologue,
    .has_menu_table = true,
};

const mot_v2_offsets = ExeOffsets{
    .version = .mot_v2,
    .always_use_fnt = 0xD995F,
    .char_scale_hook = 0xDA554,
    .space_scale_hook = 0xD9F79,
    .line_scale_hook = 0xD9A4E,
    .live_json_hook = 0xD8419,
    .live_prologue = mot_live_prologue,
    .has_menu_table = true,
};

const mod_v1_offsets = ExeOffsets{
    .version = .mod_v1,
    .always_use_fnt = 0xB6E06,
    .char_scale_hook = 0xB79FB,
    .space_scale_hook = 0xB7420,
    .line_scale_hook = 0xB6EF5,
    .live_json_hook = 0xB5AAC,
    .live_prologue = mod_live_prologue,
    .has_menu_table = false,
};

const mod_v2_offsets = ExeOffsets{
    .version = .mod_v2,
    .always_use_fnt = 0xB84F8,
    .char_scale_hook = 0xB90ED,
    .space_scale_hook = 0xB8B12,
    .line_scale_hook = 0xB85E7,
    .live_json_hook = 0xB719E,
    .live_prologue = mod_live_prologue,
    .has_menu_table = false,
};

fn matchFntAndChar(base_addr: usize, off: ExeOffsets) bool {
    const fnt_p: [*]const u8 = @ptrFromInt(base_addr + off.always_use_fnt);
    const char_p: [*]const u8 = @ptrFromInt(base_addr + off.char_scale_hook);
    return (fnt_p[0] == 0x74 or fnt_p[0] == 0xEB) and char_p[0] == 0x77 and char_p[1] == 0x06;
}

fn detectExeOffsets(base_addr: usize) ExeOffsets {
    if (matchFntAndChar(base_addr, mot_v2_offsets)) return mot_v2_offsets;
    if (matchFntAndChar(base_addr, mot_v1_offsets)) return mot_v1_offsets;
    if (matchFntAndChar(base_addr, mod_v2_offsets)) return mod_v2_offsets;
    if (matchFntAndChar(base_addr, mod_v1_offsets)) return mod_v1_offsets;
    return mot_v1_offsets;
}

fn translateMenuRva(ver: ExeVersion, rva: usize) usize {
    if (ver == .mot_v2) {
        return if (rva < 0x5CB500) rva + 0x2000 else rva + 0x2020;
    }
    return rva;
}

fn installCharScaleHook(base_addr: usize, hook_rva: usize) void {
    //   77 06                ja  +6
    //   F3 0F 59 CF          mulss xmm1, xmm7
    //   EB 10                jmp +0x10  (-> hook_rva + 0x18)
    // Register ESI holds the 4-byte reversed UTF-8 key of the current glyph!
    const hook_addr = base_addr + hook_rva;
    const ret_addr = hook_addr + 0x18;
    const expected = [_]u8{ 0x77, 0x06, 0xF3, 0x0F, 0x59, 0xCF, 0xEB, 0x10 };
    const ptr: [*]const u8 = @ptrFromInt(hook_addr);

    if (!std.mem.eql(u8, ptr[0..expected.len], &expected)) {
        logFmt("[viethoa] FAIL  char_scale_hook (RVA 0x{X}, addr 0x{X:0>8}): unexpected bytes\r\n", .{ hook_rva, hook_addr });
        return;
    }

    const mem = VirtualAlloc(null, 64, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse {
        logWrite("[viethoa] FAIL  char_scale_hook: VirtualAlloc failed\r\n");
        return;
    };
    const stub: [*]u8 = @ptrCast(mem);
    const stub_addr: usize = @intFromPtr(stub);
    const helper_addr: usize = @intFromPtr(&getCharScaleBits);
    const cur_bits_addr: u32 = @intCast(@intFromPtr(&g_cur_char_scale_bits));

    var n: usize = 0;
    stub[n] = 0x9C; n += 1; // pushfd
    stub[n] = 0x60; n += 1; // pushad
    stub[n] = 0x56; n += 1; // push esi (char_key)
    writeCallRel32(stub + n, stub_addr + n, helper_addr); n += 5; // call getCharScaleBits
    stub[n] = 0x83; stub[n + 1] = 0xC4; stub[n + 2] = 0x04; n += 3; // add esp, 4
    // mov [g_cur_char_scale_bits], eax  => A3 <imm32>
    stub[n] = 0xA3;
    std.mem.writeInt(u32, stub[n + 1 ..][0..4], cur_bits_addr, .little);
    n += 5;
    stub[n] = 0x61; n += 1; // popad
    stub[n] = 0x9D; n += 1; // popfd
    // mulss xmm1, dword ptr [g_cur_char_scale_bits] => F3 0F 59 0D <imm32>
    stub[n] = 0xF3; stub[n + 1] = 0x0F; stub[n + 2] = 0x59; stub[n + 3] = 0x0D;
    std.mem.writeInt(u32, stub[n + 4 ..][0..4], cur_bits_addr, .little);
    n += 8;
    // jmp ret_addr
    writeJmpRel32(stub + n, stub_addr + n, ret_addr);

    var jmp_patch: [8]u8 = .{ 0xE9, 0, 0, 0, 0, 0x90, 0x90, 0x90 };
    writeJmpRel32(&jmp_patch, hook_addr, stub_addr);

    if (patchBytes(hook_addr, &jmp_patch)) {
        logFmt("[viethoa] OK    char_scale_hook (RVA 0x{X} -> stub 0x{X:0>8}, proportional={}, fallback={d:.2})\r\n", .{
            hook_rva,
            stub_addr,
            g_proportional,
            @as(f32, @bitCast(g_default_char_scale_bits)),
        });
    } else {
        logWrite("[viethoa] FAIL  char_scale_hook: VirtualProtect failed\r\n");
    }
}

fn installSpaceScaleHook(base_addr: usize, hook_rva: usize) void {
    //   F3 0F 59 CF          mulss xmm1, xmm7           (game hardcoded 0.50f = 16px!)
    //   F3 0F 58 4C 24 18    addss xmm1, [esp+0x18]
    const hook_addr = base_addr + hook_rva;
    const ret_addr = hook_addr + 10;
    const expected = [_]u8{ 0xF3, 0x0F, 0x59, 0xCF, 0xF3, 0x0F, 0x58, 0x4C, 0x24, 0x18 };
    const ptr: [*]const u8 = @ptrFromInt(hook_addr);

    if (!std.mem.eql(u8, ptr[0..expected.len], &expected)) {
        logFmt("[viethoa] FAIL  space_scale_hook (RVA 0x{X}, addr 0x{X:0>8}): unexpected bytes\r\n", .{ hook_rva, hook_addr });
        return;
    }

    const mem = VirtualAlloc(null, 64, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse {
        logWrite("[viethoa] FAIL  space_scale_hook: VirtualAlloc failed\r\n");
        return;
    };
    const stub: [*]u8 = @ptrCast(mem);
    const stub_addr: usize = @intFromPtr(stub);
    const float_addr: u32 = @intCast(@intFromPtr(&g_space_scale));

    // mulss xmm1, dword ptr [g_space_scale] => F3 0F 59 0D <imm32>
    stub[0] = 0xF3;
    stub[1] = 0x0F;
    stub[2] = 0x59;
    stub[3] = 0x0D;
    std.mem.writeInt(u32, stub[4..8], float_addr, .little);
    // addss xmm1, dword ptr [esp+0x18] => F3 0F 58 4C 24 18
    @memcpy(stub[8..14], expected[4..10]);
    writeJmpRel32(stub + 14, stub_addr + 14, ret_addr);

    var jmp_patch: [10]u8 = .{ 0xE9, 0, 0, 0, 0, 0x90, 0x90, 0x90, 0x90, 0x90 };
    writeJmpRel32(&jmp_patch, hook_addr, stub_addr);

    if (patchBytes(hook_addr, &jmp_patch)) {
        logFmt("[viethoa] OK    space_scale_hook (RVA 0x{X} -> stub 0x{X:0>8}, scale={d:.2})\r\n", .{ hook_rva, stub_addr, g_space_scale });
    } else {
        logWrite("[viethoa] FAIL  space_scale_hook: VirtualProtect failed\r\n");
    }
}

fn installLineScaleHook(base_addr: usize, hook_rva: usize) void {
    //   F3 0F 11 44 24 24    movss dword ptr [esp+0x24], xmm0
    const hook_addr = base_addr + hook_rva;
    const ret_addr = hook_addr + 6;
    const expected = [_]u8{ 0xF3, 0x0F, 0x11, 0x44, 0x24, 0x24 };
    const ptr: [*]const u8 = @ptrFromInt(hook_addr);

    if (!std.mem.eql(u8, ptr[0..expected.len], &expected)) {
        logFmt("[viethoa] FAIL  line_scale_hook (RVA 0x{X}, addr 0x{X:0>8}): unexpected bytes\r\n", .{ hook_rva, hook_addr });
        return;
    }

    const mem = VirtualAlloc(null, 64, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse {
        logWrite("[viethoa] FAIL  line_scale_hook: VirtualAlloc failed\r\n");
        return;
    };
    const stub: [*]u8 = @ptrCast(mem);
    const stub_addr: usize = @intFromPtr(stub);
    const float_addr: u32 = @intCast(@intFromPtr(&g_line_scale));

    stub[0] = 0xF3;
    stub[1] = 0x0F;
    stub[2] = 0x59;
    stub[3] = 0x05;
    std.mem.writeInt(u32, stub[4..8], float_addr, .little);
    @memcpy(stub[8..14], &expected);
    writeJmpRel32(stub + 14, stub_addr + 14, ret_addr);

    var jmp_patch: [6]u8 = .{ 0xE9, 0, 0, 0, 0, 0x90 };
    writeJmpRel32(&jmp_patch, hook_addr, stub_addr);

    if (patchBytes(hook_addr, &jmp_patch)) {
        logFmt("[viethoa] OK    line_scale_hook (RVA 0x{X} -> stub 0x{X:0>8}, scale={d:.2})\r\n", .{ hook_rva, stub_addr, g_line_scale });
    } else {
        logWrite("[viethoa] FAIL  line_scale_hook: VirtualProtect failed\r\n");
    }
}

var g_menu_str_buf: [65536]u8 = undefined;
var g_menu_str_pos: usize = 0;

fn parseJsonString(src: []const u8, pos: *usize, out_buf: []u8, out_pos: *usize) ?[*:0]const u8 {
    if (pos.* >= src.len or src[pos.*] != '"') return null;
    pos.* += 1;
    const start = out_pos.*;
    while (pos.* < src.len) {
        const ch = src[pos.*];
        pos.* += 1;
        if (ch == '"') {
            if (out_pos.* >= out_buf.len) return null;
            out_buf[out_pos.*] = 0;
            out_pos.* += 1;
            return @ptrCast(&out_buf[start]);
        }
        if (ch == '\\' and pos.* < src.len) {
            const esc = src[pos.*];
            pos.* += 1;
            const decoded: u8 = switch (esc) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                '"' => '"',
                '\\' => '\\',
                else => esc,
            };
            if (out_pos.* >= out_buf.len) return null;
            out_buf[out_pos.*] = decoded;
            out_pos.* += 1;
        } else {
            if (out_pos.* >= out_buf.len) return null;
            out_buf[out_pos.*] = ch;
            out_pos.* += 1;
        }
    }
    return null;
}

fn skipWs(src: []const u8, pos: *usize) void {
    while (pos.* < src.len and (src[pos.*] == ' ' or src[pos.*] == '\t' or src[pos.*] == '\r' or src[pos.*] == '\n' or src[pos.*] == ',')) {
        pos.* += 1;
    }
}

/// Read `Data\VI\viethoa_menu.json` (fallback: root) and redirect pointers in .data
fn applyMenuStringPatches(base_addr: usize, ver: ExeVersion) void {
    var h = CreateFileA("Data\\VI\\viethoa_menu.json", GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) {
        h = CreateFileA("viethoa_menu.json", GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    }
    if (h == INVALID_HANDLE_VALUE) {
        logWrite("[viethoa] INFO  viethoa_menu.json not found, skipping menu strings\r\n");
        return;
    }
    defer _ = CloseHandle(h);

    var raw: [32768]u8 = undefined;
    var bytes_read: DWORD = 0;
    if (ReadFile(h, &raw, raw.len, &bytes_read, null) == 0 or bytes_read == 0) return;
    var src = raw[0..bytes_read];
    // Skip UTF-8 BOM if present
    if (src.len >= 3 and src[0] == 0xEF and src[1] == 0xBB and src[2] == 0xBF) {
        src = src[3..];
    }

    var pos: usize = 0;
    skipWs(src, &pos);
    if (pos >= src.len or src[pos] != '{') {
        logWrite("[viethoa] FAIL  viethoa_menu.json: expected '{'\r\n");
        return;
    }
    pos += 1;

    var patched_count: usize = 0;
    var key_tmp: [64]u8 = undefined;

    while (pos < src.len) {
        skipWs(src, &pos);
        if (pos >= src.len or src[pos] == '}') break;

        var key_pos: usize = 0;
        const key_ptr = parseJsonString(src, &pos, &key_tmp, &key_pos) orelse break;
        const key_slice = key_ptr[0 .. key_pos - 1];

        skipWs(src, &pos);
        if (pos >= src.len or src[pos] != ':') break;
        pos += 1;
        skipWs(src, &pos);

        const val_ptr = parseJsonString(src, &pos, &g_menu_str_buf, &g_menu_str_pos) orelse break;

        const raw_rva = std.fmt.parseInt(usize, key_slice, 0) catch continue;
        const rva = translateMenuRva(ver, raw_rva);
        const slot_addr = base_addr + rva;
        const slot_ptr: *const u32 = @ptrFromInt(slot_addr);
        const cur_va = slot_ptr.*;
        // Safety check: only replace pointers currently pointing inside game's .rdata string range
        if (cur_va < base_addr + 0x193000 or cur_va > base_addr + 0x548000) {
            continue;
        }
        const new_va: u32 = @intCast(@intFromPtr(val_ptr));
        var buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &buf, new_va, .little);
        if (patchBytes(slot_addr, &buf)) {
            patched_count += 1;
        }
    }
    logFmt("[viethoa] OK    viethoa_menu.json: patched {d} menu strings in .data\r\n", .{patched_count});
}

fn liveMapInsert(orig: [*:0]const u8, trans: [*:0]const u8) void {
    const map = g_live_map orelse return;
    if (g_live_count >= LIVE_MAP_CAP - 1024) return;
    const h = fnv1a(orig);
    const mask = LIVE_MAP_CAP - 1;
    var idx: usize = h & mask;
    while (map[idx].hash != 0) {
        if (map[idx].hash == h) {
            if (map[idx].orig_ptr) |op| {
                if (cstrEql(op, orig)) return; // keep first translation
            }
        }
        idx = (idx + 1) & mask;
    }
    map[idx] = .{ .hash = h, .orig_ptr = orig, .trans_ptr = trans };
    g_live_count += 1;
}

/// Loads simple key-value JSON {"original": "translation", ...} from `viethoa_live.json`
fn loadLiveJsonFile(path: [*:0]const u8) void {
    const h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) {
        logFmt("[viethoa] INFO  {s} not found\r\n", .{path});
        return;
    }
    defer _ = CloseHandle(h);

    const raw_mem = VirtualAlloc(null, 4 * 1024 * 1024, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
    const raw: [*]u8 = @ptrCast(raw_mem);
    var bytes_read: DWORD = 0;
    if (ReadFile(h, raw, 4 * 1024 * 1024, &bytes_read, null) == 0 or bytes_read == 0) return;

    const str_mem = VirtualAlloc(null, 4 * 1024 * 1024, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
    const str_buf: [*]u8 = @ptrCast(str_mem);
    var str_pos: usize = 0;

    if (g_live_map == null) {
        const map_bytes = LIVE_MAP_CAP * @sizeOf(LiveEntry);
        const map_mem = VirtualAlloc(null, map_bytes, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
        g_live_map = @ptrCast(@alignCast(map_mem));
    }

    var src = raw[0..bytes_read];
    if (src.len >= 3 and src[0] == 0xEF and src[1] == 0xBB and src[2] == 0xBF) {
        src = src[3..];
    }

    var pos: usize = 0;
    skipWs(src, &pos);
    if (pos >= src.len or src[pos] != '{') return;
    pos += 1;

    const before = g_live_count;
    while (pos < src.len) {
        skipWs(src, &pos);
        if (pos >= src.len or src[pos] == '}') break;

        const orig_ptr = parseJsonString(src, &pos, str_buf[0 .. 4 * 1024 * 1024], &str_pos) orelse break;
        skipWs(src, &pos);
        if (pos >= src.len or src[pos] != ':') break;
        pos += 1;
        skipWs(src, &pos);
        const trans_ptr = parseJsonString(src, &pos, str_buf[0 .. 4 * 1024 * 1024], &str_pos) orelse break;

        if (orig_ptr[0] != 0 and trans_ptr[0] != 0) {
            liveMapInsert(orig_ptr, trans_ptr);
        }
    }
    logFmt("[viethoa] OK    live_json ({s}): loaded {d} strings\r\n", .{ path, g_live_count - before });
}

/// Loads array JSON exported by viethoa.exe:
/// [{"file": "...", "index": 0, "off_pos": 123, "original": "...", "translation": "..."}, ...]
/// Only inserts entries with non-empty "translation".
fn loadLiveArrayJsonFile(path: [*:0]const u8) void {
    const h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) {
        return;
    }
    defer _ = CloseHandle(h);

    const max_bytes: usize = 16 * 1024 * 1024;
    const raw_mem = VirtualAlloc(null, max_bytes, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
    const raw: [*]u8 = @ptrCast(raw_mem);
    var bytes_read: DWORD = 0;
    if (ReadFile(h, raw, max_bytes, &bytes_read, null) == 0 or bytes_read == 0) return;

    const str_mem = VirtualAlloc(null, 8 * 1024 * 1024, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
    const str_buf: [*]u8 = @ptrCast(str_mem);
    var str_pos: usize = 0;

    if (g_live_map == null) {
        const map_bytes = LIVE_MAP_CAP * @sizeOf(LiveEntry);
        const map_mem = VirtualAlloc(null, map_bytes, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
        g_live_map = @ptrCast(@alignCast(map_mem));
    }

    var src = raw[0..bytes_read];
    if (src.len >= 3 and src[0] == 0xEF and src[1] == 0xBB and src[2] == 0xBF) {
        src = src[3..];
    }

    const before = g_live_count;
    var pos: usize = 0;
    var key_tmp: [64]u8 = undefined;
    var val_tmp: [8192]u8 = undefined;

    while (pos < src.len) {
        // Find next '{' object
        while (pos < src.len and src[pos] != '{') pos += 1;
        if (pos >= src.len) break;
        pos += 1;

        var orig_ptr: ?[*:0]const u8 = null;
        var trans_ptr: ?[*:0]const u8 = null;

        while (pos < src.len) {
            skipWs(src, &pos);
            if (pos >= src.len or src[pos] == '}') {
                if (pos < src.len) pos += 1;
                break;
            }
            var kp: usize = 0;
            const kptr = parseJsonString(src, &pos, &key_tmp, &kp) orelse break;
            const key = kptr[0 .. kp - 1];

            skipWs(src, &pos);
            if (pos >= src.len or src[pos] != ':') break;
            pos += 1;
            skipWs(src, &pos);

            if (pos < src.len and src[pos] == '"') {
                if (std.mem.eql(u8, key, "original")) {
                    orig_ptr = parseJsonString(src, &pos, str_buf[0 .. 8 * 1024 * 1024], &str_pos);
                } else if (std.mem.eql(u8, key, "translation")) {
                    const start_pos = str_pos;
                    trans_ptr = parseJsonString(src, &pos, str_buf[0 .. 8 * 1024 * 1024], &str_pos);
                    // Reclaim buffer space when translation is empty
                    if (trans_ptr) |tp| {
                        if (tp[0] == 0) {
                            str_pos = start_pos;
                            trans_ptr = null;
                        }
                    }
                } else {
                    var vp: usize = 0;
                    _ = parseJsonString(src, &pos, &val_tmp, &vp);
                }
            } else {
                // Skip number / boolean / null
                while (pos < src.len and src[pos] != ',' and src[pos] != '}') pos += 1;
            }
        }

        if (orig_ptr) |op| {
            if (trans_ptr) |tp| {
                if (op[0] != 0 and tp[0] != 0) {
                    liveMapInsert(op, tp);
                }
            }
        }
    }
    logFmt("[viethoa] OK    live_json ({s}): loaded {d} translated strings\r\n", .{ path, g_live_count - before });
}

/// Read one RFC-4180 CSV field (supports UTF-8, quoted fields, "" escapes, multiline cells).
/// Writes NUL-terminated string into `out_buf` at `out_pos` and returns pointer to it.
fn parseCsvField(src: []const u8, pos: *usize, out_buf: []u8, out_pos: *usize) ?[*:0]const u8 {
    if (pos.* >= src.len) return null;
    const start = out_pos.*;

    if (src[pos.*] == '"') {
        pos.* += 1; // skip opening quote
        while (pos.* < src.len) {
            const ch = src[pos.*];
            pos.* += 1;
            if (ch == '"') {
                if (pos.* < src.len and src[pos.*] == '"') {
                    // escaped quote ""
                    if (out_pos.* >= out_buf.len) return null;
                    out_buf[out_pos.*] = '"';
                    out_pos.* += 1;
                    pos.* += 1;
                } else {
                    break;
                }
            } else {
                // Convert \r\n inside cells to \n
                if (ch == '\r' and pos.* < src.len and src[pos.*] == '\n') continue;
                if (out_pos.* >= out_buf.len) return null;
                out_buf[out_pos.*] = ch;
                out_pos.* += 1;
            }
        }
        if (pos.* < src.len and src[pos.*] == ',') pos.* += 1;
    } else {
        while (pos.* < src.len and src[pos.*] != ',' and src[pos.*] != '\r' and src[pos.*] != '\n') {
            if (out_pos.* >= out_buf.len) return null;
            out_buf[out_pos.*] = src[pos.*];
            out_pos.* += 1;
            pos.* += 1;
        }
        if (pos.* < src.len and src[pos.*] == ',') pos.* += 1;
    }

    if (out_pos.* >= out_buf.len) return null;
    out_buf[out_pos.*] = 0;
    out_pos.* += 1;
    return @ptrCast(&out_buf[start]);
}

fn skipCsvLineEnd(src: []const u8, pos: *usize) void {
    if (pos.* < src.len and src[pos.*] == '\r') pos.* += 1;
    if (pos.* < src.len and src[pos.*] == '\n') pos.* += 1;
}

/// Loads RFC-4180 CSV (supports UTF-8 BOM). Auto-detects:
///   - 2-column header: original,translation
///   - 5-column header: file,index,off_pos,original,translation
/// Only inserts rows where `translation` is non-empty!
fn loadLiveCsvFile(path: [*:0]const u8) void {
    const h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) return;
    defer _ = CloseHandle(h);

    const max_bytes: usize = 16 * 1024 * 1024;
    const raw_mem = VirtualAlloc(null, max_bytes, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
    const raw: [*]u8 = @ptrCast(raw_mem);
    var bytes_read: DWORD = 0;
    if (ReadFile(h, raw, max_bytes, &bytes_read, null) == 0 or bytes_read == 0) return;

    const str_mem = VirtualAlloc(null, 8 * 1024 * 1024, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
    const str_buf: [*]u8 = @ptrCast(str_mem);
    var str_pos: usize = 0;

    if (g_live_map == null) {
        const map_bytes = LIVE_MAP_CAP * @sizeOf(LiveEntry);
        const map_mem = VirtualAlloc(null, map_bytes, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
        g_live_map = @ptrCast(@alignCast(map_mem));
    }

    var src = raw[0..bytes_read];
    if (src.len >= 3 and src[0] == 0xEF and src[1] == 0xBB and src[2] == 0xBF) {
        src = src[3..];
    }

    var pos: usize = 0;
    // Count commas in header line to detect 2-col vs 5-col CSV
    var hdr_commas: usize = 0;
    while (pos < src.len and src[pos] != '\n' and src[pos] != '\r') : (pos += 1) {
        if (src[pos] == ',') hdr_commas += 1;
    }
    skipCsvLineEnd(src, &pos);
    const is_five_col = (hdr_commas >= 4);

    const before = g_live_count;
    var tmp_buf: [512]u8 = undefined;

    while (pos < src.len) {
        if (src[pos] == '\r' or src[pos] == '\n') {
            skipCsvLineEnd(src, &pos);
            continue;
        }

        if (is_five_col) {
            // Skip file, index, off_pos columns
            var tp: usize = 0;
            _ = parseCsvField(src, &pos, &tmp_buf, &tp);
            tp = 0;
            _ = parseCsvField(src, &pos, &tmp_buf, &tp);
            tp = 0;
            _ = parseCsvField(src, &pos, &tmp_buf, &tp);
        }

        const row_start = str_pos;
        const orig_ptr = parseCsvField(src, &pos, str_buf[0 .. 8 * 1024 * 1024], &str_pos) orelse break;
        const trans_ptr = parseCsvField(src, &pos, str_buf[0 .. 8 * 1024 * 1024], &str_pos) orelse {
            str_pos = row_start;
            skipCsvLineEnd(src, &pos);
            continue;
        };
        skipCsvLineEnd(src, &pos);

        if (orig_ptr[0] != 0 and trans_ptr[0] != 0) {
            liveMapInsert(orig_ptr, trans_ptr);
        } else {
            // Reclaim memory for untranslated rows!
            str_pos = row_start;
        }
    }
    logFmt("[viethoa] OK    live_csv ({s}): loaded {d} translated strings\r\n", .{ path, g_live_count - before });
}

fn readWholeFile(allocator: std.mem.Allocator, path: [*:0]const u8) ?[]u8 {
    const h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) return null;
    defer _ = CloseHandle(h);
    const sz = GetFileSize(h, null);
    if (sz == 0 or sz == 0xFFFFFFFF) return null;
    const buf = allocator.alloc(u8, sz) catch return null;
    var read_bytes: DWORD = 0;
    if (ReadFile(h, buf.ptr, sz, &read_bytes, null) == 0 or read_bytes != sz) {
        allocator.free(buf);
        return null;
    }
    return buf;
}

fn writeWholeFile(path: [*:0]const u8, data: []const u8) bool {
    const h = CreateFileA(path, GENERIC_WRITE, FILE_SHARE_READ, null, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, null);
    if (h == INVALID_HANDLE_VALUE) return false;
    defer _ = CloseHandle(h);
    var written: DWORD = 0;
    return WriteFile(h, data.ptr, @intCast(data.len), &written, null) != 0 and written == data.len;
}

/// Build an exact file+off_pos patched SDAT in %TEMP% straight from Data\VI\*.csv
/// so duplicate strings ("Ah..." -> "À..." vs "Ồ...") are ALWAYS context-accurate!
fn buildExactCsvSdat(
    orig_sdat_path: [*:0]const u8,
    csv_path: [*:0]const u8,
    temp_filename: []const u8,
    is_script: bool,
    out_a: *[512]u8,
    out_len: *usize,
    out_w: *[512]u16,
    out_wlen: *usize,
) void {
    const allocator = std.heap.page_allocator;
    const csv_bytes = readWholeFile(allocator, csv_path) orelse return;
    defer allocator.free(csv_bytes);

    var parsed = json_csv.parseCsv(allocator, csv_bytes) catch {
        logFmt("[viethoa] FAIL  parseCsv({s})\r\n", .{csv_path});
        return;
    };
    defer parsed.deinit();

    // Build map: filename -> (off_pos -> translation)
    var by_file = std.StringHashMap(std.AutoHashMap(u32, []const u8)).init(allocator);
    defer {
        var it = by_file.valueIterator();
        while (it.next()) |m| m.deinit();
        by_file.deinit();
    }

    var tr_count: usize = 0;
    for (parsed.items) |row| {
        if (row.translation.len == 0 or row.file.len == 0) continue;
        tr_count += 1;
        const gop = by_file.getOrPut(row.file) catch return;
        if (!gop.found_existing) {
            gop.value_ptr.* = std.AutoHashMap(u32, []const u8).init(allocator);
        }
        gop.value_ptr.put(row.off_pos, row.translation) catch return;
    }

    if (tr_count == 0) {
        logFmt("[viethoa] INFO  exact_csv ({s}): 0 translated rows, skipping\r\n", .{csv_path});
        return;
    }

    const sdat_bytes = readWholeFile(allocator, orig_sdat_path) orelse {
        logFmt("[viethoa] FAIL  exact_csv: cannot read {s}\r\n", .{orig_sdat_path});
        return;
    };
    defer allocator.free(sdat_bytes);

    var archive = pak.parse(allocator, sdat_bytes) catch return;
    defer archive.deinit();

    const out_entries = allocator.alloc(pak.OutEntry, archive.entries.len) catch return;
    defer allocator.free(out_entries);

    var rebuilt_bufs: std.ArrayList([]u8) = .empty;
    defer {
        for (rebuilt_bufs.items) |b| allocator.free(b);
        rebuilt_bufs.deinit(allocator);
    }

    var files_mod: usize = 0;
    for (archive.entries, 0..) |e, i| {
        if (by_file.get(e.filename)) |map| {
            if (map.count() > 0) {
                if (is_script and csts.isStsc(e.data)) {
                    const strs = csts.extractStrings(allocator, e.data) catch {
                        out_entries[i] = .{ .filename = e.filename, .data = e.data };
                        continue;
                    };
                    defer allocator.free(strs);
                    const new_texts = allocator.alloc([]const u8, strs.len) catch {
                        out_entries[i] = .{ .filename = e.filename, .data = e.data };
                        continue;
                    };
                    defer allocator.free(new_texts);
                    for (strs, 0..) |s, idx| {
                        new_texts[idx] = map.get(s.off_pos) orelse s.text;
                    }
                    if (csts.rebuildScript(allocator, e.data, strs, new_texts)) |rb| {
                        rebuilt_bufs.append(allocator, rb) catch {};
                        out_entries[i] = .{ .filename = e.filename, .data = rb };
                        files_mod += 1;
                        continue;
                    } else |_| {}
                } else if (!is_script and dbd.isTargetDbd(e.filename)) {
                    var tbl = dbd.parse(allocator, e.data) catch {
                        out_entries[i] = .{ .filename = e.filename, .data = e.data };
                        continue;
                    };
                    defer tbl.deinit();
                    const new_texts = allocator.alloc([]const u8, tbl.strings.len) catch {
                        out_entries[i] = .{ .filename = e.filename, .data = e.data };
                        continue;
                    };
                    defer allocator.free(new_texts);
                    for (tbl.strings, 0..) |s, idx| {
                        new_texts[idx] = map.get(s.off_pos) orelse s.text;
                    }
                    if (dbd.rebuild(allocator, e.data, &tbl, new_texts)) |rb| {
                        rebuilt_bufs.append(allocator, rb) catch {};
                        out_entries[i] = .{ .filename = e.filename, .data = rb };
                        files_mod += 1;
                        continue;
                    } else |_| {}
                }
            }
        }
        out_entries[i] = .{ .filename = e.filename, .data = e.data };
    }

    const packed_bytes = pak.build(allocator, out_entries) catch return;
    defer allocator.free(packed_bytes);

    // Write to %TEMP%\<temp_filename>
    var tmp_dir: [384]u8 = undefined;
    const tlen = GetTempPathA(tmp_dir.len, &tmp_dir);
    if (tlen == 0 or tlen + temp_filename.len + 1 >= out_a.len) return;
    @memcpy(out_a[0..tlen], tmp_dir[0..tlen]);
    @memcpy(out_a[tlen .. tlen + temp_filename.len], temp_filename);
    out_a[tlen + temp_filename.len] = 0;

    if (writeWholeFile(@ptrCast(out_a), packed_bytes)) {
        const total_len = tlen + temp_filename.len;
        out_len.* = total_len;
        for (0..total_len) |k| {
            out_w[k] = out_a[k];
        }
        out_w[total_len] = 0;
        out_wlen.* = total_len;
        logFmt("[viethoa] OK    exact_csv ({s}): {d} rows -> {d} files in %TEMP%\r\n", .{ csv_path, tr_count, files_mod });
    }
}

fn installLiveJsonHook(base_addr: usize, hook_rva: usize, expected: [8]u8) void {
    // SetTextEx(this, const char* utf8, ...)
    const hook_addr = base_addr + hook_rva;
    const ret_addr = hook_addr + 8;
    const ptr: [*]const u8 = @ptrFromInt(hook_addr);

    if (!std.mem.eql(u8, ptr[0..expected.len], &expected)) {
        logFmt("[viethoa] FAIL  live_csv_hook (RVA 0x{X}, addr 0x{X:0>8}): unexpected bytes\r\n", .{ hook_rva, hook_addr });
        return;
    }

    // 1. Exact file+off_pos CSV -> %TEMP% SDAT redirect (handles duplicate strings per scene!)
    buildExactCsvSdat("Data\\ENG\\ScriptEvent.sdat", "Data\\VI\\ScriptEvent.csv", "umot_vi_ScriptEvent.sdat", true, &g_redir_script_a, &g_redir_script_len, &g_redir_script_w, &g_redir_script_wlen);
    buildExactCsvSdat("Data\\ENG\\DataBase.sdat", "Data\\VI\\DataBase.csv", "umot_vi_DataBase.sdat", false, &g_redir_db_a, &g_redir_db_len, &g_redir_db_w, &g_redir_db_wlen);

    // 2. Quick UI/menu overrides via viethoa_live.csv (original -> translation)
    loadLiveCsvFile("Data\\VI\\viethoa_live.csv");
    if (g_live_count == 0) {
        logWrite("[viethoa] INFO  live_csv_hook skipped (0 viethoa_live.csv entries)\r\n");
        return;
    }

    const mem = VirtualAlloc(null, 64, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE) orelse return;
    const stub: [*]u8 = @ptrCast(mem);
    const stub_addr: usize = @intFromPtr(stub);
    const helper_addr: usize = @intFromPtr(&lookupLiveTranslation);

    var n: usize = 0;
    stub[n] = 0x9C; n += 1; // pushfd
    stub[n] = 0x60; n += 1; // pushad
    // push dword ptr [esp+0x28]  => FF 74 24 28
    stub[n] = 0xFF; stub[n + 1] = 0x74; stub[n + 2] = 0x24; stub[n + 3] = 0x28; n += 4;
    writeCallRel32(stub + n, stub_addr + n, helper_addr); n += 5;
    stub[n] = 0x83; stub[n + 1] = 0xC4; stub[n + 2] = 0x04; n += 3; // add esp, 4
    // mov dword ptr [esp+0x28], eax => 89 44 24 28
    stub[n] = 0x89; stub[n + 1] = 0x44; stub[n + 2] = 0x24; stub[n + 3] = 0x28; n += 4;
    stub[n] = 0x61; n += 1; // popad
    stub[n] = 0x9D; n += 1; // popfd
    // Original 8 bytes
    @memcpy(stub[n .. n + 8], &expected);
    n += 8;
    writeJmpRel32(stub + n, stub_addr + n, ret_addr);

    var jmp_patch: [8]u8 = .{ 0xE9, 0, 0, 0, 0, 0x90, 0x90, 0x90 };
    writeJmpRel32(&jmp_patch, hook_addr, stub_addr);

    if (patchBytes(hook_addr, &jmp_patch)) {
        logFmt("[viethoa] OK    live_json_hook (RVA 0x{X} -> stub 0x{X:0>8}, {d} entries)\r\n", .{ hook_rva, stub_addr, g_live_count });
    } else {
        logWrite("[viethoa] FAIL  live_json_hook: VirtualProtect failed\r\n");
    }
}

fn applyRuntimePatches() void {
    logOpen();
    defer logClose();

    logWrite("[viethoa] dinput8.dll attached (DLL_PROCESS_ATTACH)\r\n");
    const cfg = loadConfig();
    g_proportional = cfg.proportional;
    g_default_char_scale_bits = @bitCast(cfg.char_scale);
    g_cur_char_scale_bits = g_default_char_scale_bits;
    g_space_scale = cfg.space_scale;
    g_line_scale = cfg.line_scale;

    if (g_proportional) {
        loadWidthsFile();
    }

    logFmt("[viethoa] Config: always_use_fnt={} always_half_width={} proportional={} char_scale={d:.2} line_scale={d:.2}\r\n", .{
        cfg.always_use_fnt,
        cfg.always_half_width,
        cfg.proportional,
        cfg.char_scale,
        cfg.line_scale,
    });

    const base_mod = GetModuleHandleW(null) orelse {
        logWrite("[viethoa] ERROR: GetModuleHandleW(null) returned null\r\n");
        return;
    };
    const base_addr: usize = @intFromPtr(base_mod);
    const offsets = detectExeOffsets(base_addr);
    logFmt("[viethoa] ImageBase = 0x{X:0>8} | Detected = {s}\r\n", .{ base_addr, @tagName(offsets.version) });

    hookIatCreateFile(base_addr);

    if (cfg.always_use_fnt) {
        const fnt_addr = base_addr + offsets.always_use_fnt;
        const p: [*]const u8 = @ptrFromInt(fnt_addr);
        if (p[0] == 0x74) {
            if (patchBytes(fnt_addr, &.{0xEB})) {
                logFmt("[viethoa] OK    always_use_fnt (RVA 0x{X} / addr 0x{X:0>8}): patched\r\n", .{ offsets.always_use_fnt, fnt_addr });
            }
        } else if (p[0] == 0xEB) {
            logWrite("[viethoa] SKIP  always_use_fnt: already patched\r\n");
        }
    }

    if (cfg.always_half_width) {
        installCharScaleHook(base_addr, offsets.char_scale_hook);
    }

    if (cfg.space_scale != 0.50) {
        installSpaceScaleHook(base_addr, offsets.space_scale_hook);
    }

    if (cfg.line_scale != 1.00) {
        installLineScaleHook(base_addr, offsets.line_scale_hook);
    }

    if (offsets.has_menu_table) {
        applyMenuStringPatches(base_addr, offsets.version);
    }

    if (cfg.live_json) {
        installLiveJsonHook(base_addr, offsets.live_json_hook, offsets.live_prologue);
    }

    logWrite("[viethoa] Done.\r\n");
}

fn loadRealDInput8() ?DirectInput8CreateFn {
    if (real_create_fn) |fn_ptr| return fn_ptr;

    var buf: [512]u16 = undefined;
    const len = GetSystemDirectoryW(&buf, @intCast(buf.len - 20));
    if (len == 0) return null;

    const suffix = [_]u16{ '\\', 'd', 'i', 'n', 'p', 'u', 't', '8', '.', 'd', 'l', 'l', 0 };
    for (suffix, 0..) |ch, i| {
        buf[len + i] = ch;
    }

    const mod = LoadLibraryW(@ptrCast(&buf)) orelse return null;
    real_dinput8 = mod;
    const proc = GetProcAddress(mod, "DirectInput8Create") orelse return null;
    const typed: DirectInput8CreateFn = @ptrCast(@alignCast(proc));
    real_create_fn = typed;
    return typed;
}

pub export fn DirectInput8Create(
    hinst: ?*anyopaque,
    dwVersion: DWORD,
    riidltf: *const anyopaque,
    ppvOut: *?*anyopaque,
    punkOuter: ?*anyopaque,
) callconv(.winapi) i32 {
    const fn_ptr = loadRealDInput8() orelse return -2147467259;
    return fn_ptr(hinst, dwVersion, riidltf, ppvOut, punkOuter);
}

pub export fn DllMain(hinstDLL: HMODULE, fdwReason: DWORD, lpvReserved: ?*anyopaque) callconv(.winapi) win.BOOL {
    _ = hinstDLL;
    _ = lpvReserved;
    switch (fdwReason) {
        DLL_PROCESS_ATTACH => applyRuntimePatches(),
        DLL_PROCESS_DETACH => {
            if (real_dinput8) |mod| {
                _ = FreeLibrary(mod);
                real_dinput8 = null;
                real_create_fn = null;
            }
        },
        else => {},
    }
    return .TRUE;
}
