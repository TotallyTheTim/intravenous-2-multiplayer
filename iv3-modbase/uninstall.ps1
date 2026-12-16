# Removes everything install.bat / install-mod.bat added: the folder link, the loader and the mods it installed.
# Your saves and Intravenous 3 itself are not touched.
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")
Assert-GameClosed

$cfg = Read-Manifest
$mods = Get-ManifestMods $cfg
$problems = 0
function Try-Step($what, [scriptblock]$do) {
	try { & $do } catch { Write-Host "  could not $($what): $($_.Exception.Message)" -ForegroundColor Yellow; $script:problems++ }
}

Write-Host "Removing the IV3 mod base from Intravenous 3: Borderline"
$link = Join-Path $Port "iv3game"
if (Test-Path $link) { Try-Step "remove link $link" { [System.IO.Directory]::Delete($link); Write-Host "Removed link $link" } }  # the link only
foreach ($m in $mods) {
	Try-Step "remove mod $m" { Remove-OwnFolder (Join-Path (Join-Path $Save "mods") $m) }
	if ($cfg["iv3dir"]) {
		$p = Join-Path (Join-Path $cfg["iv3dir"] "mods") $m
		if (Test-Path $p) { Try-Step "remove $p (run uninstall.bat as administrator for that one)" { Remove-OwnFolder $p; Write-Host "Removed $p" } }
	}
}
$loader = Join-Path $Save "main.lua"
if (Test-Path $loader) {
	$cur = Get-Content $loader -Raw
	if ($cur.Contains($LOADER_MARKER) -or $cur.Contains($OLD_LOADER_MARKER)) {
		Try-Step "remove the loader" { Remove-Item $loader; Write-Host "Removed $loader" }
	}
}
foreach ($f in "iv3_orig_main.lua", "um_log.txt", "um_cmd.lua", "um_cmd_out.txt", "um_bridge.on") {
	$p = Join-Path $Save $f
	if (Test-Path $p) { Try-Step "remove $p" { Remove-Item $p } }
}
$modsDir = Join-Path $Save "mods"
if ((Test-Path $modsDir) -and -not (Get-ChildItem $modsDir -Force)) { Try-Step "remove $modsDir" { Remove-Item $modsDir } }
if ($problems -eq 0) {
	if (Test-Path $Manifest) { Remove-Item $Manifest }
	if ((Test-Path $Port) -and -not (Get-ChildItem $Port -Force)) { Remove-Item $Port }
	Write-Host "Done. Intravenous 3 runs unmodded again." -ForegroundColor Green
} else {
	Write-Host "Done with $problems problem(s) above; run uninstall.bat again (as administrator if a game folder was involved)." -ForegroundColor Yellow
}
