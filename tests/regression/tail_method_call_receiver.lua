-- `return f(g()):m()` (a method call in tail position whose receiver is itself a call) evaluated the receiver twice:
-- once as `self` and once to look the method up. g ran two times, and the first result was not rooted while the second
-- evaluation ran, so a collection in between left `self` with its fields gone ("attempt to index a nil value").
-- Found running an HTTP SDK on Fastly Compute: `return to_response(handler(req)):to_sys()`.
local passed = 0
local failed = 0

local function assert_eq(actual, expected, name)
    if actual == expected then
        passed = passed + 1
        print("[OK]   ", name)
    else
        failed = failed + 1
        print("[FAIL] ", name, "| Expected:", expected, "Got:", actual)
    end
end

local built = 0
local Box = {}
Box.__index = Box
function Box.new(v) built = built + 1; return setmetatable({ v = v, tags = { v } }, Box) end
function Box:get() return self.v end
function Box:churn_then_get()
    local junk = {}
    for i = 1, 20000 do junk[i % 50 + 1] = { i, tostring(i) .. "x", { i } } end
    return self.tags[1], self.v
end

local function pass(x) return x end
local function make(v) return Box.new(v) end

local function tail_get() return pass(make(5)):get() end
local function tail_churn() return pass(make(6)):churn_then_get() end
local function tail_direct() return make(7):get() end
local function tail_args(v) return pass(make(v)):get() end
local function expr_get() local r = pass(make(8)):get(); return r end

built = 0
assert_eq(tail_get(), 5, "tail method call on a call result returns the right value")
assert_eq(built, 1, "the receiver is evaluated once")
built = 0
local a, b = tail_churn()
assert_eq(a, 6, "the receiver survives a collection (field)")
assert_eq(b, 6, "the receiver survives a collection (value)")
assert_eq(built, 1, "the receiver is evaluated once under allocation")
built = 0
assert_eq(tail_direct(), 7, "direct call receiver")
assert_eq(built, 1, "direct call receiver is evaluated once")
built = 0
assert_eq(tail_args(9), 9, "receiver built from a parameter")
assert_eq(built, 1, "evaluated once")
built = 0
assert_eq(expr_get(), 8, "non-tail form still works")
assert_eq(built, 1, "non-tail form evaluates once")

-- a receiver that returns several values: only the first is the receiver
local function two() built = built + 1; return Box.new(1), "extra" end
built = 0
local function tail_two() return two():get() end
assert_eq(tail_two(), 1, "only the first value of a multi-value receiver is used")

print(passed .. " passed, " .. failed .. " failed")
