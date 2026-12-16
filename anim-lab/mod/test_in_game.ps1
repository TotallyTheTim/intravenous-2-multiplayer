# Install um_player3d, start IV3 with the renderer's self-test on, and copy what it wrote into anim-lab\out\ingame.
# Run it in your own terminal (not a sandboxed shell), with the game closed.
$ErrorActionPreference = "Stop"
$lab = Split-Path $PSScriptRoot
$save = Join-Path $env:APPDATA "intravenous3_borderline"
$out = Join-Path $lab "out\ingame"
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process intravenous3_borderline -ErrorAction SilentlyContinue) { throw "IV3 is running; close it first." }
& (Join-Path (Split-Path $lab) "iv3-modbase\install-mod.ps1") (Join-Path $PSScriptRoot "um_player3d")
New-Item -ItemType File -Force (Join-Path $save "um3d_selftest") | Out-Null
foreach ($f in "um_log.txt", "um3d_idle.png", "um3d_tpose.png") { Remove-Item (Join-Path $save $f) -ErrorAction SilentlyContinue }
Start-Process "steam://rungameid/4890770"
$log = Join-Path $save "um_log.txt"
$end = (Get-Date).AddSeconds(150)
while ((Get-Date) -lt $end) {
	Start-Sleep -Seconds 3
	if ((Test-Path $log) -and (Select-String -Path $log -Pattern "mods: ok" -Quiet)) { break }
}
Start-Sleep -Seconds 3
if (Test-Path $log) { Copy-Item $log $out -Force; Get-Content $log }
foreach ($f in "um3d_idle.png", "um3d_tpose.png") { if (Test-Path (Join-Path $save $f)) { Copy-Item (Join-Path $save $f) $out -Force } }
Get-Process intravenous3_borderline -ErrorAction SilentlyContinue | ForEach-Object { "IV3 is running, process id $($_.Id)" }
Write-Host "TEST DONE"
