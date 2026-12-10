-- A local that shadows a standard-library global (`local string = ...`) in an inner scope got its own string builder, and
-- the compiler then used that builder for later references to the real global `string` outside the scope, which did not
-- compile ("use of undeclared identifier 'sb_string'"). Found compiling Sailor's model.lua.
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

local function update_clause(attrs)
    local updates = {}
    for _, attr in ipairs(attrs) do
        local string = attr .. "="
        if attr == "x" then
            string = string .. "null"
        else
            string = string .. tostring(attr)
        end
        table.insert(updates, string)
    end
    local sub = string.gsub -- the global string library again, after the shadowing local's scope ended
    return table.concat(updates, ","), (sub("a-b", "-", "+"))
end

local joined, replaced = update_clause({ "x", "y" })
assert_eq(joined, "x=null,y=y", "shadowing local still builds its string")
assert_eq(replaced, "a+b", "global string.gsub after the scope")

local function upper_after_loop()
    for _, attr in ipairs({ "k" }) do
        local string = attr .. "="
        string = string .. "v"
        assert_eq(string, "k=v", "inner local string")
    end
    return string.upper("ok")
end
assert_eq(upper_after_loop(), "OK", "string.upper after a loop that shadows string")

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
