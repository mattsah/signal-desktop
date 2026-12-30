-- Installed-build metadata for detecting when the checkout or patched Niri
-- binary has moved ahead of the last completed install/update.
local S = require("signal")
local U = require("signal.util")
local JSON = require("signal.json")

local M = {}

M.FILE = S.CACHE .. "/installed-build.json"

local function short(hash)
  if not hash or hash == "" then return "unknown" end
  return tostring(hash):sub(1, 7)
end

local function file_sha(path)
  if not path or not U.exists(path) then return nil end
  local ok, _, out = U.run("sha256sum " .. U.shell_quote(path) .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok then return nil end
  local sha = U.trim(out):match("^([0-9a-fA-F]+)")
  return sha
end

function M.current_head(root)
  local ok, _, out = U.run(
    "git -C " .. U.shell_quote(root or S.ROOT) .. " rev-parse HEAD 2>/dev/null",
    { log = "/dev/null" })
  if not ok then return nil end
  local head = U.trim(out)
  if head:match("^[0-9a-fA-F]+$") then return head end
  return nil
end

function M.patch_sha()
  local ok, Build = pcall(require, "signal.build")
  local path = ok and Build and Build.NIRI_PATCH or nil
  return file_sha(path)
end

function M.read()
  local text = U.read(M.FILE)
  if not text or text == "" then return nil end
  local ok, data = pcall(JSON.decode, text)
  if ok and type(data) == "table" then return data end
  return nil
end

function M.record(opts)
  opts = opts or {}
  local root = opts.root or S.ROOT
  local data = {
    head = M.current_head(root),
    branch = M.branch(root),
    niri_patch_sha = M.patch_sha(),
    recorded_at = os.time(),
  }
  if not data.head and not data.niri_patch_sha then return false end
  U.mkdir(S.CACHE)
  local tmp = M.FILE .. ".tmp." .. tostring(os.time())
  if not U.write(tmp, JSON.encode(data) .. "\n") then return false end
  if not os.rename(tmp, M.FILE) then
    os.remove(tmp)
    return false
  end
  return true
end

function M.branch(root)
  local ok, _, out = U.run(
    "git -C " .. U.shell_quote(root or S.ROOT) ..
      " rev-parse --abbrev-ref HEAD 2>/dev/null", { log = "/dev/null" })
  if not ok then return nil end
  local branch = U.trim(out)
  return branch ~= "" and branch or nil
end

function M.commits_between(from_head, to_head, root)
  if not from_head or not to_head then return 0 end
  local ok, _, out = U.run(
    "git -C " .. U.shell_quote(root or S.ROOT) ..
      " rev-list --count " .. U.shell_quote(from_head .. ".." .. to_head) ..
      " 2>/dev/null", { log = "/dev/null" })
  if not ok then return 0 end
  return tonumber(U.trim(out):match("^(%d+)")) or 0
end

local function resolve_ref(root, ref)
  local ok, _, out = U.run(
    "git -C " .. U.shell_quote(root or S.ROOT) ..
      " rev-parse --verify --quiet " .. U.shell_quote(ref) .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok then return nil end
  local hash = U.trim(out)
  if hash:match("^[0-9a-fA-F]+$") then return hash end
  return nil
end

-- Resolve the upstream origin branch without touching the working tree.
function M.upstream(root, branch)
  root = root or S.ROOT
  local ok_r, _, remotes = U.run(
    "git -C " .. U.shell_quote(root) .. " remote 2>/dev/null",
    { log = "/dev/null" })
  local remote = nil
  if ok_r then
    for line in (remotes or ""):gmatch("[^\n]+") do
      local name = U.trim(line)
      if name ~= "" then
        if name == "origin" then remote = "origin"; break end
        remote = remote or name
      end
    end
  end
  if not remote then return nil, nil end
  local candidates = {}
  local ok_u, _, upstream = U.run(
    "git -C " .. U.shell_quote(root) ..
      " rev-parse --abbrev-ref --symbolic-full-name @{u} 2>/dev/null",
    { log = "/dev/null" })
  if ok_u and U.trim(upstream) ~= "" then
    candidates[#candidates + 1] = U.trim(upstream)
  end
  if branch and branch ~= "" and branch ~= "HEAD" then
    candidates[#candidates + 1] = remote .. "/" .. branch
  end
  candidates[#candidates + 1] = remote .. "/main"
  candidates[#candidates + 1] = remote .. "/master"
  candidates[#candidates + 1] = remote .. "/HEAD"
  local seen = {}
  for _, ref in ipairs(candidates) do
    if not seen[ref] then
      seen[ref] = true
      local hash = resolve_ref(root, ref)
      if hash then return ref, hash end
    end
  end
  return nil, nil
end

function M.niri_patch_sha()
  local ok, _, out = U.run(
    "sha256sum " .. U.shell_quote(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch") ..
      " 2>/dev/null", { log = "/dev/null" })
  if not ok then return nil end
  return U.trim(out or ""):match("^([0-9a-fA-F]+)")
end

-- Current patched-Niri state: does the installed binary match the patch?
-- Returns { installed = sha, wanted = sha, matches = bool } or nil.
function M.niri_state(opts)
  opts = opts or {}
  local wanted = opts.niri_patch_sha
  if wanted == nil then wanted = M.niri_patch_sha() end
  local stamp_text = U.read(S.CACHE .. "/niri-patch.sha256")
  local have_patch, have_bin = (stamp_text or ""):match("^%s*([0-9a-fA-F]+)%s+([0-9a-fA-F]+)")
  if not wanted or not have_patch then return nil end
  local installed_sha = opts.installed_niri_sha
  if installed_sha == nil then
    installed_sha = file_sha("/usr/local/bin/niri-sde")
  end
  return {
    installed_patch = have_patch,
    installed_bin = installed_sha,
    wanted = wanted,
    matches = have_patch == wanted and (installed_sha == nil or installed_sha == have_bin),
  }
end

function M.evaluate(info)
  info = info or {}
  local reasons = {}
  -- Build notices are about local checkout drift: the installed build
  -- (`installed-build.json`) no longer matches what is checked out. Remote
  -- commits are handled by the separate "Signal update available" notice.
  local local_delta = tonumber(info.local_ahead) or 0
  if local_delta > 0 then
    reasons[#reasons + 1] = "local checkout has " .. tostring(local_delta) ..
      " commit" .. (local_delta == 1 and "" or "s") ..
      " since the installed build (" .. short(info.installed_head) ..
      " → " .. short(info.local_head) .. ")"
  end
  local niri_matches = info.niri_matches
  if niri_matches == false then
    reasons[#reasons + 1] = "Niri patch changed since the installed compositor was built"
  end
  return {
    stale = #reasons > 0,
    reasons = reasons,
    installed_head = info.installed_head,
    local_head = info.local_head,
    local_ahead = local_delta,
    niri_matches = niri_matches,
  }
end

function M.status(opts)
  opts = opts or {}
  local root = opts.root or S.ROOT
  local marker = opts.marker
  if marker == nil then marker = M.read() end
  local installed_head = opts.installed_head or (marker and marker.head)
  if not installed_head then
    local ok, Update = pcall(require, "signal.update")
    local st = ok and Update and Update.read_state() or nil
    if st and st.installed_at and st.head then installed_head = st.head end
  end
  local local_head = opts.local_head
  if local_head == nil then local_head = M.current_head(root) end
  local local_ahead = opts.local_ahead
  if local_ahead == nil then
    local_ahead = M.commits_between(installed_head, local_head, root)
  end
  local niri_matches = opts.niri_matches
  if niri_matches == nil then
    local ns = opts.niri_state
    if ns == nil then ns = M.niri_state() end
    if ns then niri_matches = ns.matches end
  end
  return M.evaluate({
    installed_head = installed_head,
    local_head = local_head,
    local_ahead = local_ahead,
    niri_matches = niri_matches,
  })
end

return M
