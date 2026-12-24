# Utawarerumono: Mask of Truth [Steam v1] — Bộ Công Cụ Việt Hóa (Zig)

Bộ công cụ Việt hóa mã nguồn mở viết bằng **Zig** (không cần thư viện ngoài) dành cho **Utawarerumono: Mask of Truth [Steam v1]** (AppID: `1151440`, 32-bit x86).

## Tính năng chính

- **`dinput8.dll` (`x86-windows` Proxy DLL)**: Patch và hook trực tiếp trong RAM khi game chạy (**không sửa file `.exe` gốc**):
  - Ép game đọc font từ `Data\Font.fnt` (dùng kèm file `Font.fnt` do người dùng tự nhúng 134 ký tự tiếng Việt bằng lệnh `font-patch-vn`).
  - **Proportional Kerning thực thụ**: Đọc bảng độ rộng từng ký tự từ `viethoa_widths.bin` (dựa trên `ESI`), giúp chữ `Segoe UI` hiển thị đều, tự nhiên như game chính thức.
  - **Line Spacing Hook**: Chỉnh độ giãn dòng qua `viethoa.ini` không cần build lại DLL.
  - Ghi log chi tiết ra `viethoa_hook.log`.
- **`viethoa.exe` (CLI tool)**:
  - **EXE patcher/unpatcher tĩnh** (tùy chọn, có tự backup `.bak`).
  - **Steam `.sdat` (PAK)**: `sdat-info`, `sdat-unpack`, `sdat-repack` (game bản Steam không mã hóa `.sdat`).
  - **Hội thoại `STSC` (`ScriptEvent.sdat`)**: export/import **JSON** & **CSV (RFC-4180, UTF-8 BOM)**.
  - **Dữ liệu hệ thống `DBD` (`DataBase.sdat`)**: export/import **12 bảng** (`DictionaryData`, `ActiveSkillData`, `PassiveSkillData`, `ReactionSkillData`, `ChainData`, `CoopAttackData`, `ItemData`, `MusicData`, `StageData`, `StageExData`, `StateData`, `EventMemoirsData`) sang JSON & CSV.
  - **Font tiếng Việt (`Data\Font.fnt`)**: Tự tạo trên máy người dùng — mở rộng atlas BGRA 32-bit, đồng bộ cả ASCII (`0x21..0x7E`) + 134 ký tự tiếng Việt có dấu bằng **Win32 GDI** (`GetGlyphOutlineW`), xuất kèm `viethoa_widths.bin`.
  - **Ảnh UI (`.tex` LZ77/LZSS)**: Giải nén/đóng gói lossless 32-bit alpha, **tự giữ nguyên section `Parts       `** (tránh lỗi màn hình đen và hộp trắng).

---

## Yêu cầu

- **Windows** (10/11)
- **Zig `0.17.1`** (`winget install --id zig.zig`)
- PowerShell 5.1+ / 7+ (để chạy các script `.ps1` tiện ích)

## Cài đặt & Build

```powershell
git clone https://github.com/thuanmoc/umot-viethoa-zig.git
cd umot-viethoa-zig
zig build
zig build test
```

Thành phẩm trong `zig-out\bin\`:
- `viethoa.exe` — CLI tool
- `dinput8.dll` — Proxy DLL (`x86-windows`)

---

## Cài đặt Hook Runtime (`dinput8.dll`)

Copy các file sau vào thư mục gốc chứa `Utawarerumono Mask of Truth.exe`:
1. `zig-out\bin\dinput8.dll`
2. `prebuilt\viethoa.ini`
3. `prebuilt\viethoa_widths.bin` *(hoặc file tạo mới từ lệnh `font-patch-vn`)*
4. `prebuilt\Font.fnt` → copy đè vào `<GAME>\Data\Font.fnt` *(nhớ backup `Font.fnt.bak` trước)*

### Mẫu `viethoa.ini`

```ini
# Ép game dùng Data\Font.fnt (bắt buộc cho tiếng Việt có dấu)
always_use_fnt=1

# Ép vẽ half-width cho chữ Latin / tiếng Việt
always_half_width=1

# 1 = Bật độ rộng từng ký tự (proportional kerning) từ viethoa_widths.bin (khuyên dùng cho Segoe UI)
# 0 = Dùng khoảng cách cố định char_scale (cho font monospace như Consolas)
proportional=1

# Khoảng cách ngang cố định khi proportional=0 (hoặc fallback)
char_scale=0.50

# Tỉ lệ giãn dòng dọc (gốc: 1.00)
line_scale=0.85
```

### Offset đã xác minh trên Steam v1 (`ImageBase = 0x00400000`, `.text VA - Raw = +0xC00`)

| Hook | File Offset | RVA | Ghi chú |
|---|---|---|---|
| `always_use_fnt` | `0xD73BD` | `0xD7FBD` | `0x74` → `0xEB` |
| `char_scale / proportional` | `0xD7FB2` | `0xD8BB2` | Trampoline 8 byte (`ESI` = UTF-8 key đảo byte) |
| `line_scale` | `0xD74AC` | `0xD80AC` | Trampoline 6 byte (`movss [esp+0x24], xmm0`) |

---

## Quy trình Việt hóa từng phần

> Các lệnh bên dưới thay `<GAME>` bằng đường dẫn thư mục game của bạn (ví dụ: `"D:\Games\Utawarerumono Mask of Truth"`). Luôn **backup file gốc `.bak`** trước khi ghi đè.

### 1. Tạo Font tiếng Việt & bảng độ rộng

```powershell
# Khuyên dùng: Segoe UI 25px Semibold (Proportional Kerning)
.\zig-out\bin\viethoa.exe font-patch-vn "<GAME>\Data\Font.fnt.bak" "<GAME>\Data\Font.fnt" "Segoe UI" 25 1 600 1 "<GAME>\viethoa_widths.bin"

