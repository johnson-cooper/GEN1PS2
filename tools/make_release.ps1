# Builds the SHAREABLE release package from a full dev/USB folder (default dist\POKERED) without touching it.
# The source folder contains data derived from the user's own ROM (graphics, tables, rendered audio) and a few files that must not be
# redistributed; this script copies only what may be shipped. Players add their own game data with the website or tools/gen1ps2.py
# (see docs/DISTRIBUTION.md).
#
# Layout written to -Out (a PS2 "APPS" layout for launchers such as PS2BM/OPL):
#   APPS/GME_gen1ps2/   gen1ps2.ELF, APPINFO.PBT, title.cfg, runtime, bytecode, upstream, mods, saves, audio_pcm (game data goes in the last four)
#   ART/                cover art (from -Extras)
#   credits.txt, README.txt, LICENSE.MD, MANIFEST.txt
#   tools/, patches/, docs/   used by the website and the command-line tool; NOT copied to the player's output
#
# Usage: tools/make_release.ps1 [-Dist dist\POKERED] [-Out dist_release\GEN1PS2] [-Extras <folder>] [-Mods safe|all|none] [-NoCover] [-Zip]
#   -Extras  folder with APPS/GME_gen1ps2/{APPINFO.PBT,title.cfg}, ART/*.png, credits.txt (default: release_extras in the repo, plus the cover from the
#            user's Downloads\pokeredps2 if present)
#   -Mods safe  (default) ps2-3d-world, ps2-3d-characters, ps2-strategy-guide and mods that contain only original code (no game artwork)
#   -Mods all   every mod found in the source folder (YOU are then responsible for the artwork and licences inside them)
param(
  [string]$Dist = "dist\POKERED",
  [string]$Out = "dist_release\GEN1PS2",
  [string]$Extras = "release_extras",
  [string]$CoverDir = (Join-Path $env:USERPROFILE "Downloads\pokeredps2"),
  [ValidateSet("safe","all","none")][string]$Mods = "safe",
  [switch]$NoCover,
  [switch]$Zip
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$AppName = "GME_gen1ps2"; $ElfName = "gen1ps2.ELF"
function Resolve-Rooted($p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $root $p } }
$Dist = Resolve-Rooted $Dist; $Out = Resolve-Rooted $Out; $Extras = Resolve-Rooted $Extras
if (-not (Test-Path "$Dist\pokered.elf")) { throw "no pokered.elf in $Dist" }
if ($Out.TrimEnd('\') -ieq $Dist.TrimEnd('\') -or $Out.StartsWith($Dist.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "-Out must not be the source folder or inside it" }
if ((Get-Location).Path.StartsWith($Out, [StringComparison]::OrdinalIgnoreCase)) { throw "run this from outside $Out (the folder is deleted first)" }
for ($i = 0; $i -lt 5 -and (Test-Path $Out); $i++) { try { Remove-Item $Out -Recurse -Force -ErrorAction Stop } catch { Start-Sleep 2 } }
if (Test-Path $Out) { throw "cannot clear $Out" }
$G = Join-Path $Out "APPS\$AppName"
New-Item -ItemType Directory $G -Force | Out-Null

function Copy-Tree($rel, [string[]]$xd = @(), [string[]]$xf = @()) {
  $src = Join-Path $Dist $rel; if (-not (Test-Path $src)) { return }
  $a = @($src, (Join-Path $G $rel), "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP")
  if ($xd) { $a += "/XD"; $a += $xd }
  if ($xf) { $a += "/XF"; $a += $xf }
  robocopy @a | Out-Null
}

# --- always shipped: our native code, runtime, engine bytecode, patched engine source ---
Copy-Item "$Dist\pokered.elf" "$G\$ElfName"
Copy-Tree "runtime" @("card_dev") @("*.flag", "dev_*", "voxel_demo.lua")
# engine bytecode, minus the tables generated from the ROM (bytecode\data\generated)
Copy-Tree "bytecode" @((Join-Path $Dist "bytecode\data\generated"))
# engine source: the fallback for modules that are not precompiled. Excludes the ROM-derived trees and the upstream Launcher
# (proprietary, see upstream LICENSE.MD term 2); the Launcher is not part of the PS2 build.
$launcherSrc = @("LauncherView.lua","LauncherSettings.lua","LauncherSplash.lua","LauncherThemeVideo.lua","OnlinePanel.lua","CartLabelArt.lua","CartShape.lua","LauncherMods.lua","LauncherWindow.lua","RomImporter.lua","recomplauncher.json")
Copy-Tree "upstream" @(
  (Join-Path $Dist "upstream\assets\generated"), (Join-Path $Dist "upstream\data\generated"),
  (Join-Path $Dist "upstream\assets\launcher"), (Join-Path $Dist "upstream\assets\labels")) $launcherSrc
New-Item -ItemType Directory (Join-Path $G "saves") -Force | Out-Null

# --- mods ---
if ($Mods -ne "none" -and (Test-Path "$Dist\mods")) {
  $own = @("ps2-3d-world", "ps2-3d-characters", "ps2-strategy-guide")
  # code-only mods (no game artwork inside); everything with Pokemon sprites/icons/backdrops or separate art licences is left out of "safe"
  $codeOnly = @("gen1recomp-damage-numbers", "gen1recomp-shiny-pokemon")
  $keep = if ($Mods -eq "all") { Get-ChildItem "$Dist\mods" -Directory | ForEach-Object Name } else { $own + $codeOnly }
  foreach ($m in $keep) {
    # the guide's desktop tests and developer scripts are not needed on the console
    $skip = if ($m -eq "ps2-strategy-guide") { @("tests", "tools") } else { @() }
    Copy-Tree "mods\$m" (@(".git", ".github") + $skip) @(".gitignore", ".gitmodules")
  }
  if (Test-Path "$Dist\mods\README.md") { Copy-Item "$Dist\mods\README.md" "$G\mods\" -ErrorAction SilentlyContinue }
}

# --- placeholders where the user's own game data goes ---
foreach ($d in "audio_pcm", "upstream\assets\generated", "upstream\data\generated", "bytecode\data\generated") {
  New-Item -ItemType Directory (Join-Path $G $d) -Force | Out-Null
}
# the low-HP alarm is a plain synthesised square tone (no game data); the runtime needs it and the audio renderer does not produce it
if (Test-Path "$Dist\audio_pcm\alarm.pcm") { Copy-Item "$Dist\audio_pcm\alarm.pcm" "$G\audio_pcm\" }
Set-Content "$G\audio_pcm\PUT_YOUR_GAME_DATA_HERE.txt" "This folder is filled from YOUR OWN Pokemon Red ROM by the website or tools/gen1ps2.py. See README.txt." -Encoding ascii

# --- launcher files, cover art and credits supplied by the maintainer ---
$cov = $null
if (Test-Path $Extras) { robocopy $Extras $Out /E /NFL /NDL /NJH /NJS /NP /XF "*.png" | Out-Null }
foreach ($d in @($Extras, $CoverDir)) {
  if (-not $NoCover -and (Test-Path "$d\ART")) { New-Item -ItemType Directory "$Out\ART" -Force | Out-Null; Copy-Item "$d\ART\*" "$Out\ART" -Force; $cov = $d }
}
foreach ($f in "APPS\$AppName\APPINFO.PBT", "APPS\$AppName\title.cfg", "credits.txt") {
  if (-not (Test-Path "$Out\$f") -and (Test-Path "$CoverDir\$f")) { New-Item -ItemType Directory (Split-Path "$Out\$f") -Force | Out-Null; Copy-Item "$CoverDir\$f" "$Out\$f" }
}
if (-not (Test-Path "$G\APPINFO.PBT")) { Write-Warning "APPINFO.PBT not found in -Extras; launchers that need it will not list the app" }

Copy-Item (Join-Path $root "LICENSE.MD") $Out -ErrorAction SilentlyContinue
if (-not (Test-Path "$Out\LICENSE.MD") -and (Test-Path "$root\upstream\LICENSE.MD")) { Copy-Item "$root\upstream\LICENSE.MD" $Out }

# --- the website's and command-line tool's toolkit (all GPL/MIT, no game data) ---
$T = Join-Path $Out "tools"
foreach ($d in "host", "ps2_asset_packer", "rom", "bin", "vendor_lua") { New-Item -ItemType Directory (Join-Path $T $d) -Force | Out-Null }
Copy-Item "$root/tools/gen1ps2.py" $T
Copy-Item "$root/tools/host/extract_lua.lua", "$root/tools/host/lua.c" "$T/host"
Copy-Item "$root/tools/ps2_asset_packer/bytecode_pack.lua", "$root/tools/ps2_asset_packer/render_audio.lua" "$T/ps2_asset_packer"
Copy-Item "$root/vendor/lua/*" "$T/vendor_lua" -Recurse
$ut = Join-Path $root "upstream/tools"
Copy-Item "$ut/build_rom_data.py", "$ut/rom_data.py", "$ut/rom_manifest.json" "$T/rom"
robocopy "$ut/extract" "$T/rom/extract" /E /XD __pycache__ /NFL /NDL /NJH /NJS /NP | Out-Null
if (Test-Path "$root/build/host/lua54f.exe") { Copy-Item "$root/build/host/lua54f.exe" "$T/bin" }   # our own Lua build (MIT), 64-bit int / 32-bit float
New-Item -ItemType Directory (Join-Path $Out "patches") -Force | Out-Null
Copy-Item "$root/patches/Gen1WildQOL-ps2.patch" "$Out/patches"
if (Test-Path "$root/docs/MODS.md") { New-Item -ItemType Directory (Join-Path $Out "docs") -Force | Out-Null; Copy-Item "$root/docs/MODS.md" "$Out/docs" }

$readme = @"
POKEMON RED for PlayStation 2 (unofficial port)
Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC (https://github.com/bryanthaboi/gen1recomp)
Port source, build instructions and patches: https://github.com/johnson-cooper/GEN1PS2

THIS PACKAGE CONTAINS NO GAME DATA. You need your own legally obtained Pokemon Red ROM
(USA/Europe, SGB Enhanced, SHA-1 ea9bcae617fdf159b045185467ae58b2e4a48b9a).

Easiest: open the website (https://johnson-cooper.github.io/GEN1PS2/), pick your ROM, and download the finished folder. Nothing is uploaded; it all runs in your browser.

Or with Python 3 + Pillow (pip install pillow), from this folder:

  python tools/gen1ps2.py build --rom "Pokemon Red.gb" --out MyPokemonRed
  python tools/gen1ps2.py mods list          (optional mods, see docs/MODS.md)

Either way you end up with:

  APPS/GME_gen1ps2/   the game (gen1ps2.ELF plus its data) - copy to your USB drive / MMCE card as APPS/GME_gen1ps2
  ART/                cover art for launchers (optional)
  credits.txt

Launch gen1ps2.ELF from your loader or app launcher (PS2BM/OPL/wLaunchELF). Saves go to the memory card (mc0:/POKERED) or the 'saves' folder inside the app folder.
The folder you build contains data made from your ROM: keep it private and do not share it.

Not affiliated with or endorsed by Nintendo, Game Freak, The Pokemon Company or Creatures Inc.
Licence: GPLv3 with additional terms (LICENSE.MD). Corresponding source: see the repository above and its pinned upstream commit.
"@
Set-Content "$Out\README.txt" $readme -Encoding ascii

# --- manifest ---
$lines = Get-ChildItem $Out -Recurse -File | Sort-Object FullName | ForEach-Object {
  "{0}  {1,10}  {2}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.Substring(0, 16), $_.Length, $_.FullName.Substring($Out.Length + 1)
}
Set-Content "$Out\MANIFEST.txt" $lines -Encoding ascii
$bytes = (Get-ChildItem $Out -Recurse -File | Measure-Object Length -Sum).Sum
"{0} -> {1:N1} MB, {2} files" -f $Out, ($bytes / 1MB), $lines.Count
if ($cov) { "cover art copied from $cov (it contains the cover art: make sure you have the rights to publish it; -NoCover leaves it out)" }
if ($Zip) {
  $z = "$Out.zip"; if (Test-Path $z) { Remove-Item $z }
  Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem   #Compress-Archive in Windows PowerShell 5.1 writes backslash entry names
  $fs = [IO.File]::Create($z); $za = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
  foreach ($f in Get-ChildItem $Out -Recurse -File) {
    $name = $f.FullName.Substring($Out.Length + 1).Replace([string][char]92, "/")   # entry names must use forward slashes
    [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $f.FullName, $name, [IO.Compression.CompressionLevel]::Optimal) | Out-Null
  }
  $za.Dispose(); $fs.Dispose()
  "zip: {0} ({1:N1} MB)" -f $z, ((Get-Item $z).Length / 1MB)
}
