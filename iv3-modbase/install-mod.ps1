# Install or remove one mod. Needs install.bat to have run once.
#   install-mod.bat <folder>        folder = a mod folder (metadata + files\main.lua) or a .zip containing exactly one
#   install-mod.bat -Remove <name>  removes that mod from IV3's mods folder
param([Parameter(Position = 0)][string]$Path = "", [string]$Remove = "")
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

$cfg = Read-Manifest
if (-not $cfg["iv3dir"]) { throw "Run install.bat first." }
$iv3Dir = $cfg["iv3dir"]
Assert-GameClosed

if ($Remove) {
	if (-not (Test-ModName $Remove)) { throw "'$Remove' is not a valid mod name." }
	if (-not ((Get-ManifestMods $cfg) -contains $Remove)) { throw "'$Remove' wasn't installed by this tool (installed: $($cfg['mods']))." }
	Remove-OwnFolder (Join-Path (Join-Path $iv3Dir "mods") $Remove)
	$cfg["mods"] = (@(Get-ManifestMods $cfg) | Where-Object { $_ -ne $Remove }) -join ","
	Write-Manifest $cfg
	Write-Host "Removed mod $Remove." -ForegroundColor Green
	return
}

if (-not $Path) { throw "Give a mod folder or .zip: install-mod.bat <path>" }
$Path = (Resolve-Path $Path).Path
$tmp = $null
try {
	if ($Path -match '\.zip$') {
		# Extract into a fresh folder of our own; nothing from the zip is run.
		$tmp = Join-Path ([IO.Path]::GetTempPath()) ("ivmod_" + [guid]::NewGuid().ToString("N"))
		Expand-Archive -LiteralPath $Path -DestinationPath $tmp
		$cands = @(Get-ChildItem $tmp -Recurse -Filter metadata -File | ForEach-Object { $_.Directory })
		if ($cands.Count -ne 1) { throw "Expected exactly one mod (a folder with a metadata file) in the zip, found $($cands.Count)." }
		$Path = $cands[0].FullName
	}
	$name = Add-Mod $Path $iv3Dir
	Write-Host "Installed mod $name into $iv3Dir\mods." -ForegroundColor Green
	Write-Host "Start IV3; $Save\um_log.txt lists it under 'mods:'."
} finally {
	if ($tmp -and (Test-Path $tmp)) { Remove-Item $tmp -Recurse -Force }
}
