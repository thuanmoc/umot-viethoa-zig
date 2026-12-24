const std = @import("std");
const patcher = @import("patcher.zig");
const pak = @import("pak.zig");
const csts = @import("csts.zig");
const json_csv = @import("json_csv.zig");
const fnt = @import("fnt.zig");
const tex = @import("tex.zig");
const dbd = @import("dbd.zig");

const usage =
    \\Utawarerumono: Mask of Truth [Steam v1] Vietnamese Tool (Zig)
    \\
    \\Usage:
    \\  viethoa status          <game.exe>
    \\  viethoa patch           <game.exe>
    \\  viethoa unpatch         <game.exe>
    \\  viethoa sdat-info       <file.sdat>
    \\  viethoa sdat-unpack     <file.sdat> <out_dir>
    \\  viethoa sdat-repack     <orig.sdat> <in_dir> <out.sdat>
    \\  viethoa export-json     <file.sdat> <out.json>
    \\  viethoa export-csv      <file.sdat> <out.csv>
    \\  viethoa json-to-csv     <in.json>   <out.csv>
    \\  viethoa import-json     <in.sdat>   <in.json> <out.sdat>
    \\  viethoa import-csv      <in.sdat>   <in.csv>  <out.sdat>
    \\  viethoa dbd-export-json <db.sdat>   <out.json>
    \\  viethoa dbd-export-csv  <db.sdat>   <out.csv>
    \\  viethoa dbd-import-json <in.sdat>   <in.json> <out.sdat>
    \\  viethoa dbd-import-csv  <in.sdat>   <in.csv>  <out.sdat>
    \\  viethoa font-info       <Font.fnt>
    \\  viethoa font-patch-vn   <in.fnt>    <out.fnt> [font_name] [px] [unify:0|1] [weight] [left:0|1] [widths.bin]
    \\  viethoa font-export-bmp <in.fnt>    <out.bmp>
    \\  viethoa font-import-bmp <in.fnt>    <in.bmp>  <out.fnt>
    \\  viethoa tex-decode      <in.tex>    <out.bmp>
    \\  viethoa tex-encode      <in.bmp>    <out.tex> [orig.tex]
    \\
