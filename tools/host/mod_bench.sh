#!/bin/bash
# Per-mod cost benchmark in PCSX2: boots the autopilot (Pallet Town) once per variant with only that mod installed
# and prints the average update/draw ms and EE heap from the periodic log. Usage: mod_bench.sh <mods_src dir names...>
ROOT=/e/ps2gen1recomp
PCSX=/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64
mkdir -p $ROOT/mods_parked
for v in "$@"; do
  # park everything, then install the single variant (the "none" variant installs nothing)
  for d in $ROOT/mods/*/; do [ -d "$d" ] && mv "$d" $ROOT/mods_parked/ 2>/dev/null; done
  if [ "$v" != "none" ]; then
    if [ -d $ROOT/mods_parked/$v ]; then mv $ROOT/mods_parked/$v $ROOT/mods/$v; else cp -r $ROOT/mods_src/$v $ROOT/mods/$v; rm -rf $ROOT/mods/$v/.git; fi
  fi
  (cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0; Start-Sleep 3; Start-Process .\pcsx2-qt.exe -ArgumentList '-elf','E:\ps2gen1recomp\build\bin\pokered.elf'; Start-Sleep 38")
  echo "== $v"
  grep -a -E "mods loaded|EE heap|avg ms" $PCSX/logs/emulog.txt | tail -3 | cut -c1-210
  # put the variant back in the parked area
  for d in $ROOT/mods/*/; do [ -d "$d" ] && mv "$d" $ROOT/mods_parked/ 2>/dev/null; done
done
(cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0")
# restore all parked mods
for d in $ROOT/mods_parked/*/; do [ -d "$d" ] && mv "$d" $ROOT/mods/ 2>/dev/null; done
echo done
