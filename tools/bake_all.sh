#!/bin/bash
# Bake every map's elevation data: runs the game in PCSX2 in chunks (restarting between them) and rebuilds the .bin files from each log.
# Usage: tools/bake_all.sh [chunk size]
cd /e/ps2gen1recomp || exit 1
CH=${1:-20}
LOG="/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64/logs/emulog.txt"
mkdir -p bake/elev   # keeps files from earlier runs
printf '300 2' > runtime/dev_tilt.flag
start=${2:-1}
while [ $start -le 224 ]; do
  printf "$start $CH" > runtime/bake.flag
  powershell -Command "Get-Process pcsx2-qt -ErrorAction SilentlyContinue | Stop-Process -Force" ; sleep 3; rm -f "$LOG"
  powershell -Command "Start-Process 'E:\PCSX2-MCP-v1.0.0-win64\PCSX2-MCP-v1.0.0-win64\pcsx2-qt.exe' -ArgumentList '-elf','E:\ps2gen1recomp\build\bin\pokered.elf'"
  t=0; until grep -q "bake: done" "$LOG" 2>/dev/null || [ $t -ge 300 ]; do sleep 3; t=$((t+3)); done
  echo "chunk $start: waited ${t}s, $(grep -c 'bake: map' "$LOG") maps, oom=$(grep -c 'not enough memory' "$LOG")"
  build/host/lua54f.exe tools/bake_extract.lua "$LOG" bake
  start=$((start+CH))
done
powershell -Command "Get-Process pcsx2-qt -ErrorAction SilentlyContinue | Stop-Process -Force"
rm -f runtime/bake.flag runtime/dev_tilt.flag
echo "bake finished: $(ls bake/elev | wc -l) files"
