#!/usr/bin/env python3
"""gen1ps2: command-line tool for the PS2 port of Pokemon Red.

  gen1ps2.py build --rom "Pokemon Red.gb" [--out DIR]   build the game data from YOUR OWN ROM and assemble a USB-ready folder
  gen1ps2.py verify "Pokemon Red.gb"                      check that a ROM is the supported dump
  gen1ps2.py mods list                                    list the recommended mods, their licences and download links
  gen1ps2.py mods install NAME [NAME...] | --all          download mods from their authors' repositories and apply the PS2 patches

The generated data is derived from your ROM: keep it private, never upload it. Nothing here downloads the ROM or game data.
Requirements: Python 3.8+, Pillow (pip install pillow). A C compiler is only needed if no prebuilt tools/bin/lua54f is present.
"""
import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RED_SHA1 = "ea9bcae617fdf159b045185467ae58b2e4a48b9a"
APP_REL = Path("APPS") / "GME_gen1ps2"   # the app folder inside the release (PS2 launcher layout)
GAME = ROOT / APP_REL if (ROOT / APP_REL / "runtime").is_dir() else ROOT   # where the game files live
IS_WIN = os.name == "nt"
EXE = ".exe" if IS_WIN else ""

# ---------------------------------------------------------------- mods
# repo + commit are the versions the PS2 patches were made and tested against.
MODS = {
    "ps2-3d-world":  dict(bundled=True, license="project's own", note="3D World (PS2). Shipped in the release."),
    "ps2-3d-characters": dict(bundled=True, license="project's own", note="3D Characters (PS2). Shipped in the release."),
    "ps2-strategy-guide": dict(bundled=True, license="MIT", note="In-game strategy guide. Shipped in the release."),
    "gen1recomp-damage-numbers": dict(bundled=True, license="MIT", repo="eduardocalafell/gen1recomp-damage-numbers",
                                      commit="68714d34b8fa9d91f0e294911d5f9af9be982549", tag="v0.4.0",
                                      note="Code only. Shipped in the release."),
    "gen1recomp-shiny-pokemon": dict(bundled=True, license="MIT", repo="masterwebx/gen1recomp-shiny-pokemon",
                                     commit="2141b2ed35f4261d7306d8bb4d66a8c50e87125f", tag="v1.0.8",
                                     note="Code only. Shipped in the release."),
    "Gen1WildQOL": dict(bundled=False, license="MIT code; bundles Pokemon sprite artwork", repo="wild1walker/Gen1WildQOL",
                        commit="95c5b8fbdb2a9174d3df0833b5b4e39742298ded", tag="v1.35.0", patch="Gen1WildQOL-ps2.patch",
                        note="Needs patches/Gen1WildQOL-ps2.patch (applied automatically by 'mods install')."),
    "Gen1WildUI": dict(bundled=False, license="MIT code; bundles Pokemon item/backdrop artwork", repo="wild1walker/Gen1WildUI",
                       commit="28316cc61241750199cdaf234feec5246ebd3ebc", tag="v1.44.0 (manifest)",
                       note="Works unpatched."),
    "gen1recomp-dialogue-portraits": dict(bundled=False, license="no licence stated by the author", repo="Nezara/gen1recomp-dialogue-portraits",
                                          commit="421a125d8dded6f4046e80dbac99b36ad0b2abd0", tag="1.1.0 (manifest)",
                                          note="Works unpatched."),
    "gen1recomp-groovy-palette-frames": dict(bundled=False, license="MIT code + separate art licence (LICENSE-ART.md)", repo="MadeinTaly/gen1recomp-groovy-palette-frames",
                                             commit="c51bf2dd162ab8dd0660c65853de466073b9a001", tag="v0.8.0-beta.2",
                                             note="Works unpatched. Read LICENSE-ART.md."),
    "nuzlocke": dict(bundled=False, license="no licence stated by the author", repo="bryanthaboi/nuzlocke",
                     commit="aa50982ea2c51c9adada80e4e584e923a8729730", tag="2.0.0-beta.29.3.0 (manifest)",
                     note="Works unpatched. Optional controller-friendly menu edit: see docs/MODS.md."),
}


def log(msg):
    print(msg, flush=True)


def die(msg):
    print("error: " + msg, file=sys.stderr)
    sys.exit(1)


def sha1_of(path):
    h = hashlib.sha1()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def check_rom(path):
    path = Path(path)
    if not path.is_file():
        die("ROM not found: %s" % path)
    digest = sha1_of(path)
    if digest != RED_SHA1:
        die("this ROM's SHA-1 is %s, expected %s (Pokemon Red, USA/Europe, SGB Enhanced). Other dumps are not supported."
            % (digest, RED_SHA1))
    return path.resolve()


