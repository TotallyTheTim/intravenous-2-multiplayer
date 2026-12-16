# Shared helpers for install.ps1, uninstall.ps1 and install-mod.ps1 (dot-sourced). Plain ASCII on purpose.
$script:LOADER_MARKER = "IV3 mod base loader"
$script:OLD_LOADER_MARKER = "IV2 -> IV3 port shim"   # an earlier IV2+multiplayer install of this loader (upgraded over)
$script:Save = Join-Path $env:APPDATA "intravenous3_borderline"
$script:Port = Join-Path $script:Save "umbase"
$script:Manifest = Join-Path $script:Port "manifest.txt"

function Find-IV3 {
	# Steam's own folder from the registry (it isn't always in Program Files), then every library it lists.
	$folder = "Intravenous 3 Borderline"; $exe = "intravenous3_borderline.exe"; $appid = 4890770
	$steam = "C:\Program Files (x86)\Steam"
	try { $steam = (Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction Stop).SteamPath -replace "/", "\" } catch { }
	$roots = @($steam, "C:\Program Files (x86)\Steam")
	$vdf = Join-Path $steam "steamapps\libraryfolders.vdf"
	if (Test-Path $vdf) {
		foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) { $roots += $m.Groups[1].Value -replace '\\\\', '\' }
	}
	# The library Steam installed it to (its appmanifest is there) first: a leftover copy elsewhere isn't run by Steam.
	foreach ($r in $roots) {
		$d = Join-Path $r "steamapps\common\$folder"
		if ((Test-Path (Join-Path $r "steamapps\appmanifest_$appid.acf")) -and (Test-Path (Join-Path $d $exe))) { return $d }
	}
	foreach ($r in $roots) {
		$d = Join-Path $r "steamapps\common\$folder"
		if (Test-Path (Join-Path $d $exe)) { return $d }
	}
	Write-Host "$folder was not found in your Steam libraries."
	while ($true) {
		$d = Read-Host "Paste the '$folder' folder (Steam > right-click the game > Manage > Browse local files), or press Enter to stop"
		if (-not $d) { throw "Stopped: $folder is needed. Nothing was changed." }
		if (Test-Path (Join-Path $d $exe)) { return $d }
		Write-Host "  $exe is not in that folder."
	}
}

# A file out of a LOVE game exe (the engine with a zip glued to its end).
function Read-GameFile($exe, $name) {
	Add-Type -AssemblyName System.IO.Compression
	$bytes = [System.IO.File]::ReadAllBytes($exe)
	$eocd = -1
	for ($i = $bytes.Length - 22; $i -ge [Math]::Max(0, $bytes.Length - 65557); $i--) {
		if ($bytes[$i] -eq 0x50 -and $bytes[$i+1] -eq 0x4B -and $bytes[$i+2] -eq 0x05 -and $bytes[$i+3] -eq 0x06) { $eocd = $i; break }
	}
	if ($eocd -lt 0) { throw "Could not read the game archive inside $exe" }
	$zipStart = $eocd - [BitConverter]::ToUInt32($bytes, $eocd + 12) - [BitConverter]::ToUInt32($bytes, $eocd + 16)
	$zip = [System.IO.Compression.ZipArchive]::new([System.IO.MemoryStream]::new($bytes, [int]$zipStart, [int]($bytes.Length - $zipStart)))
	try {
		$e = $zip.GetEntry($name)
		if (-not $e) { return $null }
		$ms = [System.IO.MemoryStream]::new()
		$s = $e.Open(); $s.CopyTo($ms); $s.Dispose()
		return $ms.ToArray()
	} finally { $zip.Dispose() }
}

# GAME_VERSION from the game's conf.lua (compiled: the first version-looking string in it).
function Get-GameVersion($exe) {
	try {
		$text = [System.Text.Encoding]::ASCII.GetString((Read-GameFile $exe "conf.lua"))
		$m = [regex]::Match($text, '(?<![\w.])\d+\.\d+(\.\d+)?[A-Za-z0-9]*(?![\w.])')
		if ($m.Success) { return "v" + $m.Value }
	} catch { }
	return "(version unknown)"
}

function Read-Manifest {
	$cfg = @{}
	if (Test-Path $script:Manifest) {
		foreach ($line in Get-Content $script:Manifest) { if ($line -match '^(\w+)=(.*)$') { $cfg[$Matches[1]] = $Matches[2] } }
	}
	return $cfg
}

# Only plain mod names: a damaged manifest or a odd folder name can't make anything else get deleted.
function Test-ModName($n) { return [bool]($n -match '^[A-Za-z0-9_\-]+$') }

function Get-ManifestMods($cfg) {
	return @(($cfg["mods"] -split ",") | Where-Object { Test-ModName $_ })
}

function Write-Manifest($cfg) {
	New-Item -ItemType Directory -Force -Path $script:Port | Out-Null
	@("package=IV3 mod base", "version=$($cfg['version'])", "iv3dir=$($cfg['iv3dir'])", "mods=$($cfg['mods'])") | Set-Content $script:Manifest
}

# Delete a folder this tool made - never a link (deleting through a junction would delete the game's files).
function Remove-OwnFolder($p) {
	if (-not (Test-Path $p)) { return }
	$item = Get-Item $p -Force
	if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$p is a link, not removing it" }
	Remove-Item $p -Recurse -Force
}

function Assert-GameClosed {
	if (Get-Process -Name "intravenous3_borderline" -ErrorAction SilentlyContinue) { throw "Close Intravenous 3 first, then run this again." }
}

# A mod folder: <name>\metadata (JSON, "title") and <name>\files\main.lua.
function Test-ModFolder($dir) {
	if (-not (Test-ModName (Split-Path $dir -Leaf))) { throw "Mod folder name '$(Split-Path $dir -Leaf)' may only use letters, digits, _ and -." }
	if (-not (Test-Path (Join-Path $dir "files\main.lua"))) { throw "$dir has no files\main.lua." }
	$meta = Join-Path $dir "metadata"
	if (-not (Test-Path $meta)) { throw "$dir has no metadata file (JSON with title and description)." }
	try { $null = Get-Content $meta -Raw | ConvertFrom-Json } catch { throw "$meta is not valid JSON." }
}

# Copy one mod folder into IV3's mods folder and remember it in the manifest.
function Add-Mod($src, $iv3Dir) {
	Test-ModFolder $src
	$name = Split-Path $src -Leaf
	$gameMods = Join-Path $iv3Dir "mods"
	try { New-Item -ItemType Directory -Force -Path $gameMods | Out-Null }
	catch { throw "Can't write to $gameMods. Run as administrator." }
	$dest = Join-Path $gameMods $name
	Remove-OwnFolder $dest   # an update: files the new version dropped don't linger
	Copy-Item $src $dest -Recurse -Force
	Get-ChildItem $dest -Recurse -File | Unblock-File
	$cfg = Read-Manifest
	$cfg["iv3dir"] = $iv3Dir
	# @() keeps a single existing mod an array: a bare string + $name would concatenate ("hello_modhello2").
	$cfg["mods"] = (@(@(Get-ManifestMods $cfg) + $name) | Select-Object -Unique) -join ","
	Write-Manifest $cfg
	return $name
}
