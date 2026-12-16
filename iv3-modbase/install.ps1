# IV3 mod base - installer. Run via install.bat. Copies nothing of the game: IV3 is reached through a folder link, and the
# only game file written is a fallback copy of IV3's own main.lua (taken from your IV3). The loader and the link go into
# IV3's save folder (%APPDATA%\intravenous3_borderline); any mods in .\mods go into IV3's own mods folder.
param([string]$IV3Dir = "")
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

$here = $PSScriptRoot
if (-not (Test-Path (Join-Path $here "loader\main.lua"))) {
	throw "Extract the whole zip to a folder first (right-click the zip > Extract All), then run install.bat from there."
}
Write-Host "Installing the IV3 mod base for Intravenous 3: Borderline"
if (-not $IV3Dir) { $IV3Dir = Find-IV3 }
Assert-GameClosed
$iv3Exe = Join-Path $IV3Dir "intravenous3_borderline.exe"
$loaderDst = Join-Path $Save "main.lua"
if (Test-Path $loaderDst) {
	$cur = Get-Content $loaderDst -Raw
	if (-not ($cur.Contains($LOADER_MARKER) -or $cur.Contains($OLD_LOADER_MARKER))) {
		throw "$loaderDst already exists and isn't this loader (another IV3 mod loader?). Remove it first."
	}
}

$created = New-Object System.Collections.ArrayList  # this run's new links/files, undone if a step fails
try {
	New-Item -ItemType Directory -Force -Path $Port | Out-Null
	$link = Join-Path $Port "iv3game"
	$was = $null
	if (Test-Path $link) {
		$was = @((Get-Item $link -Force).Target)[0]
		[System.IO.Directory]::Delete($link)  # the old link only; Delete without recurse never touches a game
	}
	New-Item -ItemType Junction -Path $link -Target $IV3Dir | Out-Null
	[void]$created.Add(@("link", $link, $was))

	Write-Host ("Reading IV3's main.lua from Intravenous 3 {0} in {1}" -f (Get-GameVersion $iv3Exe), $IV3Dir)
	[System.IO.File]::WriteAllBytes((Join-Path $Save "iv3_orig_main.lua"), (Read-GameFile $iv3Exe "main.lua"))
	if (-not (Test-Path $loaderDst)) { [void]$created.Add(@("file", $loaderDst)) }
	Copy-Item (Join-Path $here "loader\main.lua") $loaderDst -Force

	$cfg = Read-Manifest
	$cfg["iv3dir"] = $IV3Dir
	$verFile = Join-Path $here "VERSION.txt"
	$cfg["version"] = if (Test-Path $verFile) { (Get-Content $verFile -TotalCount 1).Trim() } else { "?" }
	Write-Manifest $cfg

	$modsSrc = Join-Path $here "mods"
	if (Test-Path $modsSrc) {
		foreach ($m in Get-ChildItem $modsSrc -Directory) {
			Write-Host "Adding mod $($m.Name)"
			[void](Add-Mod $m.FullName $IV3Dir)
		}
	}
} catch {
	Write-Host ""
	Write-Host "Install failed: $($_.Exception.Message)" -ForegroundColor Red
	Write-Host "Undoing what this run added..."
	for ($i = $created.Count - 1; $i -ge 0; $i--) {
		$c = $created[$i]
		try {
			if ($c[0] -eq "link") {
				[System.IO.Directory]::Delete($c[1])
				if ($c[2]) { New-Item -ItemType Junction -Path $c[1] -Target $c[2] | Out-Null }
			} else { Remove-Item $c[1] -Force }
		} catch { }
	}
	throw
}

Write-Host ""
Write-Host "Done. Start Intravenous 3: Borderline from Steam." -ForegroundColor Green
Write-Host "  Add a mod:    install-mod.bat <mod folder>   (or drop it in .\mods and run install.bat again)"
Write-Host "  Check:        $Save\um_log.txt should contain 'mods: ok=true'"
Write-Host "  Remove all:   uninstall.bat (never delete the umbase folder by hand: it holds a link to your game folder)."
