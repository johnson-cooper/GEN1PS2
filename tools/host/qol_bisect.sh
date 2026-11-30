#!/bin/bash
# Bisect Wild QOL modules: qol_bisect.sh "<space separated module dirs to REMOVE>" ...   prints the last 3 frame-period lines
ROOT=/e/ps2gen1recomp; PCSX=/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64
M=$ROOT/mods/Gen1WildQOL/modules; OFF=$ROOT/local_game_data/qol_off
for set in "$@"; do
  rm -rf $OFF; mkdir -p $OFF
  for m in $set; do [ -d $M/$m ] && powershell -c "Move-Item '$(cygpath -w $M/$m)' '$(cygpath -w $OFF/$m)'"; done
  (cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0; Start-Sleep 4; Start-Process .\pcsx2-qt.exe -ArgumentList '-elf','E:\ps2gen1recomp\build\bin\pokered.elf'; Start-Sleep 58")
  echo "== removed [$set]"; echo "stalls>100ms after frame 900: $(grep -a -c PSPIKE $PCSX/logs/emulog.txt); last frame $(grep -a 'frames=' $PCSX/logs/emulog.txt | tail -1 | grep -o 'frames=[0-9]*')"
  for m in $set; do [ -d $OFF/$m ] && powershell -c "Move-Item '$(cygpath -w $OFF/$m)' '$(cygpath -w $M/$m)'"; done
done
rm -rf $OFF
(cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0")
