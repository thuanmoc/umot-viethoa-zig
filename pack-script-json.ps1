# Pack thoai chinh tu JSON: _work\ScriptEvent.json -> Data\ENG\ScriptEvent.sdat
$ErrorActionPreference = "Stop"
$exe = if (Test-Path (Join-Path $PSScriptRoot "viethoa.exe")) { Join-Path $PSScriptRoot "viethoa.exe" } else { Join-Path $PSScriptRoot "zig-out\bin\viethoa.exe" }
$target = "Data\ENG\ScriptEvent.sdat"
$bak = "$target.bak"
if (-not (Test-Path $bak)) { Copy-Item $target $bak; Write-Host "BACKUP $bak" }
& $exe import-json $bak "_work\ScriptEvent.json" $target
