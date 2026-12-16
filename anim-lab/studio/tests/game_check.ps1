# Start IV3 once, let the installed mod load (renderer, shaders, self-test sheet, outfit capture), then close the game
# this script started. Called by ship.py; run it from a real terminal (%APPDATA% writes from tool shells are virtualised).
#   -Out      folder that gets um_log.txt and the um3d_* pictures
#   -Capture  folder with um3d_capture.lua and any files it names (optional)
param([Parameter(Mandatory = $true)][string]$Out, [string]$Capture = "")
$ErrorActionPreference = "Stop"
$save = Join-Path $env:APPDATA "intravenous3_borderline"
$log = Join-Path $save "um_log.txt"
if (Get-Process intravenous3_borderline -ErrorAction SilentlyContinue) { throw "IV3 is running; nothing was launched." }
New-Item -ItemType Directory -Force $Out | Out-Null
function Get-SaveHashes { Get-ChildItem (Join-Path $save "savegames") -Recurse -File | ForEach-Object { "$($_.FullName) $((Get-FileHash $_.FullName).Hash)" } }
$before = @(Get-SaveHashes)

# only files this check makes: the markers, the log and um3d_* pictures
Remove-Item $log -ErrorAction SilentlyContinue
Get-ChildItem $save -Filter "um3d_*" -File -ErrorAction SilentlyContinue | Remove-Item -Force
$sent = @()
if ($Capture) {
	foreach ($f in Get-ChildItem $Capture -File -Filter "um3d_*") {      # nothing else of the save folder is ever replaced
		$to = Join-Path $save $f.Name
		Copy-Item $f.FullName $to
		$sent += $to
	}
}
New-Item -ItemType File -Force (Join-Path $save "um3d_selftest") | Out-Null
$started = @()
try {
	Start-Process "steam://rungameid/4890770"
	$end = (Get-Date).AddSeconds(150)
	while ((Get-Date) -lt $end) {
		Start-Sleep -Seconds 2
		if (-not $started) { $started = @(Get-Process intravenous3_borderline -ErrorAction SilentlyContinue | ForEach-Object Id) }
		if ((Test-Path $log) -and (Select-String -Path $log -Pattern "mods: ok" -Quiet)) { break }
	}
	Start-Sleep -Seconds 8
} finally {
	foreach ($id in $started) {
		if (Get-Process -Id $id -ErrorAction SilentlyContinue) { Write-Host "closing the IV3 this started, process $id"; Stop-Process -Id $id }
	}
	Remove-Item (Join-Path $save "um3d_selftest"), (Join-Path $save "um3d_capture.lua") -ErrorAction SilentlyContinue
	if (Test-Path $log) { Copy-Item $log (Join-Path $Out "um_log.txt") -Force }
	Get-ChildItem $save -Filter "um3d_*" -File -ErrorAction SilentlyContinue | Where-Object { $sent -notcontains $_.FullName } | Copy-Item -Destination $Out -Force
	foreach ($f in $sent) { Remove-Item $f -ErrorAction SilentlyContinue }
}
$after = @(Get-SaveHashes)
if (Compare-Object $before $after) { Write-Host "SAVES CHANGED" } else { Write-Host "saves unchanged" }
if (-not $started) { throw "The game never started within 150 s. Look for a Steam dialog waiting for an answer." }
if (-not (Test-Path (Join-Path $Out "um_log.txt"))) { throw "The game wrote no um_log.txt." }
