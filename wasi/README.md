# clx on WebAssembly / WASI (experimental)

`wasi/build.sh` compiles Lua scripts with clx and links them, with the clx runtime, into a `wasm32-wasip1` module using
[wasi-sdk](https://github.com/WebAssembly/wasi-sdk). You need a recent wasi-sdk (one that ships the exception-handling
libc++, the `eh` variant) and a built `clx`.

```sh
WASI_SDK_PATH=~/wasi-sdk wasi/build.sh script.lua out.wasm
wasmtime -W exceptions=y out.wasm
```

* `wasi/build.sh main.lua lib.lua other.lua out.wasm`: the first file runs, the others can be `require`d (names must be plain identifiers)
* `EH=new` (default), `legacy` or `none`: the exception encoding. `none` links the no-exceptions libc++; a Lua error (a C++ throw) then aborts the instance and cannot be caught, but the module loads on hosts that reject WebAssembly exceptions (production Fastly Compute)
* `SHIM=main.cpp`: replace the generated `main()`. The scripts are compiled with `--static`, and the shim is built with `-DCLX_ENTRY=luaopen_<first script>` and `-DCLX_MODULE_LIST=' M(lib, "lib") M(a_b, "a.b")'`; a script can be named `file.lua=a.b` to pick its `require` name
* `WASI_CACHE=<dir>`: reuse the compiled runtime between builds; `MODULES=a,b`: override the linked std modules

Fastly Compute handlers, a Lapis-compatible application layer and deployable examples live in
[compute-sdk-lua](https://github.com/fastly/compute-sdk-lua), which builds on this script.

Limits: coroutines (`coroutine.create` raises), `io.popen`, `io.tmpfile`, `os.execute` and native modules loaded through
`package` are not available on WASI.

## Running the test suite on WebAssembly

```sh
WASI_SDK_PATH=~/wasi-sdk tests/run.sh --wasm        # native pass, then every test again as wasm32-wasip1
WASI_SDK_PATH=~/wasi-sdk tests/run.sh --wasm-only   # the wasm pass alone
```

Each test is built once with `wasi/build.sh` (the compiled runtime is cached in `build/wasi-cache`) and run on the chosen
engine with exceptions on, a 32 MB wasm stack (the 100k-deep tail-recursion test needs more than the engines' defaults)
and the tests directory preopened. Pick the engine with `CLX_WASM_ENGINE` (`wasmtime` by default, `wasmer`, `wasmedge`, a
comma list, or `all` for every one on PATH); `CLX_WASM_RUN` replaces the command for any other engine. Tests that cannot run
on WASI are listed with reasons in `tests/wasm_skip.txt` and reported as `[SKIP]`.

All three engines pass the same 63 tests (wasmtime 51, wasmer 7.6, wasmedge 0.18; macOS arm64). `tests/run.bat --wasm`
does the same on Windows for one engine at a time (it needs Git for Windows' bash for `build.sh`); it has not been run.
