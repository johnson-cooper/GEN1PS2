#!/bin/bash
# Per-mod frame cost in the overworld (needs runtime/dev_tilt.flag "600 0"): installs ONE mod at a time from mods_src.
ROOT=/e/ps2gen1recomp; PCSX=/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64
mkdir -p $ROOT/mods_parked
for d in $ROOT/mods/*/; do [ -d "$d" ] && mv "$d" $ROOT/mods_parked/; done
for v in "$@"; do
  for d in $ROOT/mods/*/; do [ -d "$d" ] && rm -rf "$d"; done
  if [ "$v" != "none" ]; then cp -r $ROOT/mods_src/$v $ROOT/mods/$v; rm -rf $ROOT/mods/$v/.git; fi
  (cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0; Start-Sleep 4; Start-Process .\pcsx2-qt.exe -ArgumentList '-elf','E:\ps2gen1recomp\build\bin\pokered.elf'; Start-Sleep 48")
  echo "== $v: $(grep -a 'avg ms' $PCSX/logs/emulog.txt | tail -1 | cut -c12-90)"
done
for d in $ROOT/mods/*/; do [ -d "$d" ] && rm -rf "$d"; done
for d in $ROOT/mods_parked/*/; do [ -d "$d" ] && mv "$d" $ROOT/mods/; done
(cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0")
