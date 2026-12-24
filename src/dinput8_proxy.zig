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
extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;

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
var g_proportional: bool = false;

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
    line_scale: f32 = 0.85,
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
        } else if (std.mem.eql(u8, key, "line_scale")) {
            cfg.line_scale = std.fmt.parseFloat(f32, val) catch cfg.line_scale;
        }
    }
    return cfg;
}

fn loadWidthsFile() void {
    const h = CreateFileA("viethoa_widths.bin", GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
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

fn installCharScaleHook(base_addr: usize) void {
    // Steam v1 RVA 0xD8BB2 (file 0xD7FB2):
    //   77 06                ja  +6
    //   F3 0F 59 CF          mulss xmm1, xmm7
    //   EB 10                jmp +0x10  (-> RVA 0xD8BCA)
    // Register ESI holds the 4-byte reversed UTF-8 key of the current glyph!
    const hook_addr = base_addr + 0xD8BB2;
    const ret_addr = base_addr + 0xD8BCA;
    const expected = [_]u8{ 0x77, 0x06, 0xF3, 0x0F, 0x59, 0xCF, 0xEB, 0x10 };
    const ptr: [*]const u8 = @ptrFromInt(hook_addr);

    if (!std.mem.eql(u8, ptr[0..expected.len], &expected)) {
        logFmt("[viethoa] FAIL  char_scale_hook (addr 0x{X:0>8}): unexpected bytes\r\n", .{hook_addr});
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
        logFmt("[viethoa] OK    char_scale_hook (RVA 0xD8BB2 -> stub 0x{X:0>8}, proportional={}, fallback={d:.2})\r\n", .{
            stub_addr,
            g_proportional,
            @as(f32, @bitCast(g_default_char_scale_bits)),
        });
    } else {
        logWrite("[viethoa] FAIL  char_scale_hook: VirtualProtect failed\r\n");
    }
}

fn installLineScaleHook(base_addr: usize) void {
    // Steam v1 RVA 0xD80AC (file 0xD74AC):
    //   F3 0F 11 44 24 24    movss dword ptr [esp+0x24], xmm0
    const hook_addr = base_addr + 0xD80AC;
    const ret_addr = hook_addr + 6;
    const expected = [_]u8{ 0xF3, 0x0F, 0x11, 0x44, 0x24, 0x24 };
    const ptr: [*]const u8 = @ptrFromInt(hook_addr);

    if (!std.mem.eql(u8, ptr[0..expected.len], &expected)) {
        logFmt("[viethoa] FAIL  line_scale_hook (addr 0x{X:0>8}): unexpected bytes\r\n", .{hook_addr});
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
        logFmt("[viethoa] OK    line_scale_hook (RVA 0xD80AC -> stub 0x{X:0>8}, scale={d:.2})\r\n", .{ stub_addr, g_line_scale });
    } else {
        logWrite("[viethoa] FAIL  line_scale_hook: VirtualProtect failed\r\n");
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
    logFmt("[viethoa] ImageBase = 0x{X:0>8}\r\n", .{base_addr});

    if (cfg.always_use_fnt) {
        const fnt_addr = base_addr + 0xD7FBD;
        const p: [*]const u8 = @ptrFromInt(fnt_addr);
        if (p[0] == 0x74) {
            if (patchBytes(fnt_addr, &.{0xEB})) {
                logFmt("[viethoa] OK    always_use_fnt (RVA 0xD7FBD / addr 0x{X:0>8}): patched\r\n", .{fnt_addr});
            }
        } else if (p[0] == 0xEB) {
            logWrite("[viethoa] SKIP  always_use_fnt: already patched\r\n");
        }
    }

    if (cfg.always_half_width) {
        installCharScaleHook(base_addr);
    }

    if (cfg.line_scale != 1.00) {
        installLineScaleHook(base_addr);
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
