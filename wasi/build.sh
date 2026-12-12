#!/bin/bash
# Build a Lua script into a wasm32-wasip1 module with wasi-sdk (experimental).
#
#   WASI_SDK_PATH=/path/to/wasi-sdk wasi/build.sh script.lua [out.wasm]
#   SHIM=shim.cpp WASI_SDK_PATH=... wasi/build.sh handler.lua [out.wasm]   # supply main() yourself (see below)
#   wasi/build.sh main.lua lib.lua other.lua [out.wasm]               # several files: the first runs, the rest are require()able
#
# Needs a wasi-sdk release that ships the exception-handling libc++ ("eh" variant)
# and a clx binary (build/clx, or CLX=/path/to/clx). Run the result with
#   wasmtime -W exceptions=y out.wasm      or      viceroy run out.wasm
#
# WASI_CACHE=<dir> reuses the compiled runtime between builds; MODULES=a,b overrides the linked std modules.
#
# SHIM=<file.cpp> replaces the generated main(): the scripts are compiled with --static (only luaopen_<name>) and the
# shim is built with -DCLX_ENTRY=luaopen_<first script> and -DCLX_MODULE_LIST=' M(lib, "lib") M(a_b, "a.b")' (an X-macro
# list of the other scripts: C identifier, require() name). A script may be named file.lua=pkg.mod to pick its module name. The Fastly Compute handler shim in fastly/compute-sdk-lua is built this way.
#
# C modules (the Lua 5.5 C API, e.g. lpeg), SHIM builds only: CAPI=1 also builds the C API bridge (src/runtime/luaapi.cpp),
# EXTRA_OBJS="a.o b.o" links the compiled module, and C_MODULES="lpeg" names the modules whose luaopen_<name> the shim
# registers for require() (it is given -DCLX_C_MODULE_LIST=' C(lpeg, "lpeg")' and calls clx::luaapi_c_module_open).
#
# CORO=asyncify (needs binaryen's wasm-opt on PATH, or WASM_OPT=/path, and EH=none) gives real coroutines on WASI:
# the module is built with -DCLX_ASYNCIFY and post-processed with `wasm-opt --asyncify`, which switches stacks by
# unwinding and replaying the wasm call stack. It makes the module larger and slower, so it is opt-in.
# A coroutine costs its stack (default 128 KB) plus an unwind buffer of half that, in linear memory.
#
# Not supported on WASI: coroutines unless CORO=asyncify (coroutine.create raises an error), native modules loaded through package.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK="${WASI_SDK_PATH:?set WASI_SDK_PATH to the wasi-sdk directory}"
CLX="${CLX:-$ROOT/build/clx}"
# arguments: one or more .lua files (the first is the entry script), then an optional output path
LUAS=()
OUT_ARG=
for a in "$@"; do
    case "$a" in
        *.lua|*.lua=*) LUAS+=("$a") ;;
        *) OUT_ARG="$a" ;;
    esac
done
[ "${#LUAS[@]}" -gt 0 ] || { echo "usage: wasi/build.sh script.lua [more.lua[=module.name] ...] [out.wasm]" >&2; exit 2; }
LUA="${LUAS[0]%%=*}"
OUT_ARG="${OUT_ARG:-${LUA%.lua}.wasm}"
OUT="$(cd "$(dirname "$OUT_ARG")" && pwd)/$(basename "$OUT_ARG")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

CXX="$SDK/bin/clang++"
# Exceptions (EH=...): the default "new" emits the exnref encoding that Wasmtime and Viceroy accept (needs -lunwind
# for the EH tag); "legacy" emits the old `try` encoding. Production Fastly Compute accepts neither, so "none"
# links wasi-sdk's no-exceptions libc++: a Lua error (a C++ throw) then aborts the instance and cannot be caught
# (no working pcall/error), but the module deploys.
EH="${EH:-new}"
EH_FLAGS=(-fwasm-exceptions -mllvm -wasm-use-legacy-eh=false)
LIBS=(-lunwind -lwasi-emulated-process-clocks)
case "$EH" in
    legacy) EH_FLAGS=(-fwasm-exceptions) ;;
    none)   EH_FLAGS=(-DCLX_NO_EH); LIBS=(-lwasi-emulated-process-clocks) ;;
