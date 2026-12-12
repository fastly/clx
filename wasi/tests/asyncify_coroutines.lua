-- Coroutines on WASI with CORO=asyncify (EH=none: a Lua error is fatal, so nothing here raises).
-- Built and run by wasi/test-asyncify.sh, which expects every line to start with "ok" and a final "done".
local out = {}
local function check(name, cond, why) out[#out + 1] = (cond and "ok " or "FAIL ") .. name .. ((not cond and why ~= nil) and (": " .. tostring(why)) or "") end

local function suite()
  -- nested: a coroutine resuming another
  local inner = coroutine.wrap(function() for i = 1, 3 do coroutine.yield("i" .. i) end end)
  local outer = coroutine.wrap(function()
    for i = 1, 3 do coroutine.yield(inner() .. "/o" .. i) end
  end)
  check("nested", outer() == "i1/o1" and outer() == "i2/o2" and outer() == "i3/o3")

  -- yield from deep recursion inside a coroutine
  local function deep(n) if n == 0 then return coroutine.yield("bottom") end return 1 + deep(n - 1) end
  local co = coroutine.create(function() return deep(200) end)
  local ok, v = coroutine.resume(co)
  check("deep yield value", ok and v == "bottom", v)
  local ok2, r = coroutine.resume(co, 0)
  check("deep resume result", ok2 and r == 200, r)

  -- many coroutines alive at once
  local cos = {}
  for i = 1, 300 do
    cos[i] = coroutine.create(function(x) local y = coroutine.yield(x * 2) return x + y end)
  end
  local good = true
  for i = 1, 300 do local ok, v = coroutine.resume(cos[i], i); good = good and ok and v == i * 2 end
  for i = 1, 300 do local ok, v = coroutine.resume(cos[i], 1000); good = good and ok and v == i + 1000 end
  check("300 coroutines", good)

  -- churn: create, finish and drop many (recycling + GC)
  local sum = 0
  for i = 1, 3000 do
    local g = coroutine.wrap(function(a) local b = coroutine.yield(a) return a + b end)
    sum = sum + g(i) + g(1)
  end
  check("churn", sum == (3000 * 3001 / 2) * 2 + 3000, sum)
  collectgarbage()

  -- status / isyieldable / running / close
  local c2 = coroutine.create(function() coroutine.yield() end)
  check("suspended", coroutine.status(c2) == "suspended")
  coroutine.resume(c2)
  check("close", coroutine.close(c2) == true and coroutine.status(c2) == "dead")
  check("isyieldable main", coroutine.isyieldable() == false)
  local _, ismain = coroutine.running()
  check("running main", ismain == true)
  local c3 = coroutine.wrap(function() return coroutine.isyieldable(), select(2, coroutine.running()) end)
  local y, m = c3()
  check("inside", y == true and m == false)

  -- locals survive across yields (floats, strings, tables)
  local c4 = coroutine.wrap(function()
    local f, s, t = 1.5, "str", {1, 2, 3}
    for i = 1, 3 do coroutine.yield(i) f = f * 2 t[#t + 1] = i end
    return f, s, #t
  end)
  c4() c4() c4()
  local f, s, n = c4()
  check("locals", f == 12 and s == "str" and n == 6, tostring(f) .. s .. tostring(n))

  -- generator over a table in a for-in loop
  local function iter(t) return coroutine.wrap(function() for _, v in ipairs(t) do coroutine.yield(v) end end) end
  local acc = {}
  for v in iter({"a", "b", "c"}) do acc[#acc + 1] = v end
  check("for-in generator", table.concat(acc) == "abc")


  -- two coroutines with live frames across yields, interleaved: each must keep its own stack
  local function rec(n, id, depth)
    local t = {id, n}
    local str = string.rep(id, n + 1)
    if n == 0 then coroutine.yield(id) else rec(n - 1, id, depth) end
    return t[1] == id and t[2] == n and #str == n + 1
  end
  -- mid() is called straight after a yield returns, so its frame is the first thing allocated on the resumed stack
  local function mid(id, n)
    local t = {id, n}
    local str = string.rep(id, n)
    coroutine.yield(id)
    return t[1] == id and t[2] == n and #str == n
  end
  local function body(id)
    return function()
      local good = true
      for i = 1, 40 do
        good = rec(10, id, i) and good
        coroutine.yield(id)
        good = mid(id, i) and good
      end
      return good
    end
  end
  local ca, cb = coroutine.create(body("a")), coroutine.create(body("b"))
  local rounds, finished = 0, 0
  local results = {}
  while finished < 2 and rounds < 1000 do
    for _, c in ipairs({ca, cb}) do
      if coroutine.status(c) == "suspended" then
        local ok, v = coroutine.resume(c)
        if coroutine.status(c) == "dead" then finished = finished + 1 results[#results + 1] = ok and v end
      end
    end
    rounds = rounds + 1
    collectgarbage()       -- walks every suspended frame's roots: a stack that was overwritten shows up here
  end
  check("interleaved stacks", finished == 2 and results[1] == true and results[2] == true, tostring(finished) .. tostring(results[1]) .. tostring(results[2]))

  -- abort by yield without resuming (Lapis yield_error style), then keep going
  local aborted = coroutine.create(function() coroutine.yield("abort") error("never") end)
  check("abort by yield", select(2, coroutine.resume(aborted)) == "abort")
  aborted = nil
  collectgarbage()
  check("still running", true)

end


suite()
print(table.concat(out, "\n"))
print("done")
