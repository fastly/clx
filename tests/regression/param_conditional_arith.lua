-- A parameter used in arithmetic only on a conditional path must keep its
-- value: a string argument may not be coerced (or rejected) at function entry.
local function a(x, flag)
  if flag then return x + 1 end
  return x
end
assert(a("str", false) == "str")
assert(a("5", true) == 6)
assert(a(4, true) == 5)

local function b(x, y)
  return y and x + 1 or x
end
assert(b("s", nil) == "s")
assert(b(1, true) == 2)

local function c(x, n)
  for i = 1, n do x = x + i end
  return x
end
assert(c("keep", 0) == "keep")
assert(c(1, 3) == 7)

local function d(x, flag)
  if flag then return "early" end
  return x * 2
end
assert(d({}, true) == "early")
assert(d(3, false) == 6)

local function inner(v) return v + 1 end
local function e(x, flag)
  if flag then return inner(x) end
  return x
end
assert(e("str", false) == "str")
assert(e(1, true) == 2)

-- still raises where stock does
assert(not pcall(function() return a("str", true) end))
print("ok")
