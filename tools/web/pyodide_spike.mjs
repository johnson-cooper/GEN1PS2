import { loadPyodide } from "pyodide";
import fs from "fs"; import path from "path";
// Feasibility spike: run the upstream ROM image/table decoder under Pyodide (Python + Pillow in WebAssembly), entirely in memory.
// Usage: npm i pyodide@0.27.7 && node pyodide_spike.mjs <upstream>/tools <rom.gb> <out_dir>
const T = process.argv[2], ROM = process.argv[3], OUT = process.argv[4];
const py = await loadPyodide();
await py.loadPackage("pillow");
const mk = (p) => { try { py.FS.mkdirTree(p); } catch (e) {} };
function copyTree(src, dst) { mk(dst); for (const e of fs.readdirSync(src, { withFileTypes: true })) {
  if (e.name === "__pycache__") continue;
  if (e.isDirectory()) copyTree(path.join(src, e.name), dst + "/" + e.name);
  else py.FS.writeFile(dst + "/" + e.name, fs.readFileSync(path.join(src, e.name))); } }
mk("/tools"); 
for (const f of ["build_rom_data.py", "rom_data.py", "rom_manifest.json"]) py.FS.writeFile("/tools/" + f, fs.readFileSync(T + "/" + f));
copyTree(T + "/extract", "/tools/extract");
py.FS.writeFile("/rom.gb", fs.readFileSync(ROM));
const t0 = Date.now();
py.runPython(`
import sys, runpy
sys.path.insert(0, "/tools")
sys.argv = ["build_rom_data.py", "--rom", "/rom.gb", "--out", "/out/data", "--assets", "/out/assets"]
try:
    runpy.run_path("/tools/build_rom_data.py", run_name="__main__")
except SystemExit as e:
    print("exit", e.code)
`);
console.log("seconds", (Date.now() - t0) / 1000);
function walk(p, o = []) { for (const n of py.FS.readdir(p)) { if (n === "." || n === "..") continue; const f = p + "/" + n; const st = py.FS.stat(f); if (py.FS.isDir(st.mode)) walk(f, o); else o.push([f, st.size]); } return o; }
const files = walk("/out");
console.log("files", files.length, "bytes", files.reduce((a, b) => a + b[1], 0));
// write out for comparison
for (const [f] of files) { const dst = OUT + f.slice(4); fs.mkdirSync(path.dirname(dst), { recursive: true }); fs.writeFileSync(dst, py.FS.readFile(f)); }
