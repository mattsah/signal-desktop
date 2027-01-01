-- Signal Desktop — reset user settings, wallpapers and caches to a fresh
-- install state (keeps the installed system and compiled components).
local S = require("signal")
local U = require("signal.util")
local T = require("installer.term")

io.stdout:setvbuf("line")
io.stderr:setvbuf("line")

local M = {}

local function options_from_args(args)
  local opts = { dry_run = false, yes = false, help = false }
  for _, a in ipairs(args or {}) do
    if a == "--dry-run" then opts.dry_run = true
    elseif a == "--yes" or a == "-y" then opts.yes = true
    elseif a == "--no-color" then opts.no_color = true
    elseif a == "--help" or a == "-h" then opts.help = true
    else
      return nil, "unknown option '" .. tostring(a) .. "'"
    end
  end
  return opts
end

local function usage()
  print("Usage: ./signal reset [options]")
  print("")
  print("  reset           Reset user settings, wallpapers and caches to a fresh")
  print("                  install state. Keeps the installed system and compiled")
  print("                  components, then selects three random wallpapers.")
  print("")
  print("Options:")
  print("  --dry-run        Show the plan without making changes")
  print("  --yes, -y        Assume yes for prompts")
  print("  --no-color       Disable colored output")
  print("  --help           Show this help")
end

local function main(args)
  local opts, err = options_from_args(args)
  if not opts then
    io.stderr:write("reset: " .. err .. "\n")
    return 2
  end
  if opts.help then usage(); return 0 end
  local dry = opts.dry_run
  local Reset = require("signal.reset")

  local step_defs = {
    {
      title = "Reset user state",
      detail = "remove settings, wallpapers, palettes and asset caches",
    },
    {
      title = "Regenerate theme and wallpapers",
      detail = "defaults, three random wallpapers, generated assets",
    },
  }
  local step_titles = {}
  for _, step in ipairs(step_defs) do step_titles[#step_titles + 1] = step.title end
  T.set_step_titles(step_titles)
  T.header("Signal Desktop", "Debian stable · reset")
  T.println("  " .. T.bold("Reset plan"))
  T.println("")
  for i, step in ipairs(step_defs) do
    T.plan_step(i, step.title, step.detail, #step_defs)
  end
  T.println("")
  T.println("  " .. T.dim(T.pad("Mode", 8)) ..
    (dry and "Dry run — no changes will be made" or "Reset user state, keep the installed system"))
  T.println("")
  T.note("The installed system, Debian packages and compiled builds are kept.")
  T.println("")
  local proceed = T.confirm(dry and "Start the dry run?" or "Proceed with reset?", true)
  if not proceed then
    T.println("  Cancelled.")
    return 0
  end

  local started = os.time()
  local summaries = {}
  local runs = {
    function(log) return Reset.remove_user_state(log, { dry_run = dry }) end,
    function(log) return Reset.bootstrap(log, { dry_run = dry }) end,
  }
  for i, run in ipairs(runs) do
    local lines = {}
    local function log(line) lines[#lines + 1] = tostring(line) end
    local ok, res, err2 = xpcall(function() return run(log) end, debug.traceback)
    local elapsed = math.max(0, os.time() - started)
    if ok and res ~= false then
      local summary = "done"
      for j = #lines, 1, -1 do
        local s = U.strip_ansi(lines[j] or ""):match("^%s*(.-)%s*$")
        if s ~= "" then summary = U.truncate(s, 76); break end
      end
      summaries[i] = summary
      T.command_done(i, #step_defs, step_defs[i].title, summary, elapsed)
    else
      local reason = tostring(res or err2 or "")
      T.command_failed(i, #step_defs, step_defs[i].title, 1, lines, nil)
      io.stderr:write("reset step failed: " .. reason .. "\n")
      return 1
    end
  end

  T.println("")
  T.success(dry and "Dry run complete — no changes were made."
    or "Signal Desktop has been reset to a fresh install state.")
  local elapsed = math.max(0, os.time() - started)
  T.println("  " .. T.dim(string.format("%d steps completed in %s",
    #step_defs, T.format_duration(elapsed))))
  T.println("")
  T.println("  " .. T.bold("Next steps"))
  T.bullet("Log out and back in to start the fresh session.")
  T.bullet("The installed system and compiled components were kept.")
  T.println("")
  return 0
end

function M.main(args)
  local ok, code = xpcall(function() return main(args) end, debug.traceback)
  if not ok then
    io.stderr:write(tostring(code) .. "\n")
    os.exit(1)
  end
  os.exit(code or 0)
end

return M