;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());

    if (args.len < 2) {
        std.debug.print("{s}", .{usage});
        return;
    }

    const cmd = args[1];

    if (std.mem.eql(u8, cmd, "status")) {
        if (args.len < 3) return error.MissingArg;
        try cmdStatus(allocator, io, args[2]);
    } else if (std.mem.eql(u8, cmd, "patch")) {
        if (args.len < 3) return error.MissingArg;
        try cmdPatch(allocator, io, args[2], false);
    } else if (std.mem.eql(u8, cmd, "unpatch")) {
        if (args.len < 3) return error.MissingArg;
        try cmdPatch(allocator, io, args[2], true);
    } else if (std.mem.eql(u8, cmd, "sdat-info")) {
        if (args.len < 3) return error.MissingArg;
        try cmdSdatInfo(allocator, io, args[2]);
    } else if (std.mem.eql(u8, cmd, "sdat-unpack")) {
        if (args.len < 4) return error.MissingArg;
        try cmdSdatUnpack(allocator, io, args[2], args[3]);
    } else if (std.mem.eql(u8, cmd, "sdat-repack")) {
        if (args.len < 5) return error.MissingArg;
        try cmdSdatRepack(allocator, io, args[2], args[3], args[4]);
    } else if (std.mem.eql(u8, cmd, "export-json")) {
        if (args.len < 4) return error.MissingArg;
        try cmdExport(allocator, io, args[2], args[3], .json);
    } else if (std.mem.eql(u8, cmd, "export-csv")) {
        if (args.len < 4) return error.MissingArg;
        try cmdExport(allocator, io, args[2], args[3], .csv);
    } else if (std.mem.eql(u8, cmd, "json-to-csv")) {
        if (args.len < 4) return error.MissingArg;
        try cmdJsonToCsv(allocator, io, args[2], args[3]);
    } else if (std.mem.eql(u8, cmd, "import-json")) {
        if (args.len < 5) return error.MissingArg;
        try cmdImport(allocator, io, args[2], args[3], args[4], .json, .script);
    } else if (std.mem.eql(u8, cmd, "import-csv")) {
        if (args.len < 5) return error.MissingArg;
        try cmdImport(allocator, io, args[2], args[3], args[4], .csv, .script);
    } else if (std.mem.eql(u8, cmd, "dbd-export-json")) {
        if (args.len < 4) return error.MissingArg;
        try cmdDbdExport(allocator, io, args[2], args[3], .json);
    } else if (std.mem.eql(u8, cmd, "dbd-export-csv")) {
        if (args.len < 4) return error.MissingArg;
        try cmdDbdExport(allocator, io, args[2], args[3], .csv);
    } else if (std.mem.eql(u8, cmd, "dbd-import-json")) {
        if (args.len < 5) return error.MissingArg;
        try cmdImport(allocator, io, args[2], args[3], args[4], .json, .dbd);
    } else if (std.mem.eql(u8, cmd, "dbd-import-csv")) {
        if (args.len < 5) return error.MissingArg;
        try cmdImport(allocator, io, args[2], args[3], args[4], .csv, .dbd);
    } else if (std.mem.eql(u8, cmd, "font-info")) {
        if (args.len < 3) return error.MissingArg;
        try cmdFontInfo(allocator, io, args[2]);
    } else if (std.mem.eql(u8, cmd, "font-patch-vn")) {
        if (args.len < 4) return error.MissingArg;
        const font_name = if (args.len >= 5) args[4] else "Segoe UI";
        const px_height: i32 = if (args.len >= 6) try std.fmt.parseInt(i32, args[5], 10) else 25;
        const unify_ascii: bool = if (args.len >= 7) !std.mem.eql(u8, args[6], "0") else true;
        const weight: c_int = if (args.len >= 8) try std.fmt.parseInt(c_int, args[7], 10) else 600;
        const left_align: bool = if (args.len >= 9) !std.mem.eql(u8, args[8], "0") else true;
        const out_widths: ?[]const u8 = if (args.len >= 10) args[9] else null;
        try cmdFontPatchVn(allocator, io, args[2], args[3], font_name, px_height, unify_ascii, weight, left_align, out_widths);
    } else if (std.mem.eql(u8, cmd, "font-export-bmp")) {
        if (args.len < 4) return error.MissingArg;
        try cmdFontExportBmp(allocator, io, args[2], args[3]);
    } else if (std.mem.eql(u8, cmd, "font-import-bmp")) {
        if (args.len < 5) return error.MissingArg;
        try cmdFontImportBmp(allocator, io, args[2], args[3], args[4]);
    } else if (std.mem.eql(u8, cmd, "tex-decode")) {
        if (args.len < 4) return error.MissingArg;
        try cmdTexDecode(allocator, io, args[2], args[3]);
    } else if (std.mem.eql(u8, cmd, "tex-encode")) {
        if (args.len < 4) return error.MissingArg;
        const orig_tex: ?[]const u8 = if (args.len >= 5) args[4] else null;
        try cmdTexEncode(allocator, io, args[2], args[3], orig_tex);
    } else {
        std.debug.print("{s}", .{usage});
    }
}

fn readFileAlloc(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(512 * 1024 * 1024));
}

fn cmdStatus(allocator: std.mem.Allocator, io: std.Io, exe_path: []const u8) !void {
    const data = try readFileAlloc(allocator, io, exe_path);
    defer allocator.free(data);

    std.debug.print("File: {s} ({d} bytes)\n", .{ exe_path, data.len });
    for (patcher.v1_patches) |p| {
        const st = patcher.checkPatch(data, p);
        std.debug.print("  [0x{X} / RVA 0x{X}] {s}: {s}\n", .{ p.file_offset, p.rva, p.name, @tagName(st) });
    }
}

fn cmdPatch(allocator: std.mem.Allocator, io: std.Io, exe_path: []const u8, revert: bool) !void {
    const data = try readFileAlloc(allocator, io, exe_path);
    defer allocator.free(data);

    if (!revert) {
        const bak_path = try std.fmt.allocPrint(allocator, "{s}.bak", .{exe_path});
        defer allocator.free(bak_path);
        const bak_exists = blk: {
            std.Io.Dir.cwd().access(io, bak_path, .{}) catch break :blk false;
            break :blk true;
        };
        if (!bak_exists) {
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = bak_path, .data = data });
            std.debug.print("Backup saved: {s}\n", .{bak_path});
        }
    }

    var changed: usize = 0;
    for (patcher.v1_patches) |p| {
        const did = if (revert)
            try patcher.revertPatch(data, p)
        else
            try patcher.applyPatch(data, p);
        if (did) {
            changed += 1;
            std.debug.print("  {s} {s} (0x{X})\n", .{ if (revert) "Reverted" else "Applied", p.name, p.file_offset });
        } else {
            std.debug.print("  Skipped {s} (already in target state)\n", .{p.name});
        }
    }

    if (changed > 0) {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = exe_path, .data = data });
        std.debug.print("Updated {s} ({d} patches changed).\n", .{ exe_path, changed });
    } else {
        std.debug.print("No changes needed.\n", .{});
    }
}

