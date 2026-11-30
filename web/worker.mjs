// Browser worker: runs the whole game-data pipeline off the main thread.
import { buildGame, zipFiles } from "./pipeline.mjs";
import * as fflate from "https://cdn.jsdelivr.net/npm/fflate@0.8.2/esm/browser.js";
import { loadPyodide } from "https://cdn.jsdelivr.net/pyodide/v0.27.7/full/pyodide.mjs";
import createLua from "./dist/lua.js";

const sha1 = async (bytes) => [...new Uint8Array(await crypto.subtle.digest("SHA-1", bytes))].map((b) => b.toString(16).padStart(2, "0")).join("");

self.onmessage = async (e) => {
  const { rom, skipAudio } = e.data;
  const post = (type, extra) => self.postMessage({ type, ...extra });
  try {
    post("progress", { fraction: 0, message: "Downloading the game package" });
    const res = await fetch("release/gen1ps2-release.zip");
    if (!res.ok) throw new Error("could not download the game package (" + res.status + ")");
    const release = await res.arrayBuffer();
    const files = await buildGame({
      rom, release, skipAudio,
      deps: { fflate, loadPyodide, createLua, sha1 },
      log: (line) => post("log", { line }),
      progress: (fraction, message) => post("progress", { fraction, message }),
    });
    post("progress", { fraction: 0.97, message: "Creating the zip" });
    const chunks = await zipFiles(fflate, files);
    post("done", { blob: new Blob(chunks, { type: "application/zip" }), count: files.size });
  } catch (err) {
    post("error", { message: String((err && err.message) || err) });
  }
};
