-- pairs/next over a library table lists the whole library: the functions are registered lazily on first use, and a
-- traversal used to see only the ones the program had already touched (pairs(coroutine) was empty, pairs(math) only the constants)
local fails = 0
local function eq(a, b, n)
    if a == b then print("[OK]   " .. n)
    else fails = fails + 1; print("[FAIL] " .. n .. "\n  expected: " .. tostring(b) .. "\n  got:      " .. tostring(a)) end
end

local function names(t)
    local n = {}
    for k in pairs(t) do n[#n + 1] = k end
    table.sort(n)
    return table.concat(n, " ")
end

eq(names(coroutine), "close create isyieldable resume running status wrap yield", "pairs(coroutine)")
eq(names(math), "abs acos asin atan ceil cos deg exp floor fmod frexp huge ldexp log max maxinteger min mininteger modf pi rad random randomseed sin sqrt tan tointeger type ult", "pairs(math)")
eq(names(table), "concat create insert move pack remove sort unpack", "pairs(table)")
eq(names(string), "byte char dump find format gmatch gsub len lower match pack packsize rep reverse sub unpack upper", "pairs(string)")
eq(names(utf8), "char charpattern codepoint codes len offset", "pairs(utf8)")

-- what pairs lists works when called, and a traversal does not change the table afterwards
local seen = {}
for k, v in pairs(math) do seen[k] = v end
eq(seen.floor(3.7), 3, "a function found by pairs is the real one")
eq(math.floor(2.5), 2, "and the library still works")
eq(seen.pi, math.pi, "constants are untouched")

-- next on its own, and a traversal started after some functions were already looked up
local count = 0
local k = next(coroutine)
while k do count = count + 1; k = next(coroutine, k) end
eq(count, 8, "next(coroutine) steps through all eight")
eq(type(coroutine.wrap), "function", "lookup after traversal")

local os_names = names(os)
for _, f in ipairs { "clock", "date", "getenv", "time" } do
    eq(os_names:find(f, 1, true) ~= nil, true, "pairs(os) has " .. f)
end

if fails > 0 then os.exit(1) end
print("all ok")