fn cmdSdatInfo(allocator: std.mem.Allocator, io: std.Io, sdat_path: []const u8) !void {
    const data = try readFileAlloc(allocator, io, sdat_path);
    defer allocator.free(data);

    var archive = try pak.parse(allocator, data);
    defer archive.deinit();

    var stsc_count: usize = 0;
    for (archive.entries) |e| {
        if (csts.isStsc(e.data)) stsc_count += 1;
    }

    std.debug.print("Archive: {s}\n", .{sdat_path});
    std.debug.print("Entries: {d} (STSC scripts: {d})\n", .{ archive.entries.len, stsc_count });

    const limit = @min(archive.entries.len, 15);
    for (archive.entries[0..limit], 0..) |e, i| {
        const tag = if (csts.isStsc(e.data)) "STSC" else "DATA";
        std.debug.print("  [{d:>4}] {s}  off=0x{X:<6} len={d:<7} [{s}]\n", .{ i, e.filename, e.offset, e.length, tag });
    }
    if (archive.entries.len > limit) {
        std.debug.print("  ... ({d} more)\n", .{archive.entries.len - limit});
    }
}

fn cmdSdatUnpack(allocator: std.mem.Allocator, io: std.Io, sdat_path: []const u8, out_dir: []const u8) !void {
    const data = try readFileAlloc(allocator, io, sdat_path);
    defer allocator.free(data);

    var archive = try pak.parse(allocator, data);
    defer archive.deinit();

    try std.Io.Dir.cwd().createDirPath(io, out_dir);

    for (archive.entries) |e| {
        const full_path = try std.fs.path.join(allocator, &.{ out_dir, e.filename });
        defer allocator.free(full_path);

        if (std.fs.path.dirname(full_path)) |dir| {
            try std.Io.Dir.cwd().createDirPath(io, dir);
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full_path, .data = e.data });
    }

    std.debug.print("Unpacked {d} files from {s} -> {s}\n", .{ archive.entries.len, sdat_path, out_dir });
}

/// Repack files from `in_dir` preserving exact entry order & filenames from `orig_sdat`.
fn cmdSdatRepack(allocator: std.mem.Allocator, io: std.Io, orig_sdat: []const u8, in_dir: []const u8, out_sdat: []const u8) !void {
    const orig_data = try readFileAlloc(allocator, io, orig_sdat);
    defer allocator.free(orig_data);

    var archive = try pak.parse(allocator, orig_data);
    defer archive.deinit();

    var out_entries = try allocator.alloc(pak.OutEntry, archive.entries.len);
    defer allocator.free(out_entries);

    var loaded_bufs: std.ArrayList([]u8) = .empty;
    defer {
        for (loaded_bufs.items) |b| allocator.free(b);
        loaded_bufs.deinit(allocator);
    }

    for (archive.entries, 0..) |e, i| {
        const full_path = try std.fs.path.join(allocator, &.{ in_dir, e.filename });
        defer allocator.free(full_path);

        const buf = readFileAlloc(allocator, io, full_path) catch e.data;
        if (buf.ptr != e.data.ptr) {
            try loaded_bufs.append(allocator, @constCast(buf));
        }
        out_entries[i] = .{
            .filename = e.filename,
            .data = buf,
        };
    }

    const packed_bytes = try pak.build(allocator, out_entries);
    defer allocator.free(packed_bytes);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_sdat, .data = packed_bytes });
    std.debug.print("Repacked {d} entries ({d} bytes) -> {s}\n", .{ out_entries.len, packed_bytes.len, out_sdat });
}

const ExportFmt = enum { json, csv };

