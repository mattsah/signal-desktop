-- Login greeter access: the minimal ACL that lets the greetd greeter
-- (_greetd) traverse each human user's home to reach ~/.signal-de-login-bg,
-- plus migration off the old group+chmod scheme (adding _greetd to each user's
-- primary group leaked group-read of the whole home).
--
-- Grant is surgical: only `u:_greetd:x` (traverse, no read). If the entry
-- already carries `x` (or more), we assume the user set it and leave it alone;
-- we never grant more than `x` and never touch other entries.
local S = require("signal")
local U = require("signal.util")
local Sudo = require("signal.sudo")

local M = {}

M.GREETER = "_greetd"

-- Human users (UID and primary GID both in 1000..59999), resolved from passwd
-- and group text. Pure so tests can feed fixtures without touching /etc.
function M.human_users_from(passwd_text, group_text)
  local gid_name = {}
  for line in (group_text or ""):gmatch("[^\n]+") do
    local name, gid = line:match("^([^:]*):[^:]*:(%d+):")
    if name and gid then gid_name[tonumber(gid)] = name end
  end
  local out = {}
  for line in (passwd_text or ""):gmatch("[^\n]+") do
    local name, _, uid_s, gid_s, _, home =
      line:match("^([^:]*):([^:]*):(%d+):(%d+):([^:]*):([^:]*):")
    if name and uid_s and gid_s then
      local uid, gid = tonumber(uid_s), tonumber(gid_s)
      if uid and gid and uid >= 1000 and uid < 60000 and gid >= 1000 and gid < 60000 then
        out[#out + 1] = {
          name = name, uid = uid, gid = gid,
          home = (home and home ~= "") and home or ("/home/" .. name),
          group = gid_name[gid],
        }
      end
    end
  end
  return out
end

-- Groups _greetd belongs to, from `id -Gn _greetd` output. Pure for tests.
function M.greeter_groups_from(id_output)
  local out = {}
  for name in (id_output or ""):gmatch("%S+") do out[name] = true end
  return out
end

function M.human_users()
  local _, _, passwd = U.run("getent passwd", { log = "/dev/null" })
  local _, _, group = U.run("getent group", { log = "/dev/null" })
  return M.human_users_from(passwd, group)
end

function M.greeter_groups()
  local _, _, out = U.run("id -Gn " .. M.GREETER .. " 2>/dev/null", { log = "/dev/null" })
  return M.greeter_groups_from(out)
end

-- Home mode as a three-digit string ("700"), or nil when unreadable.
function M.home_mode(home)
  if not home or not U.exists(home) then return nil end
  local _, _, out = U.run("stat -c %a " .. U.shell_quote(home), { log = "/dev/null" })
  out = U.trim(out or "")
  return out ~= "" and out or nil
end

