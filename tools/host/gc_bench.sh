#!/bin/bash
# GC-mode benchmark: boots the autopilot with all installed mods per mode and prints heap/frame-time lines. Usage: gc_bench.sh <mode>...
ROOT=/e/ps2gen1recomp; PCSX=/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64
for m in "$@"; do
  if [ "$m" = "default" ]; then rm -f $ROOT/runtime/gc.mode; else echo "$m" > $ROOT/runtime/gc.mode; fi
  (cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0; Start-Sleep 3; Start-Process .\pcsx2-qt.exe -ArgumentList '-elf','E:\ps2gen1recomp\build\bin\pokered.elf'; Start-Sleep 60")
  echo "== $m"; grep -a -E "GC:|EE heap|avg ms" $PCSX/logs/emulog.txt | tail -4 | cut -c1-200
done
rm -f $ROOT/runtime/gc.mode
(cd $PCSX && powershell -c "Stop-Process -Name pcsx2-qt -Force -EA 0"); echo done
