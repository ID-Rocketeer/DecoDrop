-- =============================================================================
-- DecoDrop Test Runner
-- Usage: lua tests/run_tests.lua
-- =============================================================================

local T = require("tests.test_framework")
require("tests.test_decodrop")

local ok = T.run()
if not ok then
    os.exit(1)
end
