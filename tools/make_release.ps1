# Builds the SHAREABLE release package from a full dev/USB folder (default dist\POKERED) without touching it.
# The source folder contains data derived from the user's own ROM (graphics, tables, rendered audio) and a few files that must not be
# redistributed; this script copies only what may be shipped and writes a manifest. Users add their own game-data pack (see docs/DISTRIBUTION.md).
#
# Usage: tools/make_release.ps1 [-Dist dist\POKERED] [-Out dist_release\POKERED] [-Mods safe|all|none] [-Zip]
#   -Mods safe  (default) ps2-3d-world, ps2-3d-characters and mods that contain only original code (no game artwork)
#   -Mods all   every mod found in the source folder (YOU are then responsible for the artwork and licences inside them)
param(
  [string]$Dist = "dist\POKERED",
  [string]$Out = "dist_release\POKERED",
  [ValidateSet("safe","all","none")][string]$Mods = "safe",
  [switch]$Zip
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
function Resolve-Rooted($p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $root $p } }
$Dist = Resolve-Rooted $Dist; $Out = Resolve-Rooted $Out
if (-not (Test-Path "$Dist\pokered.elf")) { throw "no pokered.elf in $Dist" }
if ($Out.TrimEnd('\') -ieq $Dist.TrimEnd('\') -or $Out.StartsWith($Dist.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "-Out must not be the source folder or inside it" }
for ($i = 0; $i -lt 5 -and (Test-Path $Out); $i++) { try { Remove-Item $Out -Recurse -Force -ErrorAction Stop } catch { Start-Sleep 2 } }
if (Test-Path $Out) { throw "cannot clear $Out" }
New-Item -ItemType Directory $Out | Out-Null

function Copy-Tree($rel, [string[]]$xd = @(), [string[]]$xf = @()) {
  $src = Join-Path $Dist $rel; if (-not (Test-Path $src)) { return }
  $a = @($src, (Join-Path $Out $rel), "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP")
  if ($xd) { $a += "/XD"; $a += $xd }
  if ($xf) { $a += "/XF"; $a += $xf }
  robocopy @a | Out-Null
}

# --- always shipped: our native code, runtime, engine bytecode, patched engine source ---
Copy-Item "$Dist\pokered.elf" $Out
Copy-Tree "runtime" @("card_dev") @("*.flag", "dev_*", "voxel_demo.lua")
# engine bytecode, minus the tables generated from the ROM (bytecode\data\generated)
Copy-Tree "bytecode" @((Join-Path $Dist "bytecode\data\generated"))
# engine source: the fallback for modules that are not precompiled. Excludes the ROM-derived trees and the upstream Launcher
# (proprietary, see upstream LICENSE.MD term 2); the Launcher is not part of the PS2 build.
$launcherSrc = @("LauncherView.lua","LauncherSettings.lua","LauncherSplash.lua","LauncherThemeVideo.lua","OnlinePanel.lua","CartLabelArt.lua","CartShape.lua","LauncherMods.lua","LauncherWindow.lua","RomImporter.lua","recomplauncher.json")
Copy-Tree "upstream" @(
  (Join-Path $Dist "upstream\assets\generated"), (Join-Path $Dist "upstream\data\generated"),
  (Join-Path $Dist "upstream\assets\launcher"), (Join-Path $Dist "upstream\assets\labels")) $launcherSrc
New-Item -ItemType Directory (Join-Path $Out "saves") -Force | Out-Null

# --- mods ---
if ($Mods -ne "none" -and (Test-Path "$Dist\mods")) {
  $own = @("ps2-3d-world", "ps2-3d-characters")
  # code-only mods (no game artwork inside); everything with Pokemon sprites/icons/backdrops or separate art licences is left out of "safe"
  $codeOnly = @("gen1recomp-damage-numbers", "gen1recomp-shiny-pokemon")
  $keep = if ($Mods -eq "all") { Get-ChildItem "$Dist\mods" -Directory | ForEach-Object Name } else { $own + $codeOnly }
  foreach ($m in $keep) { Copy-Tree "mods\$m" @(".git", ".github") @(".gitignore", ".gitmodules") }
  if (Test-Path "$Dist\mods\README.md") { Copy-Item "$Dist\mods\README.md" "$Out\mods\" -ErrorAction SilentlyContinue }
}

# --- placeholders where the user's own game data goes ---
foreach ($d in "audio_pcm", "upstream\assets\generated", "upstream\data\generated", "bytecode\data\generated") {
  New-Item -ItemType Directory (Join-Path $Out $d) -Force | Out-Null
}
# the low-HP alarm is a plain synthesised square tone (no game data); the runtime needs it and the audio renderer does not produce it
if (Test-Path "$Dist\audio_pcm\alarm.pcm") { Copy-Item "$Dist\audio_pcm\alarm.pcm" "$Out\audio_pcm\" }
Set-Content "$Out\audio_pcm\PUT_YOUR_GAME_DATA_HERE.txt" "This folder is filled by the game-data pack built from YOUR OWN Pokemon Red ROM. See README.txt." -Encoding ascii

Copy-Item (Join-Path $root "LICENSE.MD") $Out -ErrorAction SilentlyContinue
if (-not (Test-Path "$Out\LICENSE.MD") -and (Test-Path "$root\upstream\LICENSE.MD")) { Copy-Item "$root\upstream\LICENSE.MD" $Out }
$readme = @"
POKEMON RED for PlayStation 2 (unofficial port)
Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC (https://github.com/bryanthaboi/gen1recomp)
Port source, build instructions and patches: https://github.com/johnson-cooper/GEN1PS2

THIS PACKAGE CONTAINS NO GAME DATA. You need a game-data pack made from your own legally obtained Pokemon Red ROM
(SHA-1 ea9bcae617fdf159b045185467ae58b2e4a48b9a). Build it with the page or the tool described in the repository README,
then copy its folders over this one so that you have:

  pokered.elf
  runtime\  mods\  bytecode\  upstream\  saves\  audio_pcm\
  (the pack fills audio_pcm\, upstream\assets\generated\, upstream\data\generated\ and bytecode\data\generated\)

Copy the whole folder to a FAT32/exFAT USB drive or MMCE card and run pokered.elf from your loader (wLaunchELF, OPL's ELF launcher, etc.).
Saves go to the memory card (mc0:/POKERED) or the 'saves' folder next to the ELF.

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
if ($Zip) {
  $z = "$Out.zip"; if (Test-Path $z) { Remove-Item $z }
  Compress-Archive -Path "$Out\*" -DestinationPath $z -CompressionLevel Optimal
  "zip: {0} ({1:N1} MB)" -f $z, ((Get-Item $z).Length / 1MB)
}
