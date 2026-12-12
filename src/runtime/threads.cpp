// ┌─────────────────────────────────────────────┐
// │  clx — Lua to C++ Native Compiler           │
// │  Copyright (c) 2026 Tine Samir. MIT License.│
// ├─────────────────────────────────────────────┤
// │  threads.cpp · Coroutine thread management  │
// └─────────────────────────────────────────────┘

#include "clx.h"
#include "clx_runtime.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <mutex>
#include <string>
#include <string_view>
#include <vector>

namespace clx {

//------------------ LThread::LThread — thread constructor
LThread::LThread()
    : state(nullptr)
    , status(THREAD_SUSPENDED)
    , caller(nullptr)
    , is_main(false)
    , has_error(false)
    , close_requested(false)
    , self_close(false)
    , closing(false)
    , close_error(false) {
    type = static_cast<uint8_t>(Thread);
    marked = 0;
    next = nullptr;
#if defined(_WIN32)
    fiber = nullptr;
    stack_low = nullptr;
#else
    stack_memory = nullptr;
#endif
}

//------------------ LThread::~LThread — thread destructor
LThread::~LThread() {
#if defined(_WIN32)
    if (fiber && !is_main)
        DeleteFiber(fiber);
#else
    if (stack_memory)
        delete[] stack_memory;
#if defined(__wasi__)
    delete[] ctx.buf;
#endif
#endif
}

//---------- root_stash: move LState's live root-frame chain into a thread that is about to stop running
static inline void root_stash(LState *L, LThread *t) {
    t->top_root = L->top_root;
    L->top_root = nullptr;
}

//---------- root_load: move a thread's root-frame chain back into LState, leaving the thread's copy empty
static inline void root_load(LState *L, LThread *t) {
    L->top_root = t->top_root;
    t->top_root = nullptr;
}

#if defined(__wasi__) && defined(CLX_ASYNCIFY)
} // namespace clx
//------------------ the program's main(), renamed by -Dmain=clx_user_main
int clx_user_main(int, char **);
namespace clx {
//------------------ WASI coroutines by asyncify. The module is post-processed
//with `wasm-opt --asyncify` (wasi/build.sh, CORO=asyncify). A switch unwinds
//the whole wasm call stack of the running context into its buffer and returns
//to asy_root(), the loop that wraps main(); asy_root() then replays the target
//context's saved stack (or starts it) on that context's own linear-memory
//stack. asy_root() must not be instrumented (the build lists it in
//asyncify-removelist) and asy_switch() must (asyncify-addlist): the build finds
//both by the asyncify import each one calls.
#define CLX_ASY_IMPORT(n)                                                      \
  __attribute__((import_module("asyncify"), import_name(n)))
extern "C" {
CLX_ASY_IMPORT("start_unwind") void clx_asy_start_unwind(void *);
CLX_ASY_IMPORT("stop_unwind") void clx_asy_stop_unwind(void);
CLX_ASY_IMPORT("start_rewind") void clx_asy_start_rewind(void *);
CLX_ASY_IMPORT("stop_rewind") void clx_asy_stop_rewind(void);
}

static inline uintptr_t asy_get_sp() {
  uintptr_t v;
  __asm__ volatile("global.get __stack_pointer\n\tlocal.set %0" : "=r"(v));
  return v;
}
static inline void asy_set_sp(uintptr_t v) {
  __asm__ volatile("local.get %0\n\tglobal.set __stack_pointer" ::"r"(v));
}

static CoroutineContext g_main_ctx;
static CoroutineContext *g_asy_cur = nullptr;
static CoroutineContext *g_asy_pending = nullptr;
static bool g_asy_rewinding = false;

static inline CoroutineContext *asy_ctx(LThread *t) {
  return t->is_main ? &g_main_ctx : &t->ctx;
}

//------------------ asy_switch: leave the running context for `to`. Called
//normally it starts an unwind; called again while its context is being
//replayed it ends the replay and carries on. It uses no linear-memory stack
//frame, so the stack pointer saved at the unwind is the one to restore
__attribute__((noinline)) static void asy_switch(CoroutineContext *from,
                                                 CoroutineContext *to) {
  if (!g_asy_rewinding) {
    from->sp = asy_get_sp();
    if (!from->buf) {
      //------------------ the main context grows its buffer on first use
      from->buf_size = 256 * 1024;
      from->buf = new char[from->buf_size];
    }
    from->data_start = from->buf;
    from->data_end = from->buf + from->buf_size;
    g_asy_pending = to;
    clx_asy_start_unwind(from);
  } else {
    g_asy_rewinding = false;
    clx_asy_stop_rewind();
  }
}

//------------------ asy_root: runs the contexts one after another (see above)
__attribute__((noinline)) static void asy_root() {
  for (;;) {
    CoroutineContext *c = g_asy_cur;
    if (!c->entered) {
      c->entered = true;
      if (c->stack_top)
        asy_set_sp(c->stack_top);
    } else {
      asy_set_sp(c->sp);
      g_asy_rewinding = true;
      clx_asy_start_rewind(c);
    }
    c->entry();
    if (!g_asy_pending)
      return; //------------------ the main context finished
    clx_asy_stop_unwind();
    CoroutineContext *from = c;
    //------------------ the unwind advanced data_start past what it saved; an
    //overrun wrote beyond the buffer already, so stop loudly
    if (static_cast<char *>(from->data_start) > from->buf + from->buf_size) {
      std::fputs("fatal: coroutine too deep to suspend (asyncify buffer)\n",
                 stderr);
      std::abort();
    }
    g_asy_cur = g_asy_pending;
    g_asy_pending = nullptr;
  }
}

static int g_asy_argc;
static char **g_asy_argv;
static int g_asy_ret;
static void asy_main_entry() { g_asy_ret = ::clx_user_main(g_asy_argc, g_asy_argv); }

} // namespace clx

