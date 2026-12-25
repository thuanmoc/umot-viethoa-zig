# Dong goi tat ca file PNG trong _work\textures_vi\*.png -> Data\ENG\Texture\*.tex
# Tu dong backup .tex.bak lan dau, giu 100% kenh alpha (LockBits) va section Parts goc!
param(
    [string]$InPngDir = "_work\textures_vi",
    [string]$TexDir = "Data\ENG\Texture"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing

if (-not (Test-Path $InPngDir)) {
    New-Item -ItemType Directory -Force -Path $InPngDir | Out-Null
    Write-Host "Da tao thu muc: $InPngDir"
    Write-Host "Hay copy cac file PNG ban da sua vao $InPngDir roi chay lai lenh nay!"
    exit 0
}

$exe = if (Test-Path (Join-Path $PSScriptRoot "viethoa.exe")) { Join-Path $PSScriptRoot "viethoa.exe" } else { Join-Path $PSScriptRoot "zig-out\bin\viethoa.exe" }
$tmpBmp = "_work\_tmp_pack.bmp"
$pngs = Get-ChildItem -Path $InPngDir -Filter "*.png" | Sort-Object Name

if ($pngs.Count -eq 0) {
    Write-Host "Chua co file PNG nao trong $InPngDir"
    exit 0
}

foreach ($p in $pngs) {
    $base = [System.IO.Path]::GetFileNameWithoutExtension($p.Name)
    $targetTex = Join-Path $TexDir "$base.tex"
    $bakTex = "$targetTex.bak"

    if (-not (Test-Path $targetTex) -and -not (Test-Path $bakTex)) {
        Write-Host "  SKIP $($p.Name) (khong tim thay $targetTex)"
        continue
    }

    # Backup goc 1 lan duy nhat
    if (-not (Test-Path $bakTex)) {
        Copy-Item $targetTex $bakTex
        Write-Host "  BACKUP $bakTex"
    }

    # Doc PNG qua LockBits -> ghi raw top-down 32bpp BMP (100% lossless alpha!)
    $img = New-Object System.Drawing.Bitmap($p.FullName)
    $w = $img.Width
    $h = $img.Height
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $lock = $img.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $pixSize = $w * $h * 4
    $bmpBytes = New-Object byte[] (54 + $pixSize)

    # BITMAPFILEHEADER (14 bytes)
    $bmpBytes[0] = 0x42; $bmpBytes[1] = 0x4D # "BM"
    [BitConverter]::GetBytes([uint32](54 + $pixSize)).CopyTo($bmpBytes, 2)
    [BitConverter]::GetBytes([uint32]54).CopyTo($bmpBytes, 10)
    # BITMAPINFOHEADER (40 bytes, top-down negative height)
    [BitConverter]::GetBytes([uint32]40).CopyTo($bmpBytes, 14)
    [BitConverter]::GetBytes([int32]$w).CopyTo($bmpBytes, 18)
    [BitConverter]::GetBytes([int32](-$h)).CopyTo($bmpBytes, 22)
    [BitConverter]::GetBytes([uint16]1).CopyTo($bmpBytes, 26)
    [BitConverter]::GetBytes([uint16]32).CopyTo($bmpBytes, 28)
    [BitConverter]::GetBytes([uint32]$pixSize).CopyTo($bmpBytes, 34)

    [System.Runtime.InteropServices.Marshal]::Copy($lock.Scan0, $bmpBytes, 54, $pixSize)
    $img.UnlockBits($lock)
    $img.Dispose()

    [System.IO.File]::WriteAllBytes($tmpBmp, $bmpBytes)
    & $exe tex-encode $tmpBmp $targetTex $bakTex
}

if (Test-Path $tmpBmp) { Remove-Item $tmpBmp -Force }
Write-Host "Hoan tat dong goi $($pngs.Count) anh!"
