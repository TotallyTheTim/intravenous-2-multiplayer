# Builds the package to give to other players:  anim-lab\release\um_player3d-iv3.zip  (plus the unpacked folder).
#   powershell -ExecutionPolicy Bypass -File anim-lab\make_release.ps1
# Rerun after any change to the mod; release\ is rebuilt from scratch. Reads mod\ and iv3-modbase\, changes neither.
# The game exe is only READ, to check that nothing of the game is in the package. Plain ASCII on purpose.
#   -KeepDemoUnlock   keep the loader's two lines that clear the game's DEMO_BUILD / DEBUG_LOCKED flags (left out by default)
param(
	[string]$GameExe = "C:\Program Files (x86)\Steam\steamapps\common\Intravenous 3 Borderline\intravenous3_borderline.exe",
	[switch]$KeepDemoUnlock
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$TestedVersion = "1.10.0"   # raise only after playing the mod on that version

$lab = $PSScriptRoot
$base = Join-Path (Split-Path $lab -Parent) "iv3-modbase"
$modSrc = Join-Path $lab "mod\um_player3d"
$out = Join-Path $lab "release"
$stage = Join-Path $out "um_player3d-iv3"
$zipPath = Join-Path $out "um_player3d-iv3.zip"
$utf8 = New-Object System.Text.UTF8Encoding($false)
$latin1 = [Text.Encoding]::GetEncoding(28591)

if (Test-Path $zipPath) { Remove-Item $zipPath -Force }   # a failed build must not leave an older zip looking current
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path (Join-Path $stage "loader") | Out-Null

function Add-File($src, $rel) {
	$dst = Join-Path $stage $rel
	New-Item -ItemType Directory -Force -Path (Split-Path $dst -Parent) | Out-Null
	Copy-Item -LiteralPath $src -Destination $dst
}

# ---- the mod: only the kinds of file it is made of. Anything else stops the build.
foreach ($f in Get-ChildItem $modSrc -Recurse -File -Force) {
	$rel = $f.FullName.Substring($modSrc.Length + 1)
	if (-not ($rel -eq "metadata" -or $rel -match '^files\\.*\.(lua|bin|idx|png)$')) {
		throw "Unexpected file in the mod folder, not packaged: $rel (add its kind to make_release.ps1 if it belongs)"
	}
	Add-File $f.FullName "mods\um_player3d\$rel"
}

# ---- the installer (an explicit list: no hello_mod, no test scripts)
foreach ($n in "common.ps1", "install.ps1", "install.bat", "install-mod.ps1", "install-mod.bat", "uninstall.ps1", "uninstall.bat", "VERSION.txt") {
	Add-File (Join-Path $base $n) $n
}

# ---- the loader, without the test bridge (it runs any Lua dropped in a file)
function Remove-Part([string]$text, [string]$pattern, [string]$what) {
	$re = [regex]$pattern
	if ($re.Matches($text).Count -ne 1) { throw "iv3-modbase\loader\main.lua changed: could not cut out $what. Update make_release.ps1." }
	return $re.Replace($text, "")
}
$loader = [IO.File]::ReadAllText((Join-Path $base "loader\main.lua")) -replace "`r`n", "`n"
$loader = Remove-Part $loader '(?m)^-- 3\. Optional test bridge.*\n--    0\.5 s and writes.*\n' "the bridge's header comment"
$loader = Remove-Part $loader '(?s)local function pollCommand\(\).*?(?=return mainResult)' "the test bridge"
if (-not $KeepDemoUnlock) {
	$loader = Remove-Part $loader '(?s)-- conf\.lua \(already run\) marks.*?(?=-- IV3 builds this was tested on)' "the unlock comment"
	$loader = Remove-Part $loader '(?m)^DEMO_BUILD = false\nDEBUG_LOCKED = false\n' "the unlock"
}
[IO.File]::WriteAllText((Join-Path $stage "loader\main.lua"), $loader, $utf8)

# ---- the texts
$built = Get-Date -Format "yyyy-MM-dd HH:mm"
$readme = @"
3D CHARACTERS FOR INTRAVENOUS 3: BORDERLINE  (mod name: um_player3d)
Built $built. Unofficial fan mod, not affiliated with or endorsed by the game's developers.

WHAT IT DOES
Draws the player, goons and civilians from 3D models, pixelated in game, with their own shadows and ragdoll deaths.

NEEDS
Intravenous 3: Borderline on Steam, Windows. Tested with game version $TestedVersion.

INSTALL - you already have a working IV3 mod loader
  1. Close the game.
  2. Copy the folder  mods\um_player3d  into the game's own mods folder
     (Steam > right-click the game > Manage > Browse local files > mods), so that you get
     ...\Intravenous 3 Borderline\mods\um_player3d\files\main.lua
  3. Start the game.
  Do NOT run install.bat: it replaces the loader you have (including the one from the IV2 Multiplayer package).
  It must be that folder with that name. The mod does not work from the mods folder under %APPDATA%.

INSTALL - you have no mod loader
  1. Extract the whole zip to a folder (right-click > Extract All).
  2. Close the game and double-click install.bat. This installs the loader and the mod. No admin rights needed.
     Windows may warn about a downloaded script; the .bat and .ps1 files are plain text you can read first.
  3. Start the game from Steam.

CHECK IT WORKS
%APPDATA%\intravenous3_borderline\um_log.txt (our loader) should have "um3d: renderer ready" and a line starting
"mods: ok=true" that names um_player3d.
The loader may say in the main menu that your game version is newer than it was tested on (1.9.0). That is expected
on $TestedVersion; the mod still loads.
After a game update things may break: uninstall, or wait for a newer package.

UNINSTALL
  Installed with install.bat: close the game, run uninstall.bat. It removes the loader and the mods these scripts
  installed. Do not delete the umbase folder under %APPDATA% by hand: it holds a link to your game folder.
  Copied by hand: close the game, delete  ...\Intravenous 3 Borderline\mods\um_player3d
  Update: close the game, then run install.bat again (or delete the old folder and copy the new one).

KNOWN LIMITS
- Work in progress: expect animations or looks that are off in places.
- Story characters, and any character variant that has no 3D outfit yet, keep the game's sprites.
- Mostly a change of looks. Knockback is drawn only (damage and AI are the game's), but a dead body's pick-up and
  hover spot moves to where the 3D body came to rest.
- Single player. Not tested together with co-op, PVP or other mods.
- About 80 MB of model data: expect a longer load, and possibly a short hitch when a new kind of character appears.
- Needs a graphics card and driver with GLSL 3 support.

Credits and licences: see CREDITS.txt.
"@
$credits = @"
CREDITS

3D base meshes (both CC BY 4.0, https://creativecommons.org/licenses/by/4.0/)
- "Low-poly Male Base Mesh" by decodigo
  https://sketchfab.com/3d-models/low-poly-male-base-mesh-7b9411ff0c624321baf4caac014bc0bd
  Changes: rescaled, rigged, reshaped, dressed and repainted. Basis of the player and of the outfits.
- "male body (male3)" by tukuru_kunn
  https://sketchfab.com/3d-models/male-body-male3-aeec965584e84c6a951976970f178f41
  Changes: used for the joint layout and as a base while building the enemy model (decimated, rescaled, rigged,
  adjusted, painted).

Animation (CC0 1.0, credit not required, given with thanks)
- Universal Animation Library 1 and 2 by Quaternius, https://quaternius.com
  Retargeted to this mod's skeleton and adjusted.

Intravenous 3: Borderline belongs to its developers and publisher. This mod contains no game files. Parts of it are
modelled on the game's art and code (colours, weapon shapes, reload timing, a shadow shader, weapon damage numbers).
"@
[IO.File]::WriteAllText((Join-Path $stage "README.txt"), ($readme -replace "`r?`n", "`r`n"), $utf8)
[IO.File]::WriteAllText((Join-Path $stage "CREDITS.txt"), ($credits -replace "`r?`n", "`r`n"), $utf8)

# ---- checks on what is about to be zipped
$files = @(Get-ChildItem $stage -Recurse -File -Force)
$problems = @()
$sha = [Security.Cryptography.SHA1]::Create()
foreach ($f in $files) {
	$rel = $f.FullName.Substring($stage.Length + 1)
	$text = $latin1.GetString([IO.File]::ReadAllBytes($f.FullName))
	if ($text.StartsWith([string][char]27 + "LJ") -or $text.StartsWith([string][char]27 + "Lua")) { $problems += "compiled Lua: $rel" }
	if ($env:USERNAME -and $text.IndexOf($env:USERNAME, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $problems += "your user name is in $rel" }
	if ($f.Extension -eq ".lua") {
		# the dev bridge, and anything that could run or fetch code from outside the mod
		$bad = 'um_bridge|um_cmd|pollCommand|os\.execute|io\.popen|package\.loadlib|require\s*\(?\s*["''](socket|enet|https?)'
		foreach ($m in [regex]::Matches($text, $bad)) { $problems += "dev or remote code '$($m.Value)' in $rel" }
	}
}

if (Test-Path $GameExe) {
	$bytes = [IO.File]::ReadAllBytes($GameExe)
	$all = $latin1.GetString($bytes)
	$eocd = $all.LastIndexOf("PK" + [char]5 + [char]6, [StringComparison]::Ordinal)
	$start = $eocd - [BitConverter]::ToUInt32($bytes, $eocd + 12) - [BitConverter]::ToUInt32($bytes, $eocd + 16)
	$game = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($bytes, [int]$start, [int]($bytes.Length - $start)))
	$hashes = @{}
	$gameLines = New-Object 'System.Collections.Generic.HashSet[string]'
	foreach ($e in $game.Entries) {
		if ($e.Length -eq 0) { continue }
		$ms = [IO.MemoryStream]::new(); $s = $e.Open(); $s.CopyTo($ms); $s.Dispose()
		$b = $ms.ToArray()
		$hashes[[BitConverter]::ToString($sha.ComputeHash($b))] = $e.FullName
		if ($e.FullName -like "*.lua") {
			foreach ($l in $latin1.GetString($b).Split("`n")) { [void]$gameLines.Add(($l -replace '\s+', ' ').Trim()) }
		}
		if ($e.FullName -eq "conf.lua") {
			$v = [regex]::Match($latin1.GetString($b), '\d+\.\d+\.\d+').Value
			if ($v -ne $TestedVersion) { Write-Warning "Installed game is $v; the README says tested with $TestedVersion." }
		}
	}
	$game.Dispose()
	foreach ($f in $files) {
		$h = [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($f.FullName)))
		if ($hashes.ContainsKey($h)) { $problems += "game file: $($f.FullName.Substring($stage.Length + 1)) = $($hashes[$h])" }
	}
	# source lines that are also in the game (its shaders are kept as text). Known: shadows.lua.
	Write-Host "Lines shared with the game's code (25+ characters):"
	foreach ($f in $files | Where-Object { $_.Extension -eq ".lua" -and $_.FullName -like "*\mods\*" }) {
		$n = @([IO.File]::ReadAllLines($f.FullName) | Where-Object { $_.Trim().Length -ge 25 -and $gameLines.Contains(($_ -replace '\s+', ' ').Trim()) }).Count
		if ($n) { Write-Host "  $n in $($f.Name)" }
	}
} else {
	Write-Warning "Game exe not found: NOT checked for game files."
}

if ($problems) {
	$problems | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
	throw "$($problems.Count) problem(s), no zip made."
}

# ---- zip (entry names with forward slashes)
$zip = [IO.Compression.ZipFile]::Open($zipPath, "Create")
try {
	foreach ($f in $files) {
		$name = "um_player3d-iv3/" + $f.FullName.Substring($stage.Length + 1).Replace("\", "/")
		[void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $name, "Optimal")
	}
} finally { $zip.Dispose() }
Write-Host ("Built {0}: {1} files, {2:N1} MB (demo unlock {3})" -f $zipPath, $files.Count, ((Get-Item $zipPath).Length / 1MB), $(if ($KeepDemoUnlock) { "KEPT" } else { "left out" }))
