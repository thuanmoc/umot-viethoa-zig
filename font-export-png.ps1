# Xuat atlas Font.fnt -> _work\Font.png (32-bit lossless alpha de tu sua tay bang Photoshop/GIMP/Aseprite)
param(
    [string]$InFnt = "Data\Font.fnt",
    [string]$OutPng = "_work\Font.png"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
$exe = if (Test-Path (Join-Path $PSScriptRoot "viethoa.exe")) { Join-Path $PSScriptRoot "viethoa.exe" } else { Join-Path $PSScriptRoot "zig-out\bin\viethoa.exe" }
$tmpBmp = "_work\_tmp_font.bmp"

New-Item -ItemType Directory -Force -Path (Split-Path $OutPng -Parent) | Out-Null
& $exe font-export-bmp $InFnt $tmpBmp

$bmpBytes = [System.IO.File]::ReadAllBytes($tmpBmp)
$w = [BitConverter]::ToInt32($bmpBytes, 18)
$h = [Math]::Abs([BitConverter]::ToInt32($bmpBytes, 22))
$pixOff = [BitConverter]::ToUInt32($bmpBytes, 10)

$png = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
$lock = $png.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
[System.Runtime.InteropServices.Marshal]::Copy($bmpBytes, [int]$pixOff, $lock.Scan0, $w * $h * 4)
$png.UnlockBits($lock)
$png.Save((Join-Path (Resolve-Path (Split-Path $OutPng -Parent)).Path (Split-Path $OutPng -Leaf)), [System.Drawing.Imaging.ImageFormat]::Png)
$png.Dispose()
Remove-Item $tmpBmp -Force

Write-Host "Da xuat atlas font -> $OutPng (${w}x${h}, luoi o 32x32 px, 100% lossless alpha)"
