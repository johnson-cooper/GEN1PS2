# Builds the per-user GAME-DATA PACK from your own Pokemon Red ROM: everything the shipped package intentionally does not contain.
#   <Out>\upstream\assets\generated   graphics decoded from the ROM
#   <Out>\upstream\data\generated     data tables decoded from the ROM (+ audio programs)
#   <Out>\bytecode\data\generated     the same tables precompiled for the PS2 interpreter
#   <Out>\audio_pcm                   music, effects and cries rendered to PCM
# Copy the folders in <Out> over the release folder (same relative paths) and put the result on a USB drive / MMCE card.
# Output is derived from your ROM: do not share it.
#
# Needs: Python 3 + Pillow, gcc (MSYS2 mingw64) for the host Lua, and the patched upstream engine in .\upstream (see README).
# Usage: tools/make_game_data.ps1 -Rom "C:\path\Pokemon Red.gb" [-Out game_data_pack] [-Upstream upstream]
param(
  [Parameter(Mandatory)][string]$Rom,
  [string]$Out = "game_data_pack",
  [string]$Upstream = "upstream",
  [int]$AudioRate = 22050
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
function Resolve-Rooted($p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $root $p } }
$Rom = (Resolve-Path $Rom).Path; $Out = Resolve-Rooted $Out; $Upstream = Resolve-Rooted $Upstream
$expected = "ea9bcae617fdf159b045185467ae58b2e4a48b9a"
$sha = (Get-FileHash $Rom -Algorithm SHA1).Hash.ToLower()
if ($sha -ne $expected) { throw "ROM SHA-1 is $sha, expected $expected (Pokemon Red, USA/Europe SGB Enhanced). Other dumps are not supported." }
if (-not (Test-Path "$Upstream\src")) { throw "no patched upstream engine in $Upstream (see README step 1)" }

# host Lua with the PS2 number format (64-bit int, 32-bit float): bytecode written by it matches the console interpreter
$lua = Join-Path $root "build\host\lua54f.exe"
if (-not (Test-Path $lua)) {
  New-Item -ItemType Directory (Split-Path $lua) -Force | Out-Null
  $env:PATH = "C:\msys64\mingw64\bin;$env:PATH"
  & gcc -O2 "-I$root\vendor\lua" -o $lua (Get-ChildItem "$root\vendor\lua\*.c").FullName "$root\tools\host\lua.c"
  if ($LASTEXITCODE -ne 0) { throw "could not build host Lua (is MSYS2 mingw64 gcc installed?)" }
}

for ($i = 0; $i -lt 5 -and (Test-Path $Out); $i++) { try { Remove-Item $Out -Recurse -Force -ErrorAction Stop } catch { Start-Sleep 2 } }
$data = Join-Path $Out "upstream\data\generated"; $assets = Join-Path $Out "upstream\assets\generated"
$tmpLua = Join-Path $Out "_tmp_lua"; $tmpBc = Join-Path $Out "_tmp_bytecode"
New-Item -ItemType Directory $data, $assets, $tmpLua, $tmpBc -Force | Out-Null

Write-Host "[1/5] decoding graphics and base tables (Python)"
& python "$Upstream\tools\build_rom_data.py" --rom $Rom --out $data --assets $assets
if ($LASTEXITCODE -ne 0) { throw "build_rom_data.py failed (pip install pillow)" }

Write-Host "[2/5] decoding text labels and audio programs (Lua extractor is authoritative for these)"
Push-Location $Upstream
try {
  & $lua "$root\tools\host\extract_lua.lua" $Rom $tmpLua
  if ($LASTEXITCODE -ne 0) { throw "extract_lua.lua failed" }
  Copy-Item "$tmpLua\data\generated\*" $data -Recurse -Force
  Copy-Item "$tmpLua\assets\generated\*" $assets -Recurse -Force   # audio\programs.bin

  # the packers read the engine's data through upstream\data\generated: point those junctions at the new data for the run, restore afterwards
  function Set-Link($link, $target) {
    $prev = $null
    if (Test-Path $link) { $it = Get-Item $link -Force; if ($it.LinkType) { $prev = $it.Target | Select-Object -First 1; (Get-Item $link).Delete() } else { throw "$link is a real folder; move it away (it should be a junction to generated data)" } }
    New-Item -ItemType Junction -Path $link -Target $target | Out-Null
    return $prev
  }
  $prevData = Set-Link "$Upstream\data\generated" $data
  $prevAssets = Set-Link "$Upstream\assets\generated" $assets
  try {
    Write-Host "[3/5] precompiling tables to PS2 bytecode"
    & $lua "$root\tools\ps2_asset_packer\bytecode_pack.lua" $tmpBc
    if ($LASTEXITCODE -ne 0) { throw "bytecode_pack.lua failed" }
    Write-Host "[4/5] rendering music, effects and cries (this takes a few minutes)"
    $env:POKEPORT_AUDIO_RATE = "$AudioRate"
    & $lua "$root\tools\ps2_asset_packer\render_audio.lua" (Join-Path $Out "audio_pcm")
    if ($LASTEXITCODE -ne 0) { throw "render_audio.lua failed" }
  } finally {
    foreach ($p in @(@("$Upstream\data\generated", $prevData), @("$Upstream\assets\generated", $prevAssets))) {
      if (Test-Path $p[0]) { (Get-Item $p[0]).Delete() }
      if ($p[1]) { New-Item -ItemType Junction -Path $p[0] -Target $p[1] | Out-Null }
    }
  }
} finally { Pop-Location }

Write-Host "[5/5] collecting"
$bcOut = Join-Path $Out "bytecode\data\generated"
New-Item -ItemType Directory $bcOut -Force | Out-Null
Copy-Item "$tmpBc\data\generated\*" $bcOut -Recurse -Force
Remove-Item $tmpLua, $tmpBc -Recurse -Force
$n = (Get-ChildItem $Out -Recurse -File | Measure-Object).Count
$mb = (Get-ChildItem $Out -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
"{0}: {1} files, {2:N1} MB. Copy these folders over the release package." -f $Out, $n, $mb

