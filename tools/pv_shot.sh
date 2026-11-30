#!/bin/bash
# Dev: boot PCSX2 at MAP X Y (tilt level 2), capture a PNG. Usage: tools/pv_shot.sh MAP X Y out.png [extra wait s]
# Refuses to run while a bake script is active (it owns runtime/bake.flag and PCSX2).
cd /e/ps2gen1recomp || exit 1
if powershell -c "(Get-CimInstance Win32_Process | ? { \$_.CommandLine -match '[b]ake_all.sh' }).Count" | grep -q '^[1-9]'; then echo "bake_all running"; exit 2; fi
rm -f runtime/bake.flag
printf '300 %s' "${PV_LEVEL:-2}" > runtime/dev_tilt.flag; printf '%s %s %s' "$1" "$2" "$3" > runtime/dev_map.flag; printf '%s' "${PV_STATS:-stats}" > runtime/stats.flag
E=/e/PCSX2-MCP-v1.0.0-win64/PCSX2-MCP-v1.0.0-win64
powershell -c "Get-Process pcsx2-qt -ErrorAction SilentlyContinue | Stop-Process -Force"; sleep 2; rm -f $E/logs/emulog.txt
(cd $E && nohup ./pcsx2-qt.exe -elf 'E:\ps2gen1recomp\build\bin\pokered.elf' >/dev/null 2>&1 &)
t=0; until grep -a -q "dev: warp" $E/logs/emulog.txt 2>/dev/null || grep -a -q "TLB Miss" $E/logs/emulog.txt 2>/dev/null || [ $t -ge 150 ]; do sleep 3; t=$((t+3)); done
sleep ${5:-20}
powershell -File tools/capture_pcsx2.ps1 -Out "$4"
grep -a "frame period" $E/logs/emulog.txt | tail -1
powershell -c "Get-Process pcsx2-qt -ErrorAction SilentlyContinue | Stop-Process -Force"
rm -f runtime/dev_tilt.flag runtime/dev_map.flag runtime/stats.flag