# ---------------------------------------------------------------- tool discovery
def find_lua():
    """Host Lua with the PS2 number format (64-bit int, 32-bit float): its bytecode must match the console interpreter."""
    for cand in (ROOT / "tools" / "bin" / ("lua54f" + EXE), ROOT / "build" / "host" / ("lua54f" + EXE)):
        if cand.is_file():
            return cand
    src = None
    for d in (ROOT / "tools" / "vendor_lua", ROOT / "vendor" / "lua"):
        if d.is_dir():
            src = d
            break
    if src is None:
        die("no host Lua found (tools/bin/lua54f) and no Lua sources to build one from")
    cc = shutil.which("gcc") or shutil.which("cc") or shutil.which("clang")
    if not cc:
        die("no host Lua found and no C compiler available to build one (install gcc/clang, or use a release that ships tools/bin/lua54f)")
    lua_c = ROOT / "tools" / "host" / "lua.c"
    if not lua_c.is_file():
        lua_c = src / "lua.c"
    out = ROOT / "tools" / "bin" / ("lua54f" + EXE)
    out.parent.mkdir(parents=True, exist_ok=True)
    srcs = [str(p) for p in sorted(src.glob("*.c")) if p.name not in ("lua.c", "luac.c")] + [str(lua_c)]
    cmd = [cc, "-O2", "-I" + str(src), "-o", str(out)] + srcs
    if not IS_WIN:
        cmd += ["-lm", "-ldl", "-DLUA_USE_POSIX", "-DLUA_USE_DLOPEN"]
    log("building host Lua: " + " ".join(cmd[:4]) + " ...")
    if subprocess.call(cmd) != 0:
        die("could not build the host Lua")
    return out


def find_decoder():
    for cand in (ROOT / "tools" / "rom" / "build_rom_data.py", ROOT / "upstream" / "tools" / "build_rom_data.py"):
        if cand.is_file():
            return cand
    die("ROM decoder (build_rom_data.py) not found")


def run(cmd, cwd=None, env=None):
    e = dict(os.environ)
    if env:
        e.update(env)
    r = subprocess.run([str(c) for c in cmd], cwd=str(cwd) if cwd else None, env=e)
    if r.returncode != 0:
        die("step failed: " + " ".join(str(c) for c in cmd[:3]))


# ---------------------------------------------------------------- build
PAYLOAD_SKIP = {"tools", "bake", ".git", "dist", "dist_release", "build", "refs", "docs", "patches", "_work", "MANIFEST.txt"}


def copy_payload(dst):
    dst.mkdir(parents=True, exist_ok=True)
    for entry in ROOT.iterdir():
        if entry.name in PAYLOAD_SKIP or entry.name.startswith("."):
            continue
        target = dst / entry.name
        if entry.is_dir():
            shutil.copytree(entry, target, dirs_exist_ok=True, ignore=shutil.ignore_patterns(".git", ".github", "__pycache__"))
        elif entry.suffix.lower() not in (".gb", ".gbc", ".sav", ".zip"):
            shutil.copy2(entry, target)


def cmd_build(args):
    rom = check_rom(args.rom)
    try:
        import PIL  # noqa: F401
    except ImportError:
        die("Pillow is required: pip install pillow")
    if not (GAME / "upstream" / "src").is_dir():
        die("%s has no upstream/src (run this from an unpacked release or the port checkout)" % GAME)
    lua = find_lua()
    decoder = find_decoder()
    out = Path(args.out).resolve() if args.out else ROOT
    if args.out:
        if out == ROOT or ROOT in out.parents:
            die("--out must be outside the release folder")
        log("[0/5] assembling %s" % out)
        copy_payload(out)
    out = out / APP_REL if GAME != ROOT else out   # all game files below live in the app folder
    top = out.parents[1] if GAME != ROOT else out
    up = out / "upstream"
    data, assets = up / "data" / "generated", up / "assets" / "generated"
    work = Path(tempfile.mkdtemp(prefix="gen1ps2_"))
    try:
        data.mkdir(parents=True, exist_ok=True)
        assets.mkdir(parents=True, exist_ok=True)

        log("[1/5] decoding graphics and base tables")
        run([sys.executable, decoder, "--rom", rom, "--out", data, "--assets", assets])

        manifest = up / "tools" / "rom_manifest.json"   # the Lua extractor reads it relative to upstream/
        if not manifest.is_file():
            manifest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(decoder.parent / "rom_manifest.json", manifest)

        log("[2/5] decoding text labels and audio programs")
        run([lua, ROOT / "tools" / "host" / "extract_lua.lua", rom, work / "lua"], cwd=up)
        shutil.copytree(work / "lua" / "data" / "generated", data, dirs_exist_ok=True)
        shutil.copytree(work / "lua" / "assets" / "generated", assets, dirs_exist_ok=True)

        log("[3/5] precompiling the data tables for the PS2 interpreter")
        run([lua, ROOT / "tools" / "ps2_asset_packer" / "bytecode_pack.lua", work / "bytecode"], cwd=up)
        shutil.copytree(work / "bytecode" / "data" / "generated", out / "bytecode" / "data" / "generated", dirs_exist_ok=True)

        if args.skip_audio:
            log("[4/5] skipping audio (--skip-audio): the game will have no sound")
        else:
            log("[4/5] rendering music, effects and cries (several minutes)")
            run([lua, ROOT / "tools" / "ps2_asset_packer" / "render_audio.lua", out / "audio_pcm"], cwd=up,
                env={"POKEPORT_AUDIO_RATE": str(args.audio_rate)})
    finally:
        shutil.rmtree(work, ignore_errors=True)
    (out / "saves").mkdir(exist_ok=True)
    marker = out / "audio_pcm" / "PUT_YOUR_GAME_DATA_HERE.txt"
    if marker.exists():
        marker.unlink()
    n = sum(1 for _ in out.rglob("*") if _.is_file())
    log("[5/5] done: %s (%d files)" % (out, n))
    log("Copy APPS/GME_gen1ps2 (from %s) to a FAT32/exFAT USB drive or MMCE card and run gen1ps2.ELF. Keep it private: it contains data from your ROM." % top)