fn cmdExport(allocator: std.mem.Allocator, io: std.Io, sdat_path: []const u8, out_path: []const u8, fmt: ExportFmt) !void {
    const data = try readFileAlloc(allocator, io, sdat_path);
    defer allocator.free(data);

    var archive = try pak.parse(allocator, data);
    defer archive.deinit();

    var all_entries: std.ArrayList(json_csv.TranslationEntry) = .empty;
    defer all_entries.deinit(allocator);

    var script_count: usize = 0;
    for (archive.entries) |e| {
        if (!csts.isStsc(e.data)) continue;
        script_count += 1;

        const strs = try csts.extractStrings(allocator, e.data);
        defer allocator.free(strs);

        for (strs, 0..) |s, idx| {
            try all_entries.append(allocator, .{
                .file = e.filename,
                .index = idx,
                .off_pos = s.off_pos,
                .original = s.text,
                .translation = "",
            });
        }
    }

    const output = switch (fmt) {
        .json => try json_csv.serializeJson(allocator, all_entries.items),
        .csv => try json_csv.serializeCsv(allocator, all_entries.items),
    };
    defer allocator.free(output);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = output });
    std.debug.print("Exported {d} strings from {d} STSC scripts -> {s} ({d} bytes)\n", .{
        all_entries.items.len,
        script_count,
        out_path,
        output.len,
    });
}

fn cmdJsonToCsv(allocator: std.mem.Allocator, io: std.Io, in_json: []const u8, out_csv: []const u8) !void {
    const json_bytes = try readFileAlloc(allocator, io, in_json);
    defer allocator.free(json_bytes);

    var parsed = try json_csv.parseJson(allocator, json_bytes);
    defer parsed.deinit();

    const csv_bytes = try json_csv.serializeCsv(allocator, parsed.value);
    defer allocator.free(csv_bytes);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_csv, .data = csv_bytes });
    std.debug.print("Converted {d} entries: {s} -> {s}\n", .{ parsed.value.len, in_json, out_csv });
}

const ImportKind = enum { script, dbd };

fn cmdImport(
    allocator: std.mem.Allocator,
    io: std.Io,
    in_sdat: []const u8,
    in_table: []const u8,
    out_sdat: []const u8,
    fmt: ExportFmt,
    kind: ImportKind,
) !void {
    const sdat_bytes = try readFileAlloc(allocator, io, in_sdat);
    defer allocator.free(sdat_bytes);

    const table_bytes = try readFileAlloc(allocator, io, in_table);
    defer allocator.free(table_bytes);

    var archive = try pak.parse(allocator, sdat_bytes);
    defer archive.deinit();

    var json_parsed: ?std.json.Parsed([]json_csv.TranslationEntry) = null;
    defer if (json_parsed) |*jp| jp.deinit();
    var csv_parsed: ?json_csv.OwnedEntries = null;
    defer if (csv_parsed) |*cp| cp.deinit();

    const entries_slice: []const json_csv.TranslationEntry = switch (fmt) {
        .json => blk: {
            json_parsed = try json_csv.parseJson(allocator, table_bytes);
            break :blk json_parsed.?.value;
        },
        .csv => blk: {
            csv_parsed = try json_csv.parseCsv(allocator, table_bytes);
            break :blk csv_parsed.?.items;
        },
    };

    var by_file = std.StringHashMap(std.AutoHashMap(u32, []const u8)).init(allocator);
    defer {
        var it = by_file.valueIterator();
        while (it.next()) |m| m.deinit();
        by_file.deinit();
    }

    var translated_total: usize = 0;
    for (entries_slice) |tr| {
        if (tr.translation.len == 0) continue;
        translated_total += 1;
        const gop = try by_file.getOrPut(tr.file);
        if (!gop.found_existing) {
            gop.value_ptr.* = std.AutoHashMap(u32, []const u8).init(allocator);
        }
        try gop.value_ptr.put(tr.off_pos, tr.translation);
    }

    var out_entries = try allocator.alloc(pak.OutEntry, archive.entries.len);
    defer allocator.free(out_entries);

    var rebuilt_bufs: std.ArrayList([]u8) = .empty;
    defer {
        for (rebuilt_bufs.items) |b| allocator.free(b);
        rebuilt_bufs.deinit(allocator);
    }

    var files_modified: usize = 0;
    for (archive.entries, 0..) |e, i| {
        if (by_file.get(e.filename)) |map| {
            if (map.count() > 0) {
                switch (kind) {
                    .script => if (csts.isStsc(e.data)) {
                        const strs = try csts.extractStrings(allocator, e.data);
                        defer allocator.free(strs);
                        var new_texts = try allocator.alloc([]const u8, strs.len);
                        defer allocator.free(new_texts);
                        for (strs, 0..) |s, idx| {
                            new_texts[idx] = map.get(s.off_pos) orelse s.text;
                        }
                        const rebuilt = try csts.rebuildScript(allocator, e.data, strs, new_texts);
                        try rebuilt_bufs.append(allocator, rebuilt);
                        out_entries[i] = .{ .filename = e.filename, .data = rebuilt };
                        files_modified += 1;
                        continue;
                    },
                    .dbd => if (dbd.isTargetDbd(e.filename)) {
                        var tbl = try dbd.parse(allocator, e.data);
                        defer tbl.deinit();
                        var new_texts = try allocator.alloc([]const u8, tbl.strings.len);
                        defer allocator.free(new_texts);
                        for (tbl.strings, 0..) |s, idx| {
                            new_texts[idx] = map.get(s.off_pos) orelse s.text;
                        }
                        const rebuilt = try dbd.rebuild(allocator, e.data, &tbl, new_texts);
                        try rebuilt_bufs.append(allocator, rebuilt);
                        out_entries[i] = .{ .filename = e.filename, .data = rebuilt };
                        files_modified += 1;
                        continue;
                    },
                }
            }
        }
        out_entries[i] = .{ .filename = e.filename, .data = e.data };
    }

    const packed_bytes = try pak.build(allocator, out_entries);
    defer allocator.free(packed_bytes);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_sdat, .data = packed_bytes });
    std.debug.print("Imported {d} translated strings ({s}/{s}) into {d} files -> {s} ({d} bytes)\n", .{
        translated_total,
        @tagName(kind),
        @tagName(fmt),
        files_modified,
        out_sdat,
        packed_bytes.len,
    });
}

