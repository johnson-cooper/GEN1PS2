# Windows build of web/dist/lua.js + lua.wasm. Needs the Emscripten SDK: . <emsdk>\emsdk_env.ps1 first.
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot -Parent)
New-Item -ItemType Directory -Force web/dist | Out-Null
$srcs = Get-ChildItem vendor/lua/*.c | Where-Object { $_.Name -notin "lua.c", "luac.c" } | ForEach-Object { "vendor/lua/" + $_.Name }
$flags = @("-O2", "-Ivendor/lua") + $srcs + @("web/lua_web.c", "-o", "web/dist/lua.js",
  "-sMODULARIZE=1", "-sEXPORT_ES6=1", "-sEXPORT_NAME=createLua", "-sINVOKE_RUN=0", "-sEXIT_RUNTIME=0",
  "-sALLOW_MEMORY_GROWTH=1", "-sINITIAL_MEMORY=134217728", "-sMAXIMUM_MEMORY=2147483648",
  "-sEXPORTED_FUNCTIONS=_main", "-sEXPORTED_RUNTIME_METHODS=callMain,FS,ENV", "-sFORCE_FILESYSTEM=1",
  "-sENVIRONMENT=web,worker,node", "-sSTACK_SIZE=1048576")
& emcc @flags
if ($LASTEXITCODE -ne 0) { throw "emcc failed" }
Get-ChildItem web/dist | Select-Object Name, Length