esac
# wasm-ld gives the linear-memory stack only 64 KB by default; the runtime keeps stack arrays bigger than that
# (io.read_all has a 64 KB chunk buffer), which silently overran it. 1 MiB is enough for the whole test suite.
LINK_FLAGS=(-Wl,-z,stack-size=1048576)
FLAGS=(--target=wasm32-wasip1 -std=c++20 -O2 -D_WASI_EMULATED_PROCESS_CLOCKS ${EH_FLAGS[@]+"${EH_FLAGS[@]}"} -I"$ROOT/include" -I"$ROOT/src")
# CORO=asyncify: real coroutines through binaryen's asyncify pass (see above)
CORO="${CORO:-}"
MAIN_FLAGS=()
RT_TAG="$EH"
case "$CORO" in
    "") ;;
    asyncify)
        [ "$EH" = none ] || { echo "CORO=asyncify needs EH=none: asyncify cannot instrument wasm exception handling" >&2; exit 2; }
        WASM_OPT="${WASM_OPT:-$(command -v wasm-opt || true)}"
        [ -n "$WASM_OPT" ] && [ -x "$WASM_OPT" ] || { echo "CORO=asyncify needs binaryen's wasm-opt on PATH (or WASM_OPT=/path)" >&2; exit 2; }
        FLAGS+=(-DCLX_ASYNCIFY)
        # the runtime supplies main() and runs the program's under the asyncify root loop
        MAIN_FLAGS=(-Dmain=clx_user_main)
        RT_TAG="$EH-asyncify"
        ;;
    *) echo "unknown CORO=$CORO (expected asyncify)" >&2; exit 2 ;;
esac
MODULES="${MODULES:-string,table,math,utf8,os,io,coroutine,debug}"
RUNTIME=(threads values tables state gc calls openlibs base package math strings table utf8 os io coroutine debug)
[ -z "${CAPI:-}" ] || RUNTIME+=(luaapi)
EXTRA_OBJS_ARR=(${EXTRA_OBJS:-})
CMOD_LIST=""
for m in ${C_MODULES:-}; do CMOD_LIST="$CMOD_LIST C(${m//./_}, \"$m\")"; done

# Runtime objects: with WASI_CACHE=<dir> they are built once per exception mode and reused until a runtime
# source or header changes (tests/run.sh --wasm builds ~90 scripts); otherwise they go in the throwaway work dir.
OBJ="$WORK"
if [ -n "${WASI_CACHE:-}" ]; then
    OBJ="$WASI_CACHE/$RT_TAG"
    mkdir -p "$OBJ"
fi
stale=
for f in "${RUNTIME[@]}"; do
    [ -f "$OBJ/$f.o" ] || stale=1
done
if [ -z "$stale" ] && [ -n "$(find "$ROOT/src/runtime" "$ROOT/include" "$ROOT/wasi/build.sh" -newer "$OBJ/base.o" \( -name '*.cpp' -o -name '*.h' -o -name '*.hpp' -o -name build.sh \) -print -quit)" ]; then
    stale=1