fn cmdFontInfo(allocator: std.mem.Allocator, io: std.Io, fnt_path: []const u8) !void {
    const data = try readFileAlloc(allocator, io, fnt_path);
    defer allocator.free(data);

    var font = try fnt.parse(allocator, data);
    defer font.deinit();

    const cols = font.tex_width / font.font_size;
    const rows = font.tex_height / font.font_size;
    std.debug.print("Font: {s}\n", .{fnt_path});
    std.debug.print("  Glyph size: {d}x{d} px\n", .{ font.font_size, font.font_size });
    std.debug.print("  Atlas: {d}x{d} px ({d}x{d} = {d} slots)\n", .{ font.tex_width, font.tex_height, cols, rows, cols * rows });
    std.debug.print("  Entries: {d} ({d} free slots)\n", .{ font.entries.len, (cols * rows) - font.entries.len });
}

fn cmdFontPatchVn(
    allocator: std.mem.Allocator,
    io: std.Io,
    in_fnt: []const u8,
    out_fnt: []const u8,
    font_name: []const u8,
    px_height: i32,
    unify_ascii: bool,
    weight: c_int,
    left_align: bool,
    out_widths: ?[]const u8,
) !void {
    const data = try readFileAlloc(allocator, io, in_fnt);
    defer allocator.free(data);

    var font = try fnt.parse(allocator, data);
    defer font.deinit();

    const res = try fnt.patchVietnamese(allocator, &font, font_name, px_height, unify_ascii, weight, left_align);
    defer allocator.free(res.widths);

    const out_bytes = try fnt.serialize(allocator, &font);
    defer allocator.free(out_bytes);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_fnt, .data = out_bytes });

    if (out_widths) |wpath| {
        const wbytes = try fnt.serializeWidths(allocator, res.widths);
        defer allocator.free(wbytes);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = wpath, .data = wbytes });
        std.debug.print("Saved {d} proportional widths -> {s} ({d} bytes)\n", .{ res.widths.len, wpath, wbytes.len });
    }

    std.debug.print("Patched '{s}' ({d}px, weight={d}, unify_ascii={}, left_align={}): +{d} added, {d} replaced -> {s} ({d}x{d}, {d} glyphs)\n", .{
        font_name,
        px_height,
        weight,
        unify_ascii,
        left_align,
        res.added,
        res.replaced,
        out_fnt,
        font.tex_width,
        font.tex_height,
        font.entries.len,
    });
}

