-- `signal-de-file-index`: maintain the launcher's persistent home-file cache.
local S = require("signal")
local U = require("signal.util")
local FileIndex = require("signal.file_index")

local M = {}

local function log_error(message)
  local ok, err = pcall(function()
    U.mkdir(S.LOGS)
    local f = io.open(S.LOGS .. "/file-index.log", "a")
    if f then
      f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. tostring(message) .. "\n")
      f:close()
    end
  end)
  if not ok then io.stderr:write("signal-de-file-index: " .. tostring(err) .. "\n") end
end

function M.main(args)
  args = args or {}
  local mode = "status"
  for _, a in ipairs(args) do
    if a == "--refresh" then
      mode = "refresh"
    elseif a == "--status" then
      mode = "status"
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-file-index [--refresh | --status]")
      print("  Maintains the persistent, hidden-directory-free launcher file index.")
      return
    else
      io.stderr:write("signal-de-file-index: unknown option " .. tostring(a) .. "\n")
      os.exit(2)
    end
  end
  if mode == "refresh" then
    local ok, count = FileIndex.refresh()
    if not ok then
      if count ~= "already running" then
        log_error("refresh failed: " .. tostring(count))
        os.exit(1)
      end
      return
    end
    return
  end
  local count, age = FileIndex.stamp_info()
  if not count then
    print("file index: not built")
  else
    print(string.format("file index: %d files, age %ds", count, age))
  end
end

return M
