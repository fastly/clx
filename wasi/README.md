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

Limits: coroutines (unless `CORO=asyncify`, below; `coroutine.create` raises otherwise), `io.popen`, `io.tmpfile`,
`os.execute` and native modules loaded through `package` are not available on WASI.

## Coroutines: `CORO=asyncify`

WebAssembly cannot switch stacks, so coroutines are off by default. `CORO=asyncify` builds them with
[binaryen](https://github.com/WebAssembly/binaryen)'s asyncify pass: the module is compiled with `-DCLX_ASYNCIFY`, the
runtime supplies `main()` (the program's is renamed `clx_user_main`) and runs it under a small scheduler loop, and
`wasm-opt --asyncify` is run on the linked module. A `resume` or `yield` then unwinds the whole wasm call stack into the
running coroutine's buffer and replays the target's, each coroutine running on its own linear-memory stack.

```sh
CORO=asyncify EH=none WASI_SDK_PATH=~/wasi-sdk wasi/build.sh script.lua out.wasm     # wasm-opt on PATH, or WASM_OPT=/path
wasi/test-asyncify.sh                                                                 # builds and runs wasi/tests/asyncify_coroutines.lua
```

* It needs `EH=none`: asyncify cannot instrument WebAssembly exception handling. That is the build production Fastly
  Compute accepts, so a Lua error is fatal there anyway. Two consequences for coroutines: an error raised inside one ends the
  instance, and `coroutine.close` on a suspended coroutine marks it dead without running its pending `__close` handlers (closing
  unwinds with an exception). `coroutine.wrap`, `resume`, `yield`, `status`, `isyieldable`, `running` and nested coroutines work, which is
  what Lapis's `capture_errors`, `yield_error` and `assert_error` need (they end a handler by yielding and never resuming).
* A coroutine takes 128 KB of stack (`coroutine.create(f, bytes)` changes it) and a buffer of half that for its unwound frames,
  allocated when it is created and kept for reuse. A coroutine that suspends deeper than its buffer stops the instance with
  "coroutine too deep to suspend".
* Cost: on a small benchmark the module was about 9 % larger and 5 to 15 % slower. The whole module is instrumented (calls
  through function pointers can reach a switch), so the price is paid even by code that never uses a coroutine; hence opt-in.
* An `EH=none` module needs `__cxa_throw`: the runtime has weak ones that print the Lua error before aborting, and a shim's own
  (compute-sdk-lua's) take precedence.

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
