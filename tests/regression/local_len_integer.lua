-- `local n = #x` kept n as a native double whose "is an integer" flag was always false, so math.type(n) said "float" and
-- arithmetic on n that depended on the integer subtype went wrong: `local r = n % 3` gave 0.0 for n = 4 and
-- `if n % 3 == 1` was false. Found writing a base64 encoder for Compute.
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

local function mod_of_len(s) local n = #s; return n % 3, math.type(n) end
local function mod_stored(s) local n = #s; local r = n % 3; return r, math.type(r) end
local function branch(s) local n = #s; if n % 3 == 1 then return "one" end return "other" end
local function loop_bound(s) local n = #s; local steps = 0; for _ = 1, n - 2, 3 do steps = steps + 1 end return steps, n end
local function table_len(t) local n = #t; return n % 3, math.type(n), n + 1 end
local function arith(s) local n = #s; return n + 1, n * 2, n // 3, n / 2, math.type(n // 3) end

local m, t = mod_of_len("foob")
assert_eq(m, 1, "n % 3 for a string length")
assert_eq(t, "integer", "math.type of a string length")
local r, rt = mod_stored("foob")
assert_eq(r, 1, "stored n % 3")
assert_eq(rt, "integer", "stored n % 3 is an integer")
assert_eq(branch("foob"), "one", "n % 3 == 1 branch")
assert_eq(branch("fo"), "other", "n % 3 == 1 branch, other length")
local steps, n = loop_bound("foobarb")
assert_eq(steps, 2, "numeric for bound from a length")
assert_eq(math.type(n), "integer", "length after a loop")
local tm, tt, tp = table_len({ 1, 2, 3, 4 })
assert_eq(tm, 1, "table length n % 3")
assert_eq(tt, "integer", "math.type of a table length")
assert_eq(tp, 5, "table length + 1")
local a, b, c, d, ct = arith("foob")
assert_eq(a, 5, "n + 1")
assert_eq(b, 8, "n * 2")
assert_eq(c, 1, "n // 3")
assert_eq(d, 2.0, "n / 2")
assert_eq(ct, "integer", "n // 3 is an integer")
assert_eq(tostring(#"abc" + 0), "3", "inline length prints as an integer")
assert_eq(tostring((function() local k = #"abcd"; return k end)()), "4", "a returned length prints as an integer")

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
