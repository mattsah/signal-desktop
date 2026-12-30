-- `signal-de-calendar`: calendar/mail dropdown and background sync helper.
local S = require("signal")
local U = require("signal.util")
local UI = require("signal.ui")

local M = {}

local function file_mtime(path)
  local p = io.popen("stat -c %Y " .. U.shell_quote(path) .. " 2>/dev/null")
  local value = p and tonumber((p:read("*l") or "")) or 0
  if p then p:close() end
  return value
end

local function sync_running()
  local check = io.popen("pgrep -f '[s]ignal-de-calendar --sync' 2>/dev/null")
  local running = check and check:read("*l")
  if check then check:close() end
  return running ~= nil and running ~= ""
end

local function spawn_sync_if_needed()
  local C = require("signal.calendar")
  local OA = require("signal.online_accounts")
  local has_goa = false
  local ok_acc, goa = pcall(OA.accounts)
  if ok_acc and type(goa) == "table" and #goa > 0 then has_goa = true end
  if #C.load_accounts() == 0 and not has_goa then return false end
  local sync_file = S.CACHE .. "/calendar/sync.json"
  local mt = file_mtime(sync_file)
  local accounts_mt = file_mtime(C.ACCOUNTS_FILE)
  local goa_mt = file_mtime(S.CONFIG_HOME .. "/goa-1.0/accounts.conf")
  if os.time() - mt < 60 and mt >= accounts_mt and mt >= goa_mt then
    return sync_running()
  end
  if sync_running() then return true end
  U.spawn_detached(U.shell_quote(S.ROOT .. "/bin/signal-de-calendar") .. " --sync")
  return true
end

function M.main(args)
  args = args or {}
  local sync_only = false
  for _, a in ipairs(args) do
    if a == "--sync" then
      sync_only = true
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-calendar [--sync]")
      print("  Opens/toggles the calendar and mail dropdown, or syncs configured accounts.")
      return
    end
  end
  if sync_only then
    local C = require("signal.calendar")
    C.sync()
    return
  end
  -- Clicking the clock again closes the open dropdown.
  if UI.close("calendar") then return end
  local syncing = spawn_sync_if_needed()
  UI.acquire("calendar")
  local ok_gui, gui = pcall(require, "calendar.gui")
  if not ok_gui then
    UI.release("calendar")
    error(gui)
  end
  local ok_run, err = pcall(gui.run, { syncing = syncing })
  UI.release("calendar")
  if not ok_run then error(err) end
end

return M
