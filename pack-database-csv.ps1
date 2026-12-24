# Pack he thong tu CSV: _work\DataBase.csv -> Data\ENG\DataBase.sdat
$ErrorActionPreference = "Stop"
$exe = if (Test-Path (Join-Path $PSScriptRoot "viethoa.exe")) { Join-Path $PSScriptRoot "viethoa.exe" } else { Join-Path $PSScriptRoot "zig-out\bin\viethoa.exe" }
$target = "Data\ENG\DataBase.sdat"
$bak = "$target.bak"
if (-not (Test-Path $bak)) { Copy-Item $target $bak; Write-Host "BACKUP $bak" }
& $exe dbd-import-csv $bak "_work\DataBase.csv" $target
