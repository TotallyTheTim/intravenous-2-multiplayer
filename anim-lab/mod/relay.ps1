# Test session for um_player3d: back up the saves, install the mod, start IV3 with the mod base's test bridge on,
# and pass commands and results between anim-lab\out\ingame and the game's save folder.
# Run it in your own terminal (not a sandboxed shell), with the game closed. Create out\ingame\stop to end it:
# the bridge is switched off again, and a game still running keeps running.
$ErrorActionPreference = "Stop"
$lab = Split-Path $PSScriptRoot
$save = Join-Path $env:APPDATA "intravenous3_borderline"
$out = Join-Path $lab "out\ingame"
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process intravenous3_borderline -ErrorAction SilentlyContinue) { throw "IV3 is running; close it first." }

$backup = Join-Path $out ("savebackup_" + (Get-Date -Format "yyyyMMdd_HHmmss"))
Copy-Item (Join-Path $save "savegames") $backup -Recurse
Write-Host "Saves backed up to $backup"

& (Join-Path (Split-Path $lab) "iv3-modbase\install-mod.ps1") (Join-Path $PSScriptRoot "um_player3d")
foreach ($f in "um_log.txt", "um_cmd.lua", "um_cmd_out.txt") { Remove-Item (Join-Path $save $f) -ErrorAction SilentlyContinue }
foreach ($f in "stop", "cmd.lua", "cmd_out.txt", "um_log.txt") { Remove-Item (Join-Path $out $f) -ErrorAction SilentlyContinue }
New-Item -ItemType File -Force (Join-Path $save "um_bridge.on") | Out-Null
try {
	Start-Process "steam://rungameid/4890770"
	$seen = @{}
	$end = (Get-Date).AddMinutes(45)
	while (-not (Test-Path (Join-Path $out "stop")) -and (Get-Date) -lt $end) {
		Start-Sleep -Milliseconds 700
		try {
			$cmd = Join-Path $out "cmd.lua"
			if ((Test-Path $cmd) -and -not (Test-Path (Join-Path $save "um_cmd.lua"))) { Move-Item $cmd (Join-Path $save "um_cmd.lua") }
			foreach ($f in Get-ChildItem $save -File | Where-Object { $_.Name -eq "um_log.txt" -or $_.Name -eq "um_cmd_out.txt" -or $_.Name -like "um3d_*.png" }) {
				if ($seen[$f.Name] -ne $f.LastWriteTime.Ticks) {
					$to = $f.Name; if ($to -eq "um_cmd_out.txt") { $to = "cmd_out.txt" }
					Copy-Item $f.FullName (Join-Path $out $to) -Force
					$seen[$f.Name] = $f.LastWriteTime.Ticks
				}
			}
		} catch { Write-Host "retrying: $($_.Exception.Message)" }
	}
} finally {
	Remove-Item (Join-Path $save "um_bridge.on"), (Join-Path $save "um_cmd.lua"), (Join-Path $save "um3d_selftest") -ErrorAction SilentlyContinue
	Write-Host "RELAY DONE, bridge off"
}