def cmd_verify(args):
    check_rom(args.rom)
    log("OK: Pokemon Red (USA/Europe) SGB Enhanced, SHA-1 %s" % RED_SHA1)


# ---------------------------------------------------------------- mods
def cmd_mods(args):
    if args.action == "list" or not args.names and not args.all:
        log("%-34s %-44s %s" % ("mod", "licence", "source (pinned commit the patches were made against)"))
        for name, m in MODS.items():
            src = "included in the release" if m["bundled"] and "repo" not in m else (
                ("included; upstream " if m["bundled"] else "") + "https://github.com/%s/tree/%s" % (m["repo"], m["commit"]))
            log("%-34s %-44s %s" % (name, m["license"], src))
            log("%-34s %s" % ("", m["note"]))
        log("\nInstall with: gen1ps2.py mods install NAME [NAME...]   (downloads from the author's repository; see docs/MODS.md)")
        return
    names = [n for n, m in MODS.items() if not m["bundled"]] if args.all else args.names
    for name in names:
        m = MODS.get(name)
        if not m or "repo" not in m:
            die("unknown or bundled mod: %s" % name)
        dest = Path(args.dir) / name if args.dir else GAME / "mods" / name
        if dest.exists() and not args.force:
            log("%s: already present at %s (use --force to replace)" % (name, dest))
            continue
        url = "https://github.com/%s/archive/%s.zip" % (m["repo"], m["commit"])
        log("%s: downloading %s" % (name, url))
        tmp = Path(tempfile.mkdtemp(prefix="gen1ps2_mod_"))
        try:
            zpath = tmp / "mod.zip"
            req = urllib.request.Request(url, headers={"User-Agent": "gen1ps2"})
            with urllib.request.urlopen(req) as r, open(zpath, "wb") as f:
                shutil.copyfileobj(r, f)
            with zipfile.ZipFile(zpath) as z:
                z.extractall(tmp / "x")
            top = next((tmp / "x").iterdir())
            if dest.exists():
                shutil.rmtree(dest)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(top, dest, ignore=shutil.ignore_patterns(".git", ".github"))
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
        if m.get("patch"):
            patch = ROOT / "patches" / m["patch"]
            if not patch.is_file():
                die("patch file missing: %s" % patch)
            git = shutil.which("git")
            if not git:
                die("git is needed to apply %s: run  git -C \"%s\" apply --ignore-whitespace \"%s\"" % (m["patch"], dest, patch))
            if subprocess.call([git, "-C", str(dest), "apply", "--ignore-whitespace", str(patch)]) != 0:
                die("%s did not apply cleanly to %s (wrong version?)" % (m["patch"], name))
            log("%s: applied %s" % (name, m["patch"]))
        log("%s: installed to %s (licence: %s)" % (name, dest, m["license"]))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build", help="build the game data from your ROM")
    b.add_argument("--rom", required=True)
    b.add_argument("--out", help="write a separate USB-ready folder here (default: in place)")
    b.add_argument("--audio-rate", type=int, default=22050)
    b.add_argument("--skip-audio", action="store_true")
    b.set_defaults(fn=cmd_build)
    v = sub.add_parser("verify", help="check a ROM")
    v.add_argument("rom")
    v.set_defaults(fn=cmd_verify)
    m = sub.add_parser("mods", help="list or install recommended mods")
    m.add_argument("action", nargs="?", default="list", choices=["list", "install"])
    m.add_argument("names", nargs="*")
    m.add_argument("--all", action="store_true", help="install every non-bundled mod")
    m.add_argument("--dir", help="mods folder (default: <release>/mods)")
    m.add_argument("--force", action="store_true")
    m.set_defaults(fn=cmd_mods)
    args = p.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