//------------------ the program's main() was renamed clx_user_main
//(-Dmain=clx_user_main in wasi/build.sh); this one runs it under asy_root()
int main(int argc, char **argv) {
  clx::g_asy_argc = argc;
  clx::g_asy_argv = argv;
  clx::g_main_ctx.entry = clx::asy_main_entry;
  clx::g_asy_cur = &clx::g_main_ctx;
  clx::asy_root();
  return clx::g_asy_ret;
}

namespace clx {
#endif

//------------------ coro_switch_to: the single site for the platform context switch (fiber end, resume and yield)
static inline void coro_switch_to(LThread *from, LThread *to) {
    //------------------ the stack-limit check follows the stack being entered; the caller's threshold is restored on the way back
    LState *Ls = to->state;
    char *saved_low = Ls->stack_low;
#if defined(_WIN32)
    Ls->stack_low = to->stack_low;
#else
#if defined(__wasi__)
    Ls->stack_low = to->stack_memory ? to->stack_memory + (32 * 1024) : nullptr;
#else
    Ls->stack_low = to->stack_memory ? to->stack_memory + (64 * 1024) : nullptr;
#endif
#endif
#if defined(_WIN32)
    SwitchToFiber(to->fiber);
#elif defined(__wasi__) && defined(CLX_ASYNCIFY)
    asy_switch(asy_ctx(from), asy_ctx(to));
#elif defined(__wasi__)
    (void)from;
    (void)to;
    __builtin_trap(); // unreachable: coroutine creation fails first on WASI
#elif ((defined(__APPLE__) || defined(__linux__)) && defined(__aarch64__)) || (defined(__linux__) && defined(__x86_64__))
    clx_coro_switch(&from->ctx, &to->ctx);
#else
    swapcontext(&from->ctx, &to->ctx);
#endif
    Ls->stack_low = saved_low;
}

static void fiber_entry_impl(LThread *t) {
    LState *L = t->state;
    for (;;) {
        try {
            clx::LValue args[8];
            size_t argc = t->resume_args.count < 8 ? t->resume_args.count : 8;
            for (size_t i = 0; i < argc; ++i)
                args[i] = t->resume_args[i];
            t->resume_args = MultiValue();

            static constexpr CallSite coroutine_site = { "coroutine", 0, false, false };
            t->yield_args = call_function_rooted(L, t->function, args, argc, &coroutine_site);
            t->status = THREAD_DEAD;
        } catch (const CoroutineClose &) {
            //------------------ a __close that raised while closing keeps its error (already stored in yield_args)
            if (t->close_error) {
                t->has_error = true;
            } else {
                t->yield_args = MultiValue();
                t->has_error = false;
            }
            t->closing = false;
            t->status = THREAD_DEAD;
        } catch (const LRuntimeException &e) {
            //------------------ a __close that raised while unwinding replaced the error (stock reports the last one to the resumer)
            LValue err = e.error_obj;
            if (L->has_close_err) {
                err = L->close_err;
                L->has_close_err = false;
            }
            t->yield_args = MultiValue(err);
            t->status = THREAD_DEAD;
            t->has_error = true;
        } catch (...) {
            t->yield_args = MultiValue(clx::LValue(L->intern_string("unknown error")));
            t->status = THREAD_DEAD;
            t->has_error = true;
        }

        if (t->self_close) {
            t->self_close = false;
            t->closing = false;
            if (t->close_error) {
                t->has_error = true;
            } else {
                t->has_error = false;
                t->yield_args = MultiValue();
            }
        }

        if (t->pre_unwind) {
            t->pre_unwind = false;
            t->has_error = false;
            continue;
        }
        break;
    }

    LThread *caller = t->caller;
    //------------------ the fiber is finished, so its frames are gone: the chain left over must never be walked again
    t->top_root = nullptr;
    root_load(L, caller);
    L->running_thread = caller;
    caller->status = THREAD_RUNNING;

    coro_switch_to(t, caller);
}

#if defined(_WIN32)

static void WINAPI fiber_trampoline(LPVOID param) {
    LThread *t = static_cast<LThread *>(param);
    t->fiber_started = true;
    t->stack_low = clx::windows_stack_low();
    t->state->stack_low = t->stack_low;
    for (;;) {
        fiber_entry_impl(t);
    }
}
#else
static thread_local LThread *g_starting_thread = nullptr;

static void fiber_trampoline() {
    fiber_entry_impl(g_starting_thread);
}
#endif

//------------------ create_thread: creates a new coroutine thread (public API)
LValue create_thread(LState *L, const LValue &func, double stack_size) {
    L->gc_maybe_collect();

    LThread *t = L->free_threads;
    bool recycled = (t != nullptr);
    uint8_t prev_age_th = recycled ? t->age : AGE_YOUNG;
#if defined(_WIN32)
    bool pooled_suspended = recycled && t->status == THREAD_SUSPENDED && t->fiber_started;
    bool pooled_tail_yield = pooled_suspended && t->yield_tail;
#endif
    if (t) {
        L->free_threads = static_cast<LThread *>(t->next);
    } else {
        t = new LThread();
    }
    t->state = L;
    t->function = func;
    t->stack_bytes = static_cast<size_t>(stack_size);
    t->resume_args = MultiValue();
    t->yield_args = MultiValue();
    t->has_error = false;
    t->close_requested = false;
    t->yield_tail = false;
    t->self_close = false;
    t->closing = false;
    t->close_error = false;
    t->caller = nullptr;
    t->status = THREAD_SUSPENDED;
    t->top_root = nullptr;
    t->started = false;
    t->marked = 0;
    t->age = AGE_YOUNG;
    if (t->luaapi && L->luaapi_thread_reset)
        L->luaapi_thread_reset(L, t->luaapi);
    if (recycled && prev_age_th != AGE_YOUNG && (L->gc_phase == LState::GCPhase::Sweeping || L->gc_minor_active)) {

        t->flags |= LFLAG_GC_PIN;
        L->gc_pinned.push(t);
    }

#if defined(_WIN32)
    if (recycled) {
        if (t->fiber) {
            L->free_fiber_threads--;
            t->pre_unwind = pooled_suspended;
            //------------------ a pooled suspended fiber resumes its old body, so a close is requested to unwind it to a known point;
            //------------------ a tail yield owes nothing but its return, and the trampoline loop discards that result anyway
            if (pooled_suspended && !pooled_tail_yield)
                t->close_requested = true;
        } else {
            t->fiber = CreateFiber(static_cast<SIZE_T>(stack_size), fiber_trampoline, t);
        }
    } else {
        t->fiber = CreateFiber(static_cast<SIZE_T>(stack_size), fiber_trampoline, t);
    }
#elif defined(__wasi__) && defined(CLX_ASYNCIFY)
  if (!t->stack_memory)
    t->stack_memory = new char[t->stack_bytes];
  //------------------ a coroutine's own linear-memory stack, and a buffer for
  //its unwound frames (they hold its locals, so they are bounded by its stack)
  size_t buf_bytes = t->stack_bytes / 2;
  if (!t->ctx.buf || t->ctx.buf_size != buf_bytes) {
    delete[] t->ctx.buf;
    t->ctx.buf = new char[buf_bytes];
    t->ctx.buf_size = buf_bytes;
  }
  t->ctx.stack_top =
      (reinterpret_cast<uintptr_t>(t->stack_memory) + t->stack_bytes) &
      ~static_cast<uintptr_t>(15);
  t->ctx.entry = fiber_trampoline;
  t->ctx.entered = false;
  t->ctx.sp = 0;
#elif defined(__wasi__)
    throw LRuntimeException(LValue(L->intern_string(file_line_prefix(L) + "coroutines are not supported on WASI")));
#elif (defined(__APPLE__) || defined(__linux__)) && defined(__aarch64__)
    if (!t->stack_memory)
        t->stack_memory = new char[t->stack_bytes];
    clx_coro_init(&t->ctx, t->stack_memory + t->stack_bytes, (void *)fiber_trampoline);
#elif defined(__linux__) && defined(__x86_64__)
    if (!t->stack_memory)
        t->stack_memory = new char[t->stack_bytes];
    clx_coro_init(&t->ctx, t->stack_memory + t->stack_bytes, (void *)fiber_trampoline);
#else
    getcontext(&t->ctx);
    if (!t->stack_memory)
        t->stack_memory = new char[static_cast<size_t>(stack_size)];
    t->ctx.uc_stack.ss_sp = t->stack_memory;
    t->ctx.uc_stack.ss_size = static_cast<size_t>(stack_size);
    t->ctx.uc_link = nullptr;
    makecontext(&t->ctx, fiber_trampoline, 0);
#endif

    t->next = L->allocated_objects;
    L->allocated_objects = t;
    L->gc_recent.push(t);
    if (!recycled)
        L->object_count++;
    L->allocated_bytes += sizeof(LThread) + t->stack_bytes;
    return LValue(Thread, t);
}

//------------------ resume: resumes a suspended coroutine (public API)
MultiValue resume(LState *L, const LValue &thread, const LValue *args, size_t count) {
    LThread *t = static_cast<LThread *>(thread.as_pointer());
    //------------------ every nested resume is a real C stack frame: refuse past stock's LUAI_MAXCCALLS depth
    if (L->resume_depth >= 200)
        throw LRuntimeException(LValue(L->intern_string(file_line_prefix(L) + "C stack overflow")));
    //------------------ assign() reuses the thread's already-constructed inline slots, avoiding a temp MultiValue per resume
    t->resume_args.assign(args, count, L);
    t->has_error = false;
    t->close_error = false;
#if !defined(_WIN32)
    //------------------ fiber_trampoline() reads g_starting_thread on first entry; set it here for the thread being resumed
    if (!t->started) g_starting_thread = t;
#endif
    t->started = true;
    if (L->gc_mode == LState::GCMode::Generational && t->age == AGE_OLD) {
        for (size_t i = 0; i < t->resume_args.count; ++i)
            gc_barrier_header(L, t, t->resume_args[i]);
    }
    t->caller = L->running_thread;
    t->caller->status = THREAD_NORMAL;
    t->status = THREAD_RUNNING;
    root_stash(L, L->running_thread);
    root_load(L, t);
    L->running_thread = t;

    struct DepthGuard {
        size_t &d;
        DepthGuard(size_t &depth)
            : d(depth) { ++d; }
        ~DepthGuard() { --d; }
    } depth_guard(L->resume_depth);

    coro_switch_to(t->caller, t);

    //------------------ build (ok, yield_args...) directly in the return slot: one placement-new per value, no temp buffer
    size_t total = 1 + t->yield_args.count;
    MultiValue ret;
    ret.count = total;
    ret.alloc_L = L;
    LValue *dst = ret.inline_ptr();
    size_t n_inline = (total < MultiValue::INLINE_CAP) ? total : MultiValue::INLINE_CAP;
    new (dst) LValue(!t->has_error);
    for (size_t i = 1; i < n_inline; ++i)
        new (dst + i) LValue(t->yield_args[i - 1]);
    if (total <= MultiValue::INLINE_CAP) {
        ret.overflow = nullptr;
    } else {
        ret.overflow = L->alloc_overflow(total - MultiValue::INLINE_CAP);
        for (size_t i = MultiValue::INLINE_CAP; i < total; ++i)
            ret.overflow[i - MultiValue::INLINE_CAP] = t->yield_args[i - 1];
    }
    return ret;
}

//------------------ yield: yields from a coroutine (public API)
MultiValue yield(LState *L, const LValue *args, size_t count) {
    LThread *t = L->running_thread;
    if (t->is_main)
        clx::error(L, "attempt to yield from outside a coroutine");
    //------------------ stock cannot resume across a C frame with no continuation (a sort comparator, a gsub replacement)
    if (L->c_yield_blocked > 0)
        clx::error(L, "attempt to yield across a C-call boundary");
    //------------------ a __close running while the coroutine is closed sits under the close's own C frame: no yield
    if (t->closing || t->self_close)
        clx::error(L, "attempt to yield across a C-call boundary");
    t->yield_args.assign(args, count, L);
    if (L->gc_mode == LState::GCMode::Generational && t->age == AGE_OLD) {
        for (size_t i = 0; i < t->yield_args.count; ++i)
            gc_barrier_header(L, t, t->yield_args[i]);
    }
    t->status = THREAD_SUSPENDED;
    //------------------ an old suspended thread is only rescanned if remembered, so remember it whenever it suspends
    if (L->gc_mode == LState::GCMode::Generational && t->age == AGE_OLD)
        L->gc_remember(t);

    LThread *caller = t->caller;
    root_stash(L, t);
    root_load(L, caller);
    L->running_thread = caller;
    caller->status = THREAD_RUNNING;

    coro_switch_to(t, caller);

    //------------------ the tail-yield proof belongs to that suspension only: a later one from a native call owes a close
    t->yield_tail = false;

    if (t->close_requested) {
        t->close_requested = false;
        t->closing = true;
        throw CoroutineClose();
    }

    ++t->yield_count;

    return t->resume_args;
}

//------------------ close_thread: closes a suspended coroutine (public API)
MultiValue close_thread(LState *L, const LValue &thread) {
    LThread *t = static_cast<LThread *>(thread.as_pointer());

    //------------------ a dead coroutine reports its pending error once, then close succeeds like stock
    if (t->status == THREAD_DEAD) {
        if (t->has_error) {
            LValue err = t->yield_args.count > 0 ? t->yield_args[0] : LValue();
            t->has_error = false;
            t->yield_args = MultiValue();
            return MultiValue(false, err);
        }
        return MultiValue(true);
    }

    if (t->status == THREAD_RUNNING)
        clx::error(L, "cannot close a running coroutine");
    if (t->status == THREAD_NORMAL)
        clx::error(L, "cannot close a normal coroutine");

#if defined(CLX_NO_EH) && defined(__wasi__)
  //------------------ closing unwinds the suspended body with an exception,
  //which this build cannot throw (EH=none). The coroutine is dropped as dead
  //instead: its pending to-be-closed variables are not closed
  t->status = THREAD_DEAD;
  t->yield_args = MultiValue();
  t->has_error = false;
  return MultiValue(true);
#endif
    t->close_requested = true;

    MultiValue result = resume(L, thread, nullptr, 0);

    if (t->status == THREAD_DEAD) {
        //------------------ the error is reported once: a later close of the same dead coroutine succeeds
        bool failed = (result.count > 1 && !result[0].as_bool());
        LValue err = failed ? result[1] : LValue();
        t->has_error = false;
        t->yield_args = MultiValue();
        return failed ? MultiValue(false, err) : MultiValue(true);
    }

    return MultiValue(false);
}

} // namespace clx

#if defined(__wasi__) && defined(CLX_NO_EH)
//------------------ EH=none: wasi-sdk's no-exceptions libc++abi has no
//__cxa_throw, so a Lua error (a C++ throw) ends the instance here, saying what
//it was. They are weak: a shim that wants its own (compute-sdk-lua's) wins
extern "C" {
__attribute__((weak)) void *__cxa_allocate_exception(size_t size) {
  return std::malloc(size ? size : 1);
}
__attribute__((weak)) void __cxa_throw(void *, void *, void (*)(void *)) {
  if (clx::clx_unwinding_error)
    std::fprintf(stderr, "clx: uncaught Lua error (exceptions are unavailable on this target): %s\n",
                 clx::clx_unwinding_error->to_string(nullptr).c_str());
  else
    std::fputs("clx: a C++ exception was thrown, but exceptions are unavailable on this target\n", stderr);
  __builtin_trap();
}
}
#endif
