// Runs the browser pipeline under Node and writes the result to a folder, for comparison with tools/gen1ps2.py output.
// Usage: node test_node.mjs <release.zip> <rom.gb> <out_dir> [--skip-audio]
import fs from "fs"; import path from "path"; import crypto from "crypto";
import * as fflate from "fflate";
import { loadPyodide } from "pyodide";
import createLua from "./dist/lua.js";
import { buildGame, zipFiles } from "./pipeline.mjs";
const [releaseZip, romPath, outDir] = process.argv.slice(2);
const skipAudio = process.argv.includes("--skip-audio");
const t0 = Date.now();
const files = await buildGame({
  rom: fs.readFileSync(romPath), release: fs.readFileSync(releaseZip),
  deps: { fflate, loadPyodide, createLua, sha1: (b) => crypto.createHash("sha1").update(b).digest("hex") },
  log: (l) => { if (!/^(music|sfx|cry|wrote|\[info\])/.test(l)) console.log(l); },
  progress: (f, msg) => console.log(`[${(f * 100).toFixed(0)}%] ${msg}`),
  skipAudio,
});
for (const [name, bytes] of files) { const p = path.join(outDir, name); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, bytes); }
const chunks = await zipFiles(fflate, files);
console.log(`done: ${files.size} files, zip ${(chunks.reduce((a, c) => a + c.length, 0) / 1048576).toFixed(1)} MB, ${((Date.now() - t0) / 1000).toFixed(0)} s`);