-- Current _greetd ACL entry permissions (e.g. "x", "r-x") on a home, or nil
-- when absent or when getfacl is unavailable. Read-only.
-- Current _greetd ACL entry permissions (e.g. "x", "r-x") on a home, or nil
-- when absent or when getfacl is unavailable. Returns the *effective* perms:
-- getfacl appends "#effective:..." when the ACL mask limits the entry (e.g.
-- after a `chmod` clobbered the mask), and that is what actually takes effect.
function M.greeter_acl(home)
  if not home or not U.exists(home) then return nil end
  local ok, _, out = U.run("getfacl -cp " .. U.shell_quote(home) .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok or not out then return nil end
  local prefix = "^user:" .. M.GREETER:gsub("([^%w])", "%%%1") .. ":([^%s#]*)"
  for line in (out or ""):gmatch("[^\n]+") do
    local stored = line:match(prefix)
    if stored ~= nil then
      local effective = line:match("#effective:([^%s]*)")
      return effective or stored
    end
  end
  return nil
end

-- Live detection for the installer's confirmation questions and the grant
-- step. Returns per-user records plus derived flags.
function M.detect()
  local users = M.human_users()
  local groups = M.greeter_groups()
  local out = { users = {}, needs_grant = false, legacy_group = false, legacy_mode = false }
  for _, u in ipairs(users) do
    local mode = M.home_mode(u.home)
    local acl = M.greeter_acl(u.home)
    local in_group = u.group ~= nil and groups[u.group] == true
    local record = {
      name = u.name, home = u.home, group = u.group,
      in_group = in_group,
      mode = mode,
      acl_has_x = acl ~= nil and acl:find("x", 1, true) ~= nil,
    }
    if not record.acl_has_x then out.needs_grant = true end
    if in_group then out.legacy_group = true end
    if mode and mode ~= "750" then out.legacy_mode = true end
    out.users[#out.users + 1] = record
  end
  return out
end

-- Pure decision: whether a home needs the traverse grant — the entry is absent
-- or lacks `x`. An entry that already carries `x` (with or without more) is left
-- alone, so we never reduce a broader grant the user set themselves.
function M.needs_grant(acl_perms)
  return acl_perms == nil or not acl_perms:find("x", 1, true)
end

local function setfacl(home, args)
  return U.run(Sudo.prefix() .. "setfacl " .. args .. " " .. U.shell_quote(home),
    { log = "/dev/null" })
end

-- Ensure each home grants _greetd at least `x` (traverse). Never grants more,
-- never reduces an entry that already carries `x`.
function M.grant(log, opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true
  local users = opts.users or M.human_users()
  for _, u in ipairs(users) do
    if M.needs_grant(M.greeter_acl(u.home)) then
      if dry_run then
        log("would grant " .. M.GREETER .. " traverse access to " .. u.home)
      elseif setfacl(u.home, "-m u:" .. M.GREETER .. ":x") then
        log("granted " .. M.GREETER .. " traverse access to " .. u.home)
      end
    end
  end
  return true
end

-- Legacy: remove _greetd from each human user's primary group where present.
function M.remove_from_groups(log, opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true
  local users = opts.users or M.human_users()
  local groups = M.greeter_groups()
  for _, u in ipairs(users) do
    if u.group and groups[u.group] then
      if dry_run then
        log("would remove " .. M.GREETER .. " from group " .. u.group)
      else
        local ok = U.run(Sudo.prefix() .. "gpasswd -d " .. M.GREETER .. " " ..
          U.shell_quote(u.group), { log = "/dev/null" })
        if ok then log("removed " .. M.GREETER .. " from group " .. u.group) end
      end
    end
  end
  return true
end

-- Ensure each home is 750 so the greeter ACL can grant _greetd traverse. 750
-- keeps the group bits at r-x (the ACL mask follows them); the ACL entry itself
-- is still just `x`, and the group is the user's own private group.
function M.set_homes_750(log, opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true
  local users = opts.users or M.human_users()
  for _, u in ipairs(users) do
    local mode = M.home_mode(u.home)
    if mode and mode ~= "750" then
      if dry_run then
        log("would set " .. u.home .. " to 750 (was " .. mode .. ")")
      else
        local ok = U.run(Sudo.prefix() .. "chmod 750 " .. U.shell_quote(u.home),
          { log = "/dev/null" })
        if ok then log("set " .. u.home .. " to 750") end
      end
    end
  end
  return true
end

-- Reverse the 750 change on remove/purge: back to the stock 700.
function M.restore_homes_700(log, opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true
  local users = opts.users or M.human_users()
  for _, u in ipairs(users) do
    local mode = M.home_mode(u.home)
    if mode and mode ~= "700" then
      if dry_run then
        log("would reset " .. u.home .. " to 700 (was " .. mode .. ")")
      else
        local ok = U.run(Sudo.prefix() .. "chmod 700 " .. U.shell_quote(u.home),
          { log = "/dev/null" })
        if ok then log("reset " .. u.home .. " to 700") end
      end
    end
  end
  return true
end

-- Remove our _greetd ACL entry (purge/remove). Removing the only named entry
-- collapses the ACL back to plain Unix permissions automatically.
function M.restore(log, opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true
  local users = opts.users or M.human_users()
  for _, u in ipairs(users) do
    local acl = M.greeter_acl(u.home)
    if acl ~= nil then
      if dry_run then
        log("would remove " .. M.GREETER .. " ACL from " .. u.home)
      elseif setfacl(u.home, "-x u:" .. M.GREETER) then
        log("removed " .. M.GREETER .. " ACL from " .. u.home)
      end
    end
  end
  return true
end

return M
