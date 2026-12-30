-- `signal-de-screen`: idle display dimming and screen-off helper.
local S = require("signal")
local U = require("signal.util")
local Screen = require("signal.screen")

local M = {}

local function log(line)
  io.stderr:write("signal-de-screen: " .. line .. "\n")
  U.mkdir(S.LOGS)
  local f = io.open(S.LOGS .. "/screen.log", "a")
  if f then
    f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. line .. "\n")
    f:close()
  end
end

local function usage()
  print("Usage: signal-de-screen (--dim | --off | --restore) [--dry-run] [--no-fade]")
  print("  Dims the backlight, fades to black and turns monitors off, or restores both.")
end

function M.main(args)
  local opts = {}
  local mode = nil
  local worker_token = nil
  local i = 1
  while i <= #(args or {}) do
    local a = args[i]
    if a == "--help" or a == "-h" then
      usage()
      return
    elseif a == "--dry-run" then
      opts.dry_run = true
    elseif a == "--no-fade" then
      opts.no_fade = true
    elseif a == "--dim" then
      mode = "dim"
    elseif a == "--off" then
      mode = "off"
    elseif a == "--restore" then
      mode = "restore"
    elseif a == "--off-worker" then
      mode = "off_worker"
      i = i + 1
      worker_token = args[i]
    end
    i = i + 1
  end
  if not mode then
    usage()
    os.exit(1)
  end
  if not opts.dry_run and mode ~= "off_worker" then
    log("invoked: " .. table.concat(args or {}, " "))
  end
  local ok
  if mode == "dim" then
    ok = Screen.dim(log, opts)
  elseif mode == "off" then
    ok = Screen.off(log, opts)
  elseif mode == "restore" then
    ok = Screen.restore(log, opts)
  else
    ok = Screen.off_worker(worker_token, log, opts)
  end
  if not ok then os.exit(1) end
end

return M
