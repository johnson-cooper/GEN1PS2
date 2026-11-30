#!/bin/bash
# Builds web/dist/lua.js + lua.wasm (the PS2-format Lua for the browser). Needs the Emscripten SDK on PATH (source emsdk_env.sh).
set -e
cd "$(dirname "$0")/.."
mkdir -p web/dist
SRCS=$(ls vendor/lua/*.c | grep -v -E '/(lua|luac)\.c$')
emcc -O2 -Ivendor/lua $SRCS web/lua_web.c -o web/dist/lua.js \
  -sMODULARIZE=1 -sEXPORT_ES6=1 -sEXPORT_NAME=createLua -sINVOKE_RUN=0 -sEXIT_RUNTIME=0 \
  -sALLOW_MEMORY_GROWTH=1 -sINITIAL_MEMORY=134217728 -sMAXIMUM_MEMORY=2147483648 \
  -sEXPORTED_FUNCTIONS=_main -sEXPORTED_RUNTIME_METHODS=callMain,FS,ENV -sFORCE_FILESYSTEM=1 \
  -sENVIRONMENT=web,worker,node -sSTACK_SIZE=1048576
ls -la web/dist
