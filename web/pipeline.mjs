// The game-data builder, shared by the browser worker (worker.mjs) and the Node test (test_node.mjs).
// Everything happens in memory; the ROM and the output never leave the machine. Dependencies are injected so this file has no imports:
//   deps.fflate        fflate (unzipSync)
//   deps.loadPyodide   Pyodide loader (Python + Pillow in WebAssembly): runs the upstream ROM decoder
//   deps.createLua     our PS2-format Lua compiled to WebAssembly (web/dist/lua.js)
//   deps.sha1(bytes)   -> hex string
export const RED_SHA1 = "ea9bcae617fdf159b045185467ae58b2e4a48b9a";
export const APP = "APPS/GME_gen1ps2/";
const SKIP_TOP = ["tools/", "docs/", "patches/"];                 // toolkit files stay out of what the player receives
const SKIP_FILES = new Set(["MANIFEST.txt", APP + "audio_pcm/PUT_YOUR_GAME_DATA_HERE.txt"]);

function mkdirp(FS, dir) {
  let cur = "";
  for (const part of dir.split("/").filter(Boolean)) {
    cur += "/" + part;
    try { FS.mkdir(cur); } catch (e) { /* exists */ }
  }
}
function put(FS, path, bytes) {
  mkdirp(FS, path.slice(0, path.lastIndexOf("/")));
  FS.writeFile(path, bytes);
}
function walk(FS, dir, out = [], base = dir) {
  for (const name of FS.readdir(dir)) {
    if (name === "." || name === "..") continue;
    const p = dir + "/" + name;
    if (FS.isDir(FS.stat(p).mode)) walk(FS, p, out, base);
    else out.push(p.slice(base.length + 1));
  }
  return out;
}