fn cmdFontExportBmp(allocator: std.mem.Allocator, io: std.Io, in_fnt: []const u8, out_bmp: []const u8) !void {
    const data = try readFileAlloc(allocator, io, in_fnt);
    defer allocator.free(data);

    var font = try fnt.parse(allocator, data);
    defer font.deinit();

    const bmp = try fnt.exportAtlasBmp(allocator, &font);
    defer allocator.free(bmp);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_bmp, .data = bmp });
    std.debug.print("Exported font atlas {s} ({d}x{d}, {d} glyphs) -> {s} ({d} bytes)\n", .{
        in_fnt,
        font.tex_width,
        font.tex_height,
        font.entries.len,
        out_bmp,
        bmp.len,
    });
}

fn cmdFontImportBmp(allocator: std.mem.Allocator, io: std.Io, in_fnt: []const u8, in_bmp: []const u8, out_fnt: []const u8) !void {
    const fnt_data = try readFileAlloc(allocator, io, in_fnt);
    defer allocator.free(fnt_data);

    const bmp_data = try readFileAlloc(allocator, io, in_bmp);
    defer allocator.free(bmp_data);

    var font = try fnt.parse(allocator, fnt_data);
    defer font.deinit();

    try fnt.importAtlasBmp(&font, bmp_data);

    const out_bytes = try fnt.serialize(allocator, &font);
    defer allocator.free(out_bytes);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_fnt, .data = out_bytes });
    std.debug.print("Imported font atlas {s} ({d}x{d}) -> {s} ({d} bytes)\n", .{
        in_bmp,
        font.tex_width,
        font.tex_height,
        out_fnt,
        out_bytes.len,
    });
}

fn cmdDbdExport(allocator: std.mem.Allocator, io: std.Io, sdat_path: []const u8, out_path: []const u8, fmt: ExportFmt) !void {
    const data = try readFileAlloc(allocator, io, sdat_path);
    defer allocator.free(data);

    var archive = try pak.parse(allocator, data);
    defer archive.deinit();

    var all_entries: std.ArrayList(json_csv.TranslationEntry) = .empty;
    defer all_entries.deinit(allocator);

    var table_count: usize = 0;
    for (archive.entries) |e| {
        if (!dbd.isTargetDbd(e.filename)) continue;
        var tbl = dbd.parse(allocator, e.data) catch |err| {
            std.debug.print("  SKIP {s}: {s}\n", .{ e.filename, @errorName(err) });
            continue;
        };
        defer tbl.deinit();

        table_count += 1;
        std.debug.print("  OK   {s}: {d} strings\n", .{ e.filename, tbl.strings.len });
        for (tbl.strings, 0..) |s, idx| {
            try all_entries.append(allocator, .{
                .file = e.filename,
                .index = idx,
                .off_pos = s.off_pos,
                .original = s.text,
                .translation = "",
            });
        }
    }

    const output = switch (fmt) {
        .json => try json_csv.serializeJson(allocator, all_entries.items),
        .csv => try json_csv.serializeCsv(allocator, all_entries.items),
    };
    defer allocator.free(output);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = output });
    std.debug.print("Exported {d} strings from {d} DBD tables -> {s} ({d} bytes)\n", .{
        all_entries.items.len,
        table_count,
        out_path,
        output.len,
    });
}

