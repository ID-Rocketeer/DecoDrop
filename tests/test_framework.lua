-- =============================================================================
-- Lightweight, zero-dependency unit test framework for DecoDrop
-- Compatible with Lua 5.1 - 5.4 and LuaJIT
-- =============================================================================

local TestFramework = {}

local suites = {}
local currentSuite = nil

function TestFramework.describe(name, fn)
    local suite = {
        name = name,
        beforeEach = nil,
        afterEach = nil,
        tests = {},
    }
    table.insert(suites, suite)
    local prevSuite = currentSuite
    currentSuite = suite
    fn()
    currentSuite = prevSuite
end

function TestFramework.beforeEach(fn)
    assert(currentSuite, "beforeEach must be called inside describe()")
    currentSuite.beforeEach = fn
end

function TestFramework.afterEach(fn)
    assert(currentSuite, "afterEach must be called inside describe()")
    currentSuite.afterEach = fn
end

function TestFramework.it(name, fn)
    assert(currentSuite, "it must be called inside describe()")
    table.insert(currentSuite.tests, { name = name, fn = fn })
end

-- =============================================================================
-- Assertions
-- =============================================================================

local function fail(msg)
    error(msg, 3)
end

function TestFramework.assertEqual(actual, expected, msg)
    if actual ~= expected then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected <%s> (%s), got <%s> (%s)",
            prefix, tostring(expected), type(expected), tostring(actual), type(actual)))
    end
end

function TestFramework.assertNotEqual(actual, unexpected, msg)
    if actual == unexpected then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected value not to equal <%s>", prefix, tostring(unexpected)))
    end
end

function TestFramework.assertTrue(value, msg)
    if value ~= true then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected <true>, got <%s>", prefix, tostring(value)))
    end
end

function TestFramework.assertFalse(value, msg)
    if value ~= false then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected <false>, got <%s>", prefix, tostring(value)))
    end
end

function TestFramework.assertNil(value, msg)
    if value ~= nil then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected <nil>, got <%s>", prefix, tostring(value)))
    end
end

function TestFramework.assertNotNil(value, msg)
    if value == nil then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected non-nil value", prefix))
    end
end

function TestFramework.assertContains(haystack, needle, msg)
    if type(haystack) ~= "string" or not string.find(haystack, needle, 1, true) then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected <%s> to contain <%s>", prefix, tostring(haystack), tostring(needle)))
    end
end

function TestFramework.assertMatch(haystack, pattern, msg)
    if type(haystack) ~= "string" or not string.match(haystack, pattern) then
        local prefix = msg and (msg .. ": ") or ""
        fail(string.format("%sexpected <%s> to match pattern <%s>", prefix, tostring(haystack), tostring(pattern)))
    end
end

-- =============================================================================
-- Runner
-- =============================================================================

function TestFramework.run()
    local passed = 0
    local failed = 0
    local failures = {}

    for _, suite in ipairs(suites) do
        print("\n" .. suite.name)
        for _, test in ipairs(suite.tests) do
            local ok, err = xpcall(function()
                if suite.beforeEach then
                    suite.beforeEach()
                end
                test.fn()
                if suite.afterEach then
                    suite.afterEach()
                end
            end, function(e)
                return debug.traceback(tostring(e), 2)
            end)

            if ok then
                passed = passed + 1
                print("  [PASS] " .. test.name)
            else
                failed = failed + 1
                print("  [FAIL] " .. test.name)
                table.insert(failures, {
                    suite = suite.name,
                    test = test.name,
                    err = err,
                })
            end
        end
    end

    print("\n=====================================================================")
    print(string.format("Results: %d passed, %d failed, %d total", passed, failed, passed + failed))
    print("=====================================================================")

    if failed > 0 then
        print("\nFailure details:")
        for i, f in ipairs(failures) do
            print(string.format("\n%d) %s > %s\n%s", i, f.suite, f.test, f.err))
        end
    end

    return failed == 0
end

return TestFramework
