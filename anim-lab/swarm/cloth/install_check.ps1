# Back up the saves and the installed mod, install anim-lab\mod\um_player3d, start IV3 once to see that the renderer
# and its shaders load, then close the game this script started. Run in a real terminal, with the game closed.
$ErrorActionPreference = "Stop"
$lab = Split-Path (Split-Path $PSScriptRoot)
$save = Join-Path $env:APPDATA "intravenous3_borderline"
$out = Join-Path $lab "out\ingame"
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process intravenous3_borderline -ErrorAction SilentlyContinue) { throw "IV3 is running; nothing was done." }

$stamp = Get-Date -Format "yyyyMMdd_HHmmss"
Copy-Item (Join-Path $save "savegames") (Join-Path $out "savebackup_$stamp") -Recurse
$iv3 = ((Get-Content (Join-Path $save "umbase\manifest.txt")) -match "^iv3dir=") -replace "^iv3dir=", ""
$installed = Join-Path $iv3 "mods\um_player3d"
if (Test-Path $installed) { Copy-Item $installed (Join-Path $out "modbackup_$stamp") -Recurse }
Write-Host "Backups: $out\savebackup_$stamp and modbackup_$stamp"
function Get-SaveHashes { Get-ChildItem (Join-Path $save "savegames") -Recurse -File | ForEach-Object { "$($_.FullName) $((Get-FileHash $_.FullName).Hash)" } }
$before = @(Get-SaveHashes)

& (Join-Path (Split-Path $lab) "iv3-modbase\install-mod.ps1") (Join-Path $lab "mod\um_player3d")
$log = Join-Path $save "um_log.txt"
foreach ($f in "um_log.txt", "um3d_idle.png", "um3d_tpose.png") { Remove-Item (Join-Path $save $f) -ErrorAction SilentlyContinue }
New-Item -ItemType File -Force (Join-Path $save "um3d_selftest") | Out-Null
try {
	Start-Process "steam://rungameid/4890770"
	$end = (Get-Date).AddSeconds(150)
	while ((Get-Date) -lt $end) {
		Start-Sleep -Seconds 3
		if ((Test-Path $log) -and (Select-String -Path $log -Pattern "mods: ok" -Quiet)) { break }
	}
	Start-Sleep -Seconds 8
} finally {
	Remove-Item (Join-Path $save "um3d_selftest") -ErrorAction SilentlyContinue
	Get-Process intravenous3_borderline -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "closing the IV3 this started, process $($_.Id)"; Stop-Process -Id $_.Id }
}
if (Test-Path $log) { Copy-Item $log (Join-Path $out "um_log.txt") -Force; Get-Content $log } else { Write-Host "NO LOG WRITTEN" }
if (Test-Path (Join-Path $save "um3d_idle.png")) { Copy-Item (Join-Path $save "um3d_idle.png") $out -Force; Write-Host "self-test picture written" }
$after = @(Get-SaveHashes)
if (Compare-Object $before $after) { Write-Host "SAVES CHANGED" } else { Write-Host "saves unchanged" }
$diff = Get-ChildItem (Join-Path $lab "mod\um_player3d") -Recurse -File | Where-Object {
	$to = Join-Path $installed $_.FullName.Substring((Join-Path $lab "mod\um_player3d").Length + 1)
	-not (Test-Path $to) -or (Get-FileHash $to).Hash -ne (Get-FileHash $_.FullName).Hash }
Write-Host "installed files differing from mod\: $(@($diff).Count)"
Write-Host "CHECK DONE"
