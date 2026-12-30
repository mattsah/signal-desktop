-- `signal-de-test`: dependency-free Lua test runner.
local M = {}

local DEFAULT_SUITES = {
  "parsers_test", "update_test", "open_url_test", "behavior_test",
}
local UI_SUITES = { "ui_test" }
local OPERATIONAL_SUITES = { "operational_test" }

local function usage()
  print("Usage: signal-de-test [suite ...]")
  print("  Runs dependency-free parser/contract tests without touching the live session.")
  print("  Options: --unit (default), --ui, --operational, --all, --list")
  print("  Suites: " .. table.concat(DEFAULT_SUITES, ", ") .. ", ui_test, operational_test")
end

function M.main(args)
  args = args or {}
  local suites, seen = {}, {}
  local function add(name)
    if not seen[name] then seen[name] = true; suites[#suites + 1] = name end
  end
  local function add_all(list)
    for _, name in ipairs(list) do add(name) end
  end
  local mode_seen = false
  for _, a in ipairs(args) do
    if a == "--help" or a == "-h" then usage(); return end
    if a == "--list" then
      for _, n in ipairs(DEFAULT_SUITES) do print(n) end
      for _, n in ipairs(UI_SUITES) do print(n) end
      for _, n in ipairs(OPERATIONAL_SUITES) do print(n) end
      return
    elseif a == "--unit" then
      mode_seen = true; add_all(DEFAULT_SUITES)
    elseif a == "--ui" then
      mode_seen = true; add_all(UI_SUITES)
    elseif a == "--operational" then
      mode_seen = true; add_all(OPERATIONAL_SUITES)
    elseif a == "--all" then
      mode_seen = true
      add_all(DEFAULT_SUITES); add_all(UI_SUITES); add_all(OPERATIONAL_SUITES)
    elseif a ~= "" then
      add(a)
    end
  end
  if not mode_seen and #suites == 0 then add_all(DEFAULT_SUITES) end

  local passed, failed = 0, 0
  for _, suite in ipairs(suites) do
    local ok_load, tests = pcall(require, "tests." .. suite)
    if not ok_load then
      failed = failed + 1
      io.stderr:write("FAIL load " .. suite .. ": " .. tostring(tests) .. "\n")
    else
      io.write("== " .. suite .. "\n")
      local names = {}
      for name in pairs(tests) do names[#names + 1] = name end
      table.sort(names)
      for _, name in ipairs(names) do
        local ok, err = xpcall(tests[name], debug.traceback)
        if ok then
          passed = passed + 1
          io.write("  ok   " .. name .. "\n")
        else
          failed = failed + 1
          io.write("  FAIL " .. name .. "\n")
          io.stderr:write(tostring(err) .. "\n")
        end
      end
    end
  end
  io.write(string.format("%d passed, %d failed\n", passed, failed))
  if failed > 0 then os.exit(1) end
end

return M
