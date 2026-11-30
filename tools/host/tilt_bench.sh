#!/bin/bash
# Tilt cost benchmark in PCSX2: tilt_bench.sh "<flag text>"...   (flag text = "<frame> <level> [marginPercent]")
ROOT=/e/ps2gen1recomp
PCSX=/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64
for v in "$@"; do
  echo "$v" > $ROOT/runtime/dev_tilt.flag
  (cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0; Start-Sleep 4; Start-Process .\pcsx2-qt.exe -ArgumentList '-elf','E:\ps2gen1recomp\build\bin\pokered.elf'; Start-Sleep 52")
  echo "== $v"
  grep -a -E "avg ms|drawbatch:" $PCSX/logs/emulog.txt | tail -2 | cut -c12-120
done
rm -f $ROOT/runtime/dev_tilt.flag
(cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0")
