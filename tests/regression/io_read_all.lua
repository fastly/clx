-- Regression test: file:read("a") must read a whole file.
--
-- read_all keeps a 64 KB chunk buffer on the C stack. On WebAssembly the linear-memory stack defaults to
-- 64 KB, so the buffer overran it and any read("a") trapped with an out-of-bounds access. The test reads
-- its own source (tests/ is the working directory for run.sh) and checks the result several ways.

local pass, fail = 0, 0
local function eq(actual, expected, name)
    if actual == expected then
        pass = pass + 1
        print("[OK] " .. name)
    else
        fail = fail + 1
        print("[FAIL] " .. name .. ": got " .. tostring(actual) .. ", expected " .. tostring(expected))
    end
end

local path = "regression/io_read_all.lua"

local f = assert(io.open(path, "rb"))
local all = f:read("a")
eq(type(all), "string", "read('a') returns a string")
eq(all:sub(1, 2), "--", "read('a') starts at the beginning")
eq(f:read("a"), "", "a second read('a') at EOF returns the empty string")
f:close()

-- the same bytes line by line
local total, lines = 0, 0
for line in io.lines(path) do
    total = total + #line + 1
    lines = lines + 1
end
eq(#all, total, "read('a') length equals the sum of the line lengths")
eq(select(2, all:gsub("\n", "")), lines, "read('a') holds every line")

-- read('a') after a partial read returns the rest
local g = assert(io.open(path, "rb"))
local first = g:read("l")
local rest = g:read("a")
eq(first .. "\n" .. rest, all, "read('l') then read('a') reassembles the file")
g:close()

print("-----")
print("PASS  :", pass)
print("FAIL  :", fail)
if fail > 0 then os.exit(1) end
