-- `local n = tonumber(s) or 0` made n a float even when s was "3": the optimizer typed `call or number` as a native
-- double and lost the integer flag, so math.type(n) said "float" and concatenating it printed "3.0".
-- Found building an HTTP SDK for Fastly Compute (`tonumber(req.query.n) or 10`).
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

local function parse(s) local n = tonumber(s) or 0; return n, math.type(n), "n=" .. n end
local function with_default(s) local n = tonumber(s) or 10; return n, math.type(n) end
local function float_default(s) local n = tonumber(s) or 2.5; return n, math.type(n) end
local function negative(s) local n = tonumber(s) or -1; return n, math.type(n), n + 1 end
local function arith(s) local n = tonumber(s) or 7; return n % 4, n // 2, n * 3 end
local function in_table(q) local k = tonumber(q.n) or 0; return "k=" .. k end

local n, t, str = parse("3")
assert_eq(t, "integer", "an integer string gives an integer")
assert_eq(str, "n=3", "and prints without .0")
n, t, str = parse("3.5")
assert_eq(t, "float", "a float string gives a float")
assert_eq(str, "n=3.5", "float prints")
n, t, str = parse("abc")
assert_eq(t, "integer", "the integer default is kept as an integer")
assert_eq(str, "n=0", "default prints without .0")
n, t = parse(nil)
assert_eq(t, "integer", "nil falls back to the integer default")
n, t = with_default("42")
assert_eq(t, "integer", "default 10: parsed value is an integer")
n, t = with_default("x")
assert_eq(n, 10, "default 10 value")
assert_eq(t, "integer", "default 10 stays an integer")
n, t = float_default("x")
assert_eq(t, "float", "a float default stays a float")
n, t = float_default("8")
assert_eq(t, "integer", "a parsed integer beats a float default")
n, t, str = negative("x")
assert_eq(str, 0, "negative default arithmetic")
assert_eq(t, "integer", "negative default is an integer")
local a, b, c = arith("9")
assert_eq(a, 1, "n % 4 with an integer n")
assert_eq(b, 4, "n // 2 with an integer n")
assert_eq(c, 27, "n * 3 with an integer n")
assert_eq(math.type(b), "integer", "n // 2 is an integer")
assert_eq(in_table({ n = "12" }), "k=12", "from a table field")
assert_eq(in_table({}), "k=0", "absent field")
assert_eq(tonumber("0x10") or 0, 16, "hex")

print(passed .. " passed, " .. failed .. " failed")
