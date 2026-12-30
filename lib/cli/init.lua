-- Shared helpers for Signal Desktop command-line tools.
local S = require("signal")
local U = require("signal.util")

local M = {}

-- Replace this process with another Signal helper and propagate its exit status.
function M.exec(cmd)
  local ok, how, code = os.execute(cmd)
  if ok == true then os.exit(0) end
  if how == "signal" then os.exit(128 + (code or 0)) end
  os.exit(code or 1)
end

function M.helper_path(name)
  return S.ROOT .. "/bin/signal-de-" .. name
end

-- Delegate `signal-de`/`sde` subcommands to standalone helpers.
function M.run_helper(name, args)
  local path = M.helper_path(name)
  if not U.exists(path) then
    io.stderr:write("signal-de: unknown command '" .. name .. "' (try 'signal-de help')\n")
    os.exit(2)
  end
  local parts = { "exec ", U.shell_quote(path) }
  for _, a in ipairs(args or {}) do
    parts[#parts + 1] = " " .. U.shell_quote(a)
  end
  M.exec(table.concat(parts))
end

-- Show a Fuzzel dmenu and return the selected line (or nil when cancelled).
function M.fuzzel_pick(prompt, choices)
  local fuzzel = U.which("fuzzel")
  if not fuzzel then
    io.stderr:write("signal-de-menu: fuzzel is not installed (run ./signal install)\n")
    os.exit(1)
  end
  local input = table.concat(choices, "\n") .. "\n"
  local cmd = "printf '%s' " .. U.shell_quote(input) .. " | " ..
              fuzzel .. " --dmenu --prompt " .. U.shell_quote(prompt)
  local p = io.popen(cmd, "r")
  if not p then return nil end
  local out = p:read("*a")
  p:close()
  local choice = out and out:match("^%s*(.-)%s*$") or ""
  return choice ~= "" and choice or nil
end

-- Free-form text prompt using Fuzzel's dmenu --prompt-only mode.
function M.fuzzel_text(prompt, placeholder, initial)
  local fuzzel = U.which("fuzzel")
  if not fuzzel then
    io.stderr:write("signal-de: fuzzel is not installed (run ./signal install)\n")
    os.exit(1)
  end
  local cmd = fuzzel .. " --dmenu --prompt-only=" .. U.shell_quote(prompt) ..
    " --placeholder=" .. U.shell_quote(placeholder or "")
  if initial and initial ~= "" then
    cmd = cmd .. " --search=" .. U.shell_quote(tostring(initial))
  end
  local p = io.popen(cmd, "r")
  if not p then return nil end
  local out = p:read("*a") or ""
  local ok = p:close()
  if not ok then return nil end
  return out:gsub("\r?\n$", "")
end

function M.notify(message)
  local bin = U.which("notify-send")
  if bin then
    os.execute(bin .. " 'Signal' " .. U.shell_quote(message) .. " >/dev/null 2>&1 &")
  end
end

function M.exit_error(msg, code)
  io.stderr:write(msg .. "\n")
  os.exit(code or 1)
end

return M