fi
if [ -n "$stale" ]; then
    # build into a private dir and move into place, so concurrent builds never see a half-written object
    TMPOBJ="$(mktemp -d "$OBJ/.build.XXXXXX")"
    for f in "${RUNTIME[@]}"; do
        "$CXX" "${FLAGS[@]}" -c "$ROOT/src/runtime/$f.cpp" -o "$TMPOBJ/$f.o" &
    done
    wait
    for f in "${RUNTIME[@]}"; do [ -f "$TMPOBJ/$f.o" ] || { echo "runtime build failed: $f" >&2; exit 1; }; done
    mv -f "$TMPOBJ"/*.o "$OBJ"/
    rmdir "$TMPOBJ"
fi
RT_OBJS=()
for f in "${RUNTIME[@]}"; do RT_OBJS+=("$OBJ/$f.o"); done

# CORO=asyncify: instrument the linked module. The two functions asyncify must treat specially are found by the
# asyncify import each calls (wasm-ld leaves no names): the root loop calls stop_unwind (asyncify must not
# instrument it) and the switch calls start_unwind (asyncify must instrument it, and so everything above it).
callers_of() { # <import base name> <wat file>: the comma-separated functions calling that asyncify import
    local base="$1" wat="$2" imp
    imp="$(awk -v b="$base" '/\(import "asyncify" /{ if (index($0, "\"" b "\"")) { match($0, /\$[^ )]+/); print substr($0, RSTART + 1, RLENGTH - 1); exit } }' "$wat")"
    [ -n "$imp" ] || return 0
    awk -v imp="$imp" '/^ \(func /{ n = substr($2, 2) }
        { i = index($0, "call $" imp); if (i) { c1 = substr($0, i + length("call $" imp), 1); if (c1 == "" || c1 !~ /[0-9A-Za-z_$.]/) if (!seen[n]++) { printf "%s%s", (k++ ? "," : ""), n } } }' "$wat"
}
asyncify_module() {
    local wasm="$1" wat="$WORK/linked.wat" root sw
    "$WASM_OPT" "$wasm" --print > "$wat"
    root="$(callers_of stop_unwind "$wat")"
    sw="$(callers_of start_unwind "$wat")"
    [ -n "$root" ] && [ -n "$sw" ] || { echo "CORO=asyncify: could not find the coroutine switch in the module" >&2; exit 1; }
    "$WASM_OPT" --asyncify "--pass-arg=asyncify-removelist@$root" "--pass-arg=asyncify-addlist@$sw" -O2 "$wasm" -o "$wasm.asy"
    mv -f "$wasm.asy" "$wasm"
}

# clx --cpp writes <name>.cpp into the current directory (it ignores -o), so run it in the work dir
# Each file is copied to $WORK/src/<ident>.lua so two files with the same basename (a/session.lua, b/session.lua) get
# distinct C symbols. A module name may be given as file.lua=pkg.mod (SHIM builds only); it defaults to the file's
# basename. <ident> is the module name with dots turned into underscores.
mkdir -p "$WORK/src"
LUA_ABS=()
IDENTS=()
MODNAMES=()
for f in "${LUAS[@]}"; do
    path="${f%%=*}"
    case "$f" in *=*) mod="${f#*=}"; [ -n "${SHIM:-}" ] || { echo "file.lua=module.name needs SHIM=<shim.cpp>" >&2; exit 2; } ;; *) mod="$(basename "${path%.lua}")" ;; esac
    case "$mod" in *[!A-Za-z0-9_.]*|""|.*|*.|*..*) echo "module name '$mod' must be letters, digits, underscores and single dots" >&2; exit 2 ;; esac
    ident="${mod//./_}"
    for seen in ${IDENTS[@]+"${IDENTS[@]}"}; do [ "$seen" != "$ident" ] || { echo "module '$mod' collides with another module's symbol name '$ident'" >&2; exit 2; }; done
    [ -f "$path" ] || { echo "no such file: $path" >&2; exit 2; }
    cp "$path" "$WORK/src/$ident.lua"
    LUA_ABS+=("$WORK/src/$ident.lua")
    IDENTS+=("$ident")
    MODNAMES+=("$mod")
done
NAME="${IDENTS[0]}"
# the other files become modules for require(): the shim registers them with M(ident, "module.name")
MODLIST=""
for i in "${!IDENTS[@]}"; do
    [ "$i" -gt 0 ] || continue
    MODLIST="$MODLIST M(${IDENTS[$i]}, \"${MODNAMES[$i]}\")"
done
if [ -n "${SHIM:-}" ]; then
    # --static emits only luaopen_<ident>; the shim supplies main()
    (cd "$WORK" && "$CLX" --cpp --static --minimal --modules "$MODULES" "${LUA_ABS[@]}")
    "$CXX" "${FLAGS[@]}" ${MAIN_FLAGS[@]+"${MAIN_FLAGS[@]}"} -DCLX_ENTRY="luaopen_$NAME" "-DCLX_MODULE_LIST=$MODLIST" "-DCLX_C_MODULE_LIST=$CMOD_LIST" -c "$SHIM" -o "$WORK/shim.o"
    SCRIPT_OBJS=()
    for b in "${IDENTS[@]}"; do
        "$CXX" "${FLAGS[@]}" ${MAIN_FLAGS[@]+"${MAIN_FLAGS[@]}"} -c "$WORK/$b.cpp" -o "$WORK/$b.o" &
        SCRIPT_OBJS+=("$WORK/$b.o")
    done
    wait
    for o in "${SCRIPT_OBJS[@]}"; do [ -f "$o" ] || { echo "compile failed: $o" >&2; exit 1; }; done
    "$CXX" "${FLAGS[@]}" "${SCRIPT_OBJS[@]}" "$WORK/shim.o" "${RT_OBJS[@]}" ${EXTRA_OBJS_ARR[@]+"${EXTRA_OBJS_ARR[@]}"} -o "$OUT" "${LINK_FLAGS[@]}" ${LIBS[@]+"${LIBS[@]}"}
    [ "$CORO" != asyncify ] || asyncify_module "$OUT"
echo "built $OUT"
    exit 0
fi
(cd "$WORK" && "$CLX" --cpp --minimal --modules "$MODULES" "${LUA_ABS[@]}")
SCRIPT_OBJS=()
for b in "${IDENTS[@]}"; do
    "$CXX" "${FLAGS[@]}" ${MAIN_FLAGS[@]+"${MAIN_FLAGS[@]}"} -c "$WORK/$b.cpp" -o "$WORK/$b.o"
    SCRIPT_OBJS+=("$WORK/$b.o")
done
"$CXX" "${FLAGS[@]}" "${SCRIPT_OBJS[@]}" "${RT_OBJS[@]}" ${EXTRA_OBJS_ARR[@]+"${EXTRA_OBJS_ARR[@]}"} -o "$OUT" "${LINK_FLAGS[@]}" ${LIBS[@]+"${LIBS[@]}"}
[ "$CORO" != asyncify ] || asyncify_module "$OUT"
echo "built $OUT"
