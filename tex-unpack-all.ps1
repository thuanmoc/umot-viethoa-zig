# Giai nen toan bo Data\ENG\Texture\*.tex -> _work\textures\*.png (giu 100% kenh alpha)
param(
    [string]$SrcDir = "Data\ENG\Texture",
    [string]$OutDir = "_work\textures"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing

$exe = if (Test-Path (Join-Path $PSScriptRoot "viethoa.exe")) { Join-Path $PSScriptRoot "viethoa.exe" } else { Join-Path $PSScriptRoot "zig-out\bin\viethoa.exe" }
$tmpBmp = "_work\_tmp_unpack.bmp"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$files = Get-ChildItem -Path $SrcDir -Filter "*.tex" | Sort-Object Name
Write-Host "Tim thay $($files.Count) file .tex trong $SrcDir"

foreach ($f in $files) {
    $src = if (Test-Path "$($f.FullName).bak") { "$($f.FullName).bak" } else { $f.FullName }
    $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
    $outPng = Join-Path (Resolve-Path $OutDir).Path "$base.png"

    & $exe tex-decode $src $tmpBmp | Out-Null

    # Doc raw BGRA top-down 32-bit tu BMP (giu 100% alpha)
    $bmpBytes = [System.IO.File]::ReadAllBytes($tmpBmp)
    $w = [BitConverter]::ToInt32($bmpBytes, 18)
    $hRaw = [BitConverter]::ToInt32($bmpBytes, 22)
    $h = [Math]::Abs($hRaw)
    $pixOff = [BitConverter]::ToUInt32($bmpBytes, 10)

    $png = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $lock = $png.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    [System.Runtime.InteropServices.Marshal]::Copy($bmpBytes, [int]$pixOff, $lock.Scan0, $w * $h * 4)
    $png.UnlockBits($lock)
    $png.Save($outPng, [System.Drawing.Imaging.ImageFormat]::Png)
    $png.Dispose()

    Write-Host ("  OK  {0,-28} ({1}x{2}) -> {3}.png" -f $f.Name, $w, $h, $base)
}

if (Test-Path $tmpBmp) { Remove-Item $tmpBmp -Force }
Write-Host "Hoan tat! Tat ca anh nam trong: $OutDir"
