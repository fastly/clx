-- os.remove / os.rename are looked up at call time, so code that replaces them
-- (for example through a reference to the os table held by another module)
-- is seen by a literal os.remove(...) / os.rename(...) call.
local calls = {}
local real_remove, real_rename = os.remove, os.rename

local function install(t)
  t.remove = function(n) calls[#calls + 1] = "remove:" .. n; return true end
  t.rename = function(a, b) calls[#calls + 1] = "rename:" .. a .. ">" .. b; return true end
end
local function restore(t)
  t.remove, t.rename = real_remove, real_rename
end

install(os)
assert(os.remove("x") == true)
assert(os.rename("a", "b") == true)
assert(calls[1] == "remove:x" and calls[2] == "rename:a>b")
restore(os)

local ok, err = os.remove("/nonexistent-clx-patch-test")
assert(ok == nil and type(err) == "string")
local ok2, err2 = os.rename("/nonexistent-clx-a", "/nonexistent-clx-b")
assert(ok2 == nil and type(err2) == "string")
print("ok")