export async function buildGame({ rom, release, deps, log = () => {}, progress = () => {}, audioRate = 22050, skipAudio = false }) {
  const { fflate, loadPyodide, createLua } = deps;
  const romBytes = new Uint8Array(rom);

  progress(0.01, "Checking the ROM");
  const sha = await deps.sha1(romBytes);
  if (sha !== RED_SHA1) {
    throw new Error(`This ROM's SHA-1 is ${sha}. Expected ${RED_SHA1} (Pokémon Red, USA/Europe, SGB Enhanced). Other versions and dumps are not supported.`);
  }

  progress(0.03, "Unpacking the game package");
  const pkg = fflate.unzipSync(new Uint8Array(release));
  const need = ["tools/rom/build_rom_data.py", "tools/host/extract_lua.lua", APP + "upstream/src/core/Data.lua"];
  for (const n of need) if (!pkg[n]) throw new Error("the game package is missing " + n);

  // ---- 1. graphics and base tables (Python / Pillow under Pyodide) ----
  progress(0.06, "Loading Python");
  const py = await loadPyodide();
  await py.loadPackage("pillow");
  for (const [name, bytes] of Object.entries(pkg)) {
    if (name.startsWith("tools/rom/") && !name.endsWith("/")) put(py.FS, "/" + name, bytes);
  }
  put(py.FS, "/rom.gb", romBytes);
  progress(0.12, "Decoding graphics and tables");
  py.runPython(`
import sys, runpy
sys.path.insert(0, "/tools/rom")
sys.argv = ["build_rom_data.py", "--rom", "/rom.gb", "--out", "/out/data", "--assets", "/out/assets"]
try:
    runpy.run_path("/tools/rom/build_rom_data.py", run_name="__main__")
except SystemExit as e:
    if e.code not in (0, None): raise
`);
  const gen = new Map();   // path under APP -> bytes
  const pyData = walk(py.FS, "/out/data"), pyAssets = walk(py.FS, "/out/assets");
  for (const f of pyData) gen.set("upstream/data/generated/" + f, py.FS.readFile("/out/data/" + f));
  for (const f of pyAssets) gen.set("upstream/assets/generated/" + f, py.FS.readFile("/out/assets/" + f));
  log(`graphics and tables: ${pyData.length} + ${pyAssets.length} files`);

  // ---- 2..4. Lua steps (text labels, bytecode, audio) ----
  progress(0.2, "Loading Lua");
  const lines = [];
  const L = await createLua({
    print: (t) => { lines.push(t); log(t); },
    printErr: (t) => { lines.push(t); log(t); },
    preRun: [(m) => { m.ENV.POKEPORT_AUDIO_RATE = String(audioRate); }],
  });
  const FS = L.FS;
  const GAME = "/game/";
  for (const [name, bytes] of Object.entries(pkg)) {
    if (name.endsWith("/")) continue;
    if (name.startsWith(APP + "upstream/src/") || name.startsWith(APP + "upstream/data/") || name.startsWith(APP + "upstream/tests/") ||
        name.startsWith(APP + "runtime/compat51.lua") || name.startsWith("tools/host/") || name.startsWith("tools/ps2_asset_packer/")) {
      const dst = name.startsWith("tools/") ? "/" + name : GAME + name.slice(APP.length);
      put(FS, dst, bytes);
    }
  }
  put(FS, "/game/upstream/tools/rom_manifest.json", pkg["tools/rom/rom_manifest.json"]);
  put(FS, "/rom.gb", romBytes);
  for (const [p, bytes] of gen) put(FS, GAME + p, bytes);

  const run = (script, args, label) => {
    FS.chdir("/game/upstream");
    const code = L.callMain([script, ...args]);
    if (code) throw new Error(`${label} failed (exit ${code}); last output: ${lines.slice(-4).join(" | ")}`);
  };

  progress(0.22, "Decoding text labels and audio programs");
  run("/tools/host/extract_lua.lua", ["/rom.gb", "/tmp/lua"], "extract_lua");
  for (const f of walk(FS, "/tmp/lua/data/generated")) gen.set("upstream/data/generated/" + f, FS.readFile("/tmp/lua/data/generated/" + f));
  for (const f of walk(FS, "/tmp/lua/assets/generated")) gen.set("upstream/assets/generated/" + f, FS.readFile("/tmp/lua/assets/generated/" + f));
  for (const [p, bytes] of gen) if (p.startsWith("upstream/")) put(FS, GAME + p, bytes);   // the packers read the merged tables

  progress(0.3, "Precompiling tables for the PS2");
  run("/tools/ps2_asset_packer/bytecode_pack.lua", ["/tmp/bc"], "bytecode_pack");
  for (const f of walk(FS, "/tmp/bc/data/generated")) gen.set("bytecode/data/generated/" + f, FS.readFile("/tmp/bc/data/generated/" + f));

  if (skipAudio) {
    log("audio skipped: the game will have no sound");
  } else {
    progress(0.35, "Rendering music, effects and cries (several minutes)");
    run("/tools/ps2_asset_packer/render_audio.lua", ["/game/audio_pcm"], "render_audio");
    for (const f of walk(FS, "/game/audio_pcm")) gen.set("audio_pcm/" + f, FS.readFile("/game/audio_pcm/" + f));
  }

  // ---- assemble: release payload + generated data ----
  progress(0.95, "Assembling the folder");
  const out = new Map();
  for (const [name, bytes] of Object.entries(pkg)) {
    if (name.endsWith("/") || SKIP_FILES.has(name) || SKIP_TOP.some((t) => name.startsWith(t))) continue;
    out.set(name, bytes);
  }
  for (const [p, bytes] of gen) out.set(APP + p, bytes);
  return out;
}

// Streams the files into a zip without building one giant buffer. Returns an array of Uint8Array chunks (for new Blob(chunks)).
export function zipFiles(fflate, files, onProgress = () => {}) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    const zip = new fflate.Zip((err, chunk, final) => {
      if (err) return reject(err);
      chunks.push(chunk);
      if (final) resolve(chunks);
    });
    const names = [...files.keys()].sort();
    let i = 0;
    for (const name of names) {
      const bytes = files.get(name);
      const stored = /\.(png|pcm)$/i.test(name) && bytes.length > 4096;   // PNG is already compressed; PCM is big and the zip is only a transport
      const f = stored ? new fflate.ZipPassThrough(name) : new fflate.ZipDeflate(name, { level: 6 });
      zip.add(f);
      f.push(bytes, true);
      if (++i % 200 === 0) onProgress(i / names.length);
    }
    zip.end();
  });
}
