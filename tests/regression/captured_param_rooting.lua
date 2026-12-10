-- A function parameter captured by a closure must keep its value alive: when the closure is the only holder of the
-- argument (a table built for the call), the collector used to free it and the closure read a recycled object.
local passed, failed = 0, 0
local function assert_eq(actual, expected, name)
    if actual == expected then
        passed = passed + 1
        print("[OK]   ", name)
    else
        failed = failed + 1
        print("[FAIL] ", name, "| Expected:", expected, "Got:", actual)
    end
end

local function churn()
    local junk = {}
    for i = 1, 100000 do junk[i % 100] = { i, tostring(i) .. "x" } end
    collectgarbage("collect")
    for i = 1, 100000 do junk[i % 100] = { i, tostring(i) .. "y" } end
end

local function direct(t) return function(k) return t[k] end end
local function assigned(t)
    local out
    out = function(k) return t[k] end
    return out
end
local function after_use(t)
    if t.x == nil then t.x = 1 end
    local out
    out = function(k) return t[k] end
    return out
end
local function second_param(a, t) return function(k) return a .. t[k] end end

local f1, f2, f3, f4 = direct({ a = "A" }), assigned({ a = "B" }), after_use({ a = "C" }), second_param("p", { a = "D" })
churn()
assert_eq(f1("a"), "A", "returned closure keeps its parameter")
assert_eq(f2("a"), "B", "closure assigned to a local keeps its parameter")
assert_eq(f3("a"), "C", "parameter used before capture")
assert_eq(f4("a"), "pD", "second parameter")

print("-----")
print("SUITE :", "captured parameter rooting")
print("PASS  :", passed)
print("FAIL  :", failed)
print("-----")
if failed > 0 then
    error("captured_param_rooting: " .. failed .. " failure(s)")
end
