-- Local Debian metapackage (signal-de) so apt owns the dependency graph.
-- Newly pulled-in packages are marked automatic and can be removed by the
-- user's normal `apt remove signal-de && apt autoremove` when no longer needed;
-- packages the user installed manually keep their manual flag.
local S = require("signal")
local U = require("signal.util")
local Sudo = require("signal.sudo")

local M = {}

M.NAME = "signal-de"

local function normalize(packages)
  local seen, out = {}, {}
  for _, pkg in ipairs(packages or {}) do
    if pkg and pkg ~= "" and not seen[pkg] then
      seen[pkg] = true
      out[#out + 1] = pkg
    end
  end
  table.sort(out)
  return out
end

-- Complete package set for the selected recommended apps plus fixed
-- bootstrap/runtime/build dependencies.
function M.package_list(extra)
  local D = require("signal.deps")
  local Rec = require("signal.recommended_apps")
  local all = {}
  local function add(group)
    if not group then return end
    for _, pkg in ipairs(group) do all[#all + 1] = pkg end
  end
  add(D.bootstrap)
  add(D.runtime)
  add(D.niri_build)
  add(D.alacritty_build)
  add(D.lock_build)
  add(D.xwayland_build)
  add(Rec.apt_packages())
  add(extra)
  return normalize(all)
end

function M.installed()
  return U.pkg_installed(M.NAME)
end

function M.installed_version()
  return U.pkg_version(M.NAME)
end

function M.next_version(old, opts)
  opts = opts or {}
  local base_version = tostring(opts.base or S.VERSION)
  local timestamp = tostring(opts.timestamp or os.time())
  local function greater(a, b)
    if opts.greater then return opts.greater(a, b) end
    return U.run("dpkg --compare-versions " .. U.shell_quote(a) ..
      " gt " .. U.shell_quote(b), { log = "/dev/null" })
  end

  local base_no_epoch = base_version .. "+" .. timestamp
  if not old or old == "" then return base_no_epoch end

  -- Preserve an existing epoch, then only add one when the Signal version
  -- moved backwards relative to an installed local metapackage (for example
  -- 0.2.0 -> 0.1.0). Otherwise the apt version comparison can never succeed.
  local old_epoch = tonumber(old:match("^(%d+):")) or 0
  local prefix = old_epoch > 0 and (tostring(old_epoch) .. ":") or ""
  local base = prefix .. base_no_epoch
  for attempt = 0, 5 do
    local version = attempt == 0 and base or (base .. "." .. tostring(attempt))
    if greater(version, old) then return version end
  end
  return tostring(old_epoch + 1) .. ":" .. base_no_epoch
end

local function wrap_field(field, items)
  local lines = {}
  local line = field .. ":"
  for i, item in ipairs(items) do
    local piece = " " .. item .. (i < #items and "," or "")
    if #line + #piece > 78 and line ~= field .. ":" then
      lines[#lines + 1] = line
      line = " " .. item .. (i < #items and "," or "")
    else
      line = line .. piece
    end
  end
  lines[#lines + 1] = line
  return table.concat(lines, "\n")
end

function M.control(packages, version)
  return table.concat({
    "Package: " .. M.NAME,
    "Version: " .. version,
    "Architecture: all",
    "Maintainer: Signal Desktop <signal-de@localhost>",
    "Section: metapackages",
    "Priority: optional",
    wrap_field("Depends", packages),
    "Description: Signal Desktop environment metapackage",
    " Installs the Debian packages used by Signal Desktop. Removing this",
    " metapackage with apt remove signal-de and then running apt autoremove",
    " removes dependencies that are no longer needed by other packages.",
    "",
  }, "\n")
end

function M.build(packages, log, opts)
  opts = opts or {}
  packages = normalize(packages or M.package_list())
  local old = M.installed_version()
  local version = opts.version or M.next_version(old, opts)
  local base = S.CACHE .. "/meta-packages/" .. M.NAME .. "_" .. version .. "_all"
  local deb = base .. ".deb"
  U.mkdir(S.CACHE .. "/meta-packages")
  U.rm(base)
  U.mkdir(base .. "/DEBIAN")
  local ok, err = U.write(base .. "/DEBIAN/control", M.control(packages, version))
  if not ok then return nil, err end
  -- Single shell sources shipped in the system package; generated from the
  -- same user-path list as the systemd user environment. Bash/zsh source the
  -- guarded POSIX file; fish loads the vendor_conf.d symlink automatically.
  local ShellPrompt = require("signal.shell_prompt")
  for _, asset in ipairs({
    { "usr/share/signal-de/shell/signal-de.sh", ShellPrompt.shell_path_block() },
    { "usr/share/signal-de/shell/signal-de.fish", ShellPrompt.fish_path_block() },
  }) do
    local dst = base .. "/" .. asset[1]
    U.mkdir(dst:match("^(.*)/[^/]+$"))
    assert(U.write(dst, asset[2]))
  end
  local fish_link = base .. "/usr/share/fish/vendor_conf.d/signal-de.fish"
  U.mkdir(fish_link:match("^(.*)/[^/]+$"))
  os.remove(fish_link)
  local okl = U.run("ln -s ../../signal-de/shell/signal-de.fish " ..
    U.shell_quote(fish_link), { log = "/dev/null" })
  if not okl then return nil, "could not add fish shell integration link" end
  os.remove(deb)
  local okb, _, out = U.run("dpkg-deb --build --root-owner-group " ..
    U.shell_quote(base) .. " " .. U.shell_quote(deb), { log = "/dev/null" })
  if not okb then
    return nil, "could not build metapackage: " .. U.truncate(U.trim(out), 240)
  end
  if log then
    log("built metapackage " .. M.NAME .. " " .. version .. " (" ..
      #packages .. " dependencies)")
  end
  return deb, version
end

function M.ensure(packages, log, opts)
  opts = opts or {}
  log = log or function() end
  packages = normalize(packages or M.package_list())
  if opts.dry_run then
    log("would register metapackage " .. M.NAME .. " (" ..
      #packages .. " dependencies)")
    return true
  end
  local old_version = M.installed_version()
  local deb, version = M.build(packages, log, opts)
  if not deb then return false, version end
  local log_path = opts.log_file or (S.LOGS .. "/apt-install.log")
  local SU = Sudo.prefix()
  local cmd = SU .. "env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get update -qq && " ..
    SU .. "env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends " ..
    U.shell_quote(deb)
  local ok, _, out = U.run(cmd, { log = log_path, append = opts.log_file ~= nil })
  if not ok then
    return false, "metapackage install failed (see " .. log_path .. "): " ..
      U.truncate(out or "", 300)
  end
  local new_count, up_count
  for up, new in (out or ""):gmatch("(%d+) upgraded,%s+(%d+) newly installed") do
    up_count = tonumber(up)
    new_count = tonumber(new)
  end
  local installed = new_count or 0
  local refreshed = up_count or 0
  -- Do not report the metapackage itself as an installed/refreshed dependency.
  if old_version == nil and installed > 0 then installed = installed - 1 end
  if old_version ~= nil and old_version ~= version and refreshed > 0 then
    refreshed = refreshed - 1
  end
  local parts = {}
  if installed > 0 then parts[#parts + 1] = installed .. " installed" end
  if refreshed > 0 then parts[#parts + 1] = refreshed .. " refreshed" end
  if #parts > 0 then
    log("Debian packages: " .. table.concat(parts, ", "))
  end
  return true, nil, installed, refreshed, version
end

return M
