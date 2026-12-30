-- Step 1 of installation: download source archives for every dependency.
-- Nothing is installed or built here; sources land in ~/.cache/signal-de/deps/.
local U = require("signal.util")
local D = require("signal.deps")

local M = {}

-- Parse `apt-get source --print-uris <pkg>` output into { {url, file, sha256}, ... }
local function debian_source_uris(pkg)
  local ok, _, out = U.run("apt-get source --print-uris " .. U.shell_quote(pkg) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if not ok then return nil end
  local files = {}
  for line in (out .. "\n"):gmatch("(.-)\n") do
    local url, file, sha = line:match("^'(https?://[^']+)'%s+([^%s]+)%s+%d+%s+SHA256:([0-9a-fA-F]+)")
    if url and file then
      files[#files + 1] = { url = url, file = file, sha = sha }
    end
  end
  return #files > 0 and files or nil
end

local function sha256_of(path)
  local p = io.popen("sha256sum " .. U.shell_quote(path) .. " 2>/dev/null")
  if not p then return nil end
  local line = p:read("*l")
  p:close()
  return line and line:match("^([0-9a-fA-F]+)") or nil
end

local function fetch(url, dest, expected_sha, log)
  if U.exists(dest) and U.file_size(dest) > 256 then
    if not expected_sha or sha256_of(dest) == expected_sha then
      return "cached", nil
    end
  end
  local ok, code, output = U.run(
    "curl -fsSL --retry 2 --connect-timeout 15 -o " .. U.shell_quote(dest) .. " " .. U.shell_quote(url),
    { log = "/dev/null" })
  if not ok then
    return nil, "curl failed (" .. code .. ") for " .. url .. ": " .. U.truncate(output, 200)
  end
  if expected_sha and sha256_of(dest) ~= expected_sha then
    os.remove(dest)
    return nil, "SHA256 mismatch for " .. dest
  end
  return "downloaded", nil
end

M.fetch = fetch

function M.download_all(opts)
  opts = opts or {}
  local log = opts.log or function() end
  local dry_run = opts.dry_run == true
  local cache = require("signal").DEPS
  U.mkdir(cache .. "/debian")

  local items = {}
  local rustup, rerr = D.rustup_item()
  if not rustup then return false, rerr, 0, 0 end
  items[#items + 1] = {
    name = "rustup-init " .. rustup.version .. " (" .. rustup.target .. ")",
    dest = cache .. "/" .. rustup.archive,
    url = rustup.url,
    sha = rustup.sha,
    kind = "toolchain",
  }
  for _, entry in ipairs(D.upstream_list()) do
    local selected = not (opts.skip_niri and entry.name == "niri")
      and not (opts.skip_regreet and entry.name == "ReGreet")
    if selected then
      items[#items + 1] = { name = entry.name .. " " .. entry.version,
                            dest = cache .. "/" .. entry.archive, url = entry.url,
                            sha = entry.sha, kind = "upstream" }
    end
  end

  local packages = {}
  for _, pkg in ipairs(D.runtime) do packages[#packages + 1] = pkg end
  for _, pkg in ipairs(D.alacritty_build) do packages[#packages + 1] = pkg end
  for _, pkg in ipairs(D.lock_build) do packages[#packages + 1] = pkg end
  for _, pkg in ipairs(D.xwayland_build) do packages[#packages + 1] = pkg end
  if not opts.skip_niri then
    for _, pkg in ipairs(D.niri_build) do packages[#packages + 1] = pkg end
  end
  -- Bootstrap packages are only fetched from source when missing.
  for _, pkg in ipairs(D.bootstrap) do
    if not U.pkg_installed(pkg) then packages[#packages + 1] = pkg end
  end

  local seen = {}
  local unique = {}
  for _, pkg in ipairs(packages) do
    if not seen[pkg] then seen[pkg] = true; unique[#unique + 1] = pkg end
  end
  table.sort(unique)

  local downloaded = 0
  local cached = 0
  for i, item in ipairs(items) do
    log(string.format("[%02d/%02d] %s", i, #items + #unique, item.name))
    if dry_run then
      log("        would fetch " .. item.url)
      cached = cached + 1
    else
      local status, err = fetch(item.url, item.dest, item.sha, log)
      if status == "downloaded" then downloaded = downloaded + 1
      elseif status == "cached" then cached = cached + 1
      else return false, err, downloaded, cached end
      log("        " .. (status == "cached" and "cached" or U.format_bytes(U.file_size(item.dest))))
    end
  end

  for j, pkg in ipairs(unique) do
    local idx = #items + j
    log(string.format("[%02d/%02d] %s (Debian source)", idx, #items + #unique, pkg))
    if dry_run then
      cached = cached + 1
    else
      local files = debian_source_uris(pkg)
      if not files then
        return false, "no Debian source URI available for " .. pkg, downloaded, cached
      end
      local dir = cache .. "/debian/" .. pkg
      U.mkdir(dir)
      local all_cached = true
      for _, f in ipairs(files) do
        local dest = dir .. "/" .. f.file
        local status, err = fetch(f.url, dest, f.sha, log)
        if not status then return false, err, downloaded, cached end
        if status == "downloaded" then all_cached = false; downloaded = downloaded + 1 end
      end
      if all_cached then cached = cached + 1 end
      log("        " .. #files .. " files " .. (all_cached and "cached" or "downloaded"))
    end
  end

  log(string.format("Dependencies ready: %d downloaded, %d cached", downloaded, cached))
  return true, nil, downloaded, cached
end

return M
