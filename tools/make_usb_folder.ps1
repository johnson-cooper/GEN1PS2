# Builds a self-contained folder to drag onto a USB stick / MMCE card (FAT32/exFAT). Usage: tools/make_usb_folder.ps1 [-Out dist\POKERED]
param([string]$Out = "dist\POKERED")
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$bin = Join-Path $root "build\bin"
if (-not (Test-Path "$bin\pokered.elf")) { throw "build first: ps2build build" }
$Out = if ([IO.Path]::IsPathRooted($Out)) { $Out } else { Join-Path $root $Out }
for ($i = 0; $i -lt 5 -and (Test-Path $Out); $i++) { try { Remove-Item $Out -Recurse -Force -ErrorAction Stop } catch { Start-Sleep 2 } }   # a scanner or the emulator can hold a file for a moment
if (Test-Path $Out) { throw "cannot clear $Out (close anything using it)" }
New-Item -ItemType Directory $Out | Out-Null
Copy-Item "$bin\pokered.elf" $Out
function Copy-Tree($src, $name, $xd = @(), $xf = @()) {
  $a = @($src, (Join-Path $Out $name), "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP")
  if ($xd) { $a += "/XD"; $a += $xd }
  if ($xf) { $a += "/XF"; $a += $xf }
  robocopy @a | Out-Null
}
Copy-Tree (Join-Path $root "runtime") "runtime" @("card_dev") @("*.flag","dev_*","voxel_demo.lua")
Copy-Tree (Join-Path $root "runtime\card") "runtime\card"
Copy-Tree (Join-Path $root "mods") "mods"
Copy-Tree (Join-Path $root "build\bytecode") "bytecode"
Copy-Tree (Join-Path $root "local_game_data\audio_pcm") "audio_pcm"
Copy-Tree (Join-Path $root "bake") "bake"
Copy-Tree (Join-Path $root "upstream") "upstream" (@("mobile","ports","tests","test","tools","docs","flatpak","scripts","native",".git") | ForEach-Object { Join-Path (Join-Path $root "upstream") $_ }) @("*.deb","*.sh","*.bat","*.command","*.md","*.MD","keypad_test.rgba")
New-Item -ItemType Directory (Join-Path $Out "upstream\tests") -Force | Out-Null   # the love stub lives here
Copy-Item (Join-Path $root "upstream\tests\love_stub.lua") (Join-Path $Out "upstream\tests")
New-Item -ItemType Directory (Join-Path $Out "saves") | Out-Null
$mb = (Get-ChildItem $Out -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
"{0} -> {1:N0} MB" -f $Out, $mb
