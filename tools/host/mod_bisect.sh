#!/bin/bash
# Run the overworld with all installed mods EXCEPT one (needs runtime/dev_tilt.flag "600 0" and stats.flag). Prints SPIKE lines.
ROOT=/e/ps2gen1recomp; PCSX=/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64
mkdir -p $ROOT/mods_off
for v in "$@"; do
  [ "$v" != "all" ] && mv $ROOT/mods/$v $ROOT/mods_off/
  (cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0; Start-Sleep 4; Start-Process .\pcsx2-qt.exe -ArgumentList '-elf','E:\ps2gen1recomp\build\bin\pokered.elf'; Start-Sleep 50")
  echo "== without $v: spikes after warp: $(grep -a SPIKE $PCSX/logs/emulog.txt | awk -F'frame ' '{split($2,a,":"); if (a[1]>1000) c++} END{print c+0}')  $(grep -a 'frame period' $PCSX/logs/emulog.txt | tail -1 | cut -c12-70)"
  [ "$v" != "all" ] && mv $ROOT/mods_off/$v $ROOT/mods/
done
rmdir $ROOT/mods_off 2>/dev/null
(cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0")
