-- Derive the Signal version from the latest version tag plus the number of
-- commits since that tag, folded into the patch number (for example 0.1.3).
-- Untagged checkouts start from a 0.1.0 base.
local M = {}

M.FALLBACK_VERSION = "0.1.0"

local function shell_quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function run_git(root, args)
  local cmd = "git -C " .. shell_quote(root) .. " " .. args .. " 2>/dev/null"
  local pipe = io.popen(cmd)
  if not pipe then return nil end
  local out = pipe:read("*a")
  pipe:close()
  return out
end

-- Returns the numeric version (without a leading v) for version tags such as
-- v0.2.0 or 0.2.0; other tags are ignored.
function M.version_tag(tag)
  local value = tostring(tag or ""):match("^%s*(.-)%s*$")
  local version = value:match("^[vV]?(%d+%.%d+%.%d+)$")
  return version
end

local function version_parts(version)
  local major, minor, patch = version:match("^(%d+)%.(%d+)%.(%d+)$")
  return tonumber(major), tonumber(minor), tonumber(patch)
end

local function newer_version(a, b)
  local a1, a2, a3 = version_parts(a)
  local b1, b2, b3 = version_parts(b)
  if a1 ~= b1 then return a1 > b1 end
  if a2 ~= b2 then return a2 > b2 end
  return a3 > b3
end

function M.detect(root, git_runner)
  local git = function(args)
    if git_runner then return git_runner(args) end
    return run_git(root, args)
  end

  local tags = git("tag --merged HEAD --list") or ""
  local latest_tag, latest_version = nil, nil
  for tag in tags:gmatch("[^\r\n]+") do
    local version = M.version_tag(tag)
    if version and (not latest_version or newer_version(version, latest_version)) then
      latest_tag, latest_version = tag:match("^%s*(.-)%s*$"), version
    end
  end

  if not latest_tag then return M.FALLBACK_VERSION end

  local count_text = git("rev-list --count " .. shell_quote(latest_tag) .. "..HEAD")
  local count = tonumber((count_text or ""):match("^%s*(%d+)%s*$")) or 0
  if count <= 0 then return latest_version end

  local major, minor, patch = version_parts(latest_version)
  return string.format("%d.%d.%d", major, minor, patch + count)
end

return M
