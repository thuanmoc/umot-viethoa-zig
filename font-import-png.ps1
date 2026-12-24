# Nhap nguoc _work\Font.png da sua tay -> Data\Font.fnt (giu nguyen 100% bang UV, UTF-8 va alpha)
param(
    [string]$InPng = "_work\Font.png",
    [string]$FntPath = "Data\Font.fnt"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
$exe = if (Test-Path (Join-Path $PSScriptRoot "viethoa.exe")) { Join-Path $PSScriptRoot "viethoa.exe" } else { Join-Path $PSScriptRoot "zig-out\bin\viethoa.exe" }
$tmpBmp = "_work\_tmp_font_in.bmp"

$img = New-Object System.Drawing.Bitmap((Resolve-Path $InPng).Path)
$w = $img.Width
$h = $img.Height
$rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
$lock = $img.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$pixSize = $w * $h * 4
$bmpBytes = New-Object byte[] (54 + $pixSize)
$bmpBytes[0] = 0x42; $bmpBytes[1] = 0x4D
[BitConverter]::GetBytes([uint32](54 + $pixSize)).CopyTo($bmpBytes, 2)
[BitConverter]::GetBytes([uint32]54).CopyTo($bmpBytes, 10)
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
& $exe font-import-bmp $FntPath $tmpBmp $FntPath
Remove-Item $tmpBmp -Force

Write-Host "Da nhap nguoc $InPng -> $FntPath"