fn cmdDbdImportJson(allocator: std.mem.Allocator, io: std.Io, in_sdat: []const u8, in_json: []const u8, out_sdat: []const u8) !void {
    const sdat_bytes = try readFileAlloc(allocator, io, in_sdat);
    defer allocator.free(sdat_bytes);

    const json_bytes = try readFileAlloc(allocator, io, in_json);
    defer allocator.free(json_bytes);

    var archive = try pak.parse(allocator, sdat_bytes);
    defer archive.deinit();

    var parsed = try json_csv.parseJson(allocator, json_bytes);
    defer parsed.deinit();

    var by_file = std.StringHashMap(std.AutoHashMap(u32, []const u8)).init(allocator);
    defer {
        var it = by_file.valueIterator();
        while (it.next()) |m| m.deinit();
        by_file.deinit();
    }

    var translated_total: usize = 0;
    for (parsed.value) |tr| {
        if (tr.translation.len == 0) continue;
        translated_total += 1;
        const gop = try by_file.getOrPut(tr.file);
        if (!gop.found_existing) {
            gop.value_ptr.* = std.AutoHashMap(u32, []const u8).init(allocator);
        }
        try gop.value_ptr.put(tr.off_pos, tr.translation);
    }

    var out_entries = try allocator.alloc(pak.OutEntry, archive.entries.len);
    defer allocator.free(out_entries);

    var rebuilt_bufs: std.ArrayList([]u8) = .empty;
    defer {
        for (rebuilt_bufs.items) |b| allocator.free(b);
        rebuilt_bufs.deinit(allocator);
    }

    var files_modified: usize = 0;
    for (archive.entries, 0..) |e, i| {
        if (by_file.get(e.filename)) |map| {
            if (dbd.isTargetDbd(e.filename) and map.count() > 0) {
                var tbl = try dbd.parse(allocator, e.data);
                defer tbl.deinit();

                var new_texts = try allocator.alloc([]const u8, tbl.strings.len);
                defer allocator.free(new_texts);
                for (tbl.strings, 0..) |s, idx| {
                    new_texts[idx] = map.get(s.off_pos) orelse s.text;
                }

                const rebuilt = try dbd.rebuild(allocator, e.data, &tbl, new_texts);
                try rebuilt_bufs.append(allocator, rebuilt);
                out_entries[i] = .{ .filename = e.filename, .data = rebuilt };
                files_modified += 1;
                continue;
            }
        }
        out_entries[i] = .{ .filename = e.filename, .data = e.data };
    }

    const packed_bytes = try pak.build(allocator, out_entries);
    defer allocator.free(packed_bytes);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_sdat, .data = packed_bytes });
    std.debug.print("Imported {d} translated strings into {d} DBD tables -> {s} ({d} bytes)\n", .{
        translated_total,
        files_modified,
        out_sdat,
        packed_bytes.len,
    });
}

fn cmdTexDecode(allocator: std.mem.Allocator, io: std.Io, in_tex: []const u8, out_bmp: []const u8) !void {
    const data = try readFileAlloc(allocator, io, in_tex);
    defer allocator.free(data);

    var t = try tex.decode(allocator, data);
    defer t.deinit();

    const bmp = try tex.writeBmp(allocator, &t);
    defer allocator.free(bmp);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_bmp, .data = bmp });
    std.debug.print("Decoded {s} ({d}x{d}, compressed={}) -> {s} ({d} bytes)\n", .{
        in_tex,
        t.header.width,
        t.header.height,
        t.header.compressed,
        out_bmp,
        bmp.len,
    });
}

fn cmdTexEncode(allocator: std.mem.Allocator, io: std.Io, in_bmp: []const u8, out_tex: []const u8, orig_tex_path: ?[]const u8) !void {
    const bmp = try readFileAlloc(allocator, io, in_bmp);
    defer allocator.free(bmp);

    const orig_bytes: ?[]u8 = if (orig_tex_path) |p| try readFileAlloc(allocator, io, p) else null;
    defer if (orig_bytes) |b| allocator.free(b);

    const out = try tex.encodeFromBmp(allocator, bmp, orig_bytes);
    defer allocator.free(out);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_tex, .data = out });
    std.debug.print("Encoded {s} -> {s} ({d} bytes, preserved_meta={})\n", .{ in_bmp, out_tex, out.len, orig_bytes != null });
}

test "pak parse empty invalid" {
    try std.testing.expectError(error.InvalidPak, pak.parse(std.testing.allocator, "short"));
}

test "pak build and parse round-trip" {
    const alloc = std.testing.allocator;
    const entries = [_]pak.OutEntry{
        .{ .filename = "a.bin", .data = "hello" },
        .{ .filename = "b.bin", .data = "world!" },
    };
    const packed_bytes = try pak.build(alloc, &entries);
    defer alloc.free(packed_bytes);

    var archive = try pak.parse(alloc, packed_bytes);
    defer archive.deinit();

    try std.testing.expectEqual(@as(usize, 2), archive.entries.len);
    try std.testing.expectEqualStrings("a.bin", archive.entries[0].filename);
    try std.testing.expectEqualStrings("hello", archive.entries[0].data);
    try std.testing.expectEqualStrings("b.bin", archive.entries[1].filename);
    try std.testing.expectEqualStrings("world!", archive.entries[1].data);
}
