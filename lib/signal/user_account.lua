-- Local user account metadata via AccountsService (org.freedesktop.Accounts).
local S = require("signal")
local U = require("signal.util")

local M = {}

local function uid()
  local _, _, out = U.run("id -u 2>/dev/null", { log = "/dev/null" })
  return tonumber((out or ""):match("(%d+)")) or 1000
end

local function object_path()
  return "/org/freedesktop/Accounts/User" .. tostring(uid())
end

local function unquote(s)
  if not s then return nil end
  s = s:gsub('\\"', '"'):gsub("\\\\", "\\")
  return s
end

local function get_prop(name)
  local ok, _, out = U.run("busctl --system get-property org.freedesktop.Accounts " ..
    object_path() .. " org.freedesktop.Accounts.User " .. name .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok then return nil end
  return unquote((out or ""):match('^s%s+"(.*)"%s*$')) or ""
end

local function call(method, value)
  local ok, _, out = U.run("busctl --system call org.freedesktop.Accounts " ..
    object_path() .. " org.freedesktop.Accounts.User " .. method .. " s " ..
    U.shell_quote(tostring(value or "")) .. " 2>&1", { log = "/dev/null" })
  if not ok then
    return false, U.trim(out or "account update failed")
  end
  return true
end

local function username()
  local _, _, out = U.run("id -un 2>/dev/null", { log = "/dev/null" })
  return U.trim(out or "")
end

function M.info()
  return {
    user = username(),
    real_name = get_prop("RealName") or "",
    email = get_prop("Email") or "",
    location = get_prop("Location") or "",
    home = get_prop("HomeDirectory") or S.HOME,
    shell = get_prop("Shell") or "",
  }
end

function M.update(fields)
  local steps = {
    { "RealName", "SetRealName" },
    { "Email", "SetEmail" },
    { "Location", "SetLocation" },
  }
  for _, step in ipairs(steps) do
    if fields[step[1]] ~= nil then
      local ok, err = call(step[2], fields[step[1]])
      if not ok then return false, err end
    end
  end
  return true
end

return M