# Hoặc thử font Monospace (Consolas 22px Regular) — nhớ đổi proportional=0 trong viethoa.ini
.\zig-out\bin\viethoa.exe font-patch-vn "<GAME>\Data\Font.fnt.bak" "<GAME>\Data\Font.fnt" "Consolas" 22 1 400 0
```

### 2. Xuất dữ liệu text ra JSON / CSV để dịch

```powershell
# Thoại chính (63,559 chuỗi từ 693 script STSC)
.\zig-out\bin\viethoa.exe export-json "<GAME>\Data\ENG\ScriptEvent.sdat" "_work\ScriptEvent.json"
.\zig-out\bin\viethoa.exe json-to-csv "_work\ScriptEvent.json" "_work\ScriptEvent.csv"

# Dữ liệu hệ thống (6,330 chuỗi từ 12 bảng DBD)
.\zig-out\bin\viethoa.exe dbd-export-json "<GAME>\Data\ENG\DataBase.sdat" "_work\DataBase.json"
.\zig-out\bin\viethoa.exe json-to-csv "_work\DataBase.json" "_work\DataBase.csv"
```

### 3. Đóng gói lại vào game (tách riêng từng phần & JSON/CSV)

```powershell
# Thoại chính (chọn JSON hoặc CSV)
.\zig-out\bin\viethoa.exe import-json "<GAME>\Data\ENG\ScriptEvent.sdat.bak" "_work\ScriptEvent.json" "<GAME>\Data\ENG\ScriptEvent.sdat"
.\zig-out\bin\viethoa.exe import-csv  "<GAME>\Data\ENG\ScriptEvent.sdat.bak" "_work\ScriptEvent.csv"  "<GAME>\Data\ENG\ScriptEvent.sdat"

# Dữ liệu hệ thống (chọn JSON hoặc CSV)
.\zig-out\bin\viethoa.exe dbd-import-json "<GAME>\Data\ENG\DataBase.sdat.bak" "_work\DataBase.json" "<GAME>\Data\ENG\DataBase.sdat"
.\zig-out\bin\viethoa.exe dbd-import-csv  "<GAME>\Data\ENG\DataBase.sdat.bak" "_work\DataBase.csv"  "<GAME>\Data\ENG\DataBase.sdat"
```

### 4. Việt hóa ảnh UI (`Data\ENG\Texture\*.tex`)

```powershell
# Giải nén ra BMP 32-bit (top-down, giữ nguyên kênh alpha)
.\zig-out\bin\viethoa.exe tex-decode "<GAME>\Data\ENG\Texture\title.tex.bak" "_work\title.bmp"

# Đóng gói lại (LUÔN truyền file gốc làm tham số thứ 3 để giữ section Parts!)
.\zig-out\bin\viethoa.exe tex-encode "_work\title_vi.bmp" "<GAME>\Data\ENG\Texture\title.tex" "<GAME>\Data\ENG\Texture\title.tex.bak"
```

> Trong repo có sẵn các script `.ps1` tiện ích (`pack-script-json.ps1`, `pack-script-csv.ps1`, `pack-database-json.ps1`, `pack-database-csv.ps1`, `tex-unpack-all.ps1`, `tex-pack-all.ps1`) để chạy nhanh với cấu trúc thư mục `_work\`.

---

## Tham khảo đầy đủ lệnh `viethoa.exe`

```text
viethoa status          <game.exe>
viethoa patch           <game.exe>
viethoa unpatch         <game.exe>
viethoa sdat-info       <file.sdat>
viethoa sdat-unpack     <file.sdat> <out_dir>
viethoa sdat-repack     <orig.sdat> <in_dir> <out.sdat>
viethoa export-json     <file.sdat> <out.json>
viethoa export-csv      <file.sdat> <out.csv>
viethoa json-to-csv     <in.json>   <out.csv>
viethoa import-json     <in.sdat>   <in.json> <out.sdat>
viethoa import-csv      <in.sdat>   <in.csv>  <out.sdat>
viethoa dbd-export-json <db.sdat>   <out.json>
viethoa dbd-export-csv  <db.sdat>   <out.csv>
viethoa dbd-import-json <in.sdat>   <in.json> <out.sdat>
viethoa dbd-import-csv  <in.sdat>   <in.csv>  <out.sdat>
viethoa font-info       <Font.fnt>
viethoa font-patch-vn   <in.fnt>    <out.fnt> [font_name] [px] [unify:0|1] [weight] [left:0|1] [widths.bin]
viethoa tex-decode      <in.tex>    <out.bmp>
viethoa tex-encode      <in.bmp>    <out.tex> [orig.tex]
```

## Tham khảo & Credit

- [marcussacana/AquaPlusEditor](https://github.com/marcussacana/AquaPlusEditor) — tài liệu định dạng `PAK`, `CSTS`, `DBD`, `FNT`, `TEX` và offset patch gốc `always_use_fnt` / `always_half_width`.
