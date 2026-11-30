const $ = (id) => document.getElementById(id);
const rom = $("rom"), own = $("own"), go = $("go"), bar = $("bar"), status = $("status"), log = $("log"), logwrap = $("logwrap"), result = $("result");

function refresh() { go.disabled = !(rom.files.length && own.checked); }
rom.addEventListener("change", refresh);
own.addEventListener("change", refresh);

function setStatus(text, cls = "") { status.textContent = text; status.className = cls; }
function addLog(line) { log.textContent += line + "\n"; log.scrollTop = log.scrollHeight; }

let worker = null;
go.addEventListener("click", async () => {
  const file = rom.files[0];
  if (!file) return;
  if (file.size !== 1048576) {
    setStatus(`That file is ${file.size.toLocaleString()} bytes; the supported ROM is exactly 1,048,576 bytes.`, "err");
    return;
  }
  go.disabled = true; rom.disabled = true; own.disabled = true;
  result.classList.remove("show");
  log.textContent = ""; logwrap.hidden = false; bar.hidden = false; bar.value = 0;
  setStatus("Starting…");
  const bytes = await file.arrayBuffer();
  worker = new Worker("worker.mjs", { type: "module" });
  worker.onmessage = (e) => {
    const m = e.data;
    if (m.type === "progress") { bar.value = m.fraction; setStatus(m.message + "…"); }
    else if (m.type === "log") { addLog(m.line); }
    else if (m.type === "error") {
      setStatus(m.message, "err"); bar.hidden = true; go.disabled = false; rom.disabled = false; own.disabled = false; worker.terminate();
    } else if (m.type === "done") {
      bar.value = 1; setStatus("Done. Your files are ready.", "ok");
      const url = URL.createObjectURL(m.blob);
      $("dl").href = url;
      $("size").textContent = (m.blob.size / 1048576).toFixed(0) + " MB, " + m.count + " files";
      result.classList.add("show");
      go.disabled = false; rom.disabled = false; own.disabled = false; worker.terminate();
    }
  };
  worker.onerror = (e) => { setStatus("The builder crashed: " + (e.message || "unknown error") + ". Try a desktop browser with more free memory.", "err"); bar.hidden = true; go.disabled = false; rom.disabled = false; own.disabled = false; };
  worker.postMessage({ rom: bytes, skipAudio: $("noaudio").checked }, [bytes]);
});
