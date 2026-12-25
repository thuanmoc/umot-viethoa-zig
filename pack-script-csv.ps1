# Pack thoai chinh tu CSV: _work\ScriptEvent.csv -> Data\ENG\ScriptEvent.sdat
$ErrorActionPreference = "Stop"
$exe = if (Test-Path (Join-Path $PSScriptRoot "viethoa.exe")) { Join-Path $PSScriptRoot "viethoa.exe" } else { Join-Path $PSScriptRoot "zig-out\bin\viethoa.exe" }
$target = "Data\ENG\ScriptEvent.sdat"
$bak = "$target.bak"
if (-not (Test-Path $bak)) { Copy-Item $target $bak; Write-Host "BACKUP $bak" }
& $exe import-csv $bak "_work\ScriptEvent.csv" $target
