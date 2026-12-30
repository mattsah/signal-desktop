-- User-local fonts installed from the pinned dependency bundles:
-- Source Sans Pro (interface) and Source Code Pro Nerd Font Mono (terminal).
local S = require("signal")
local U = require("signal.util")
local D = require("signal.deps")

local M = {}

local function fonts_dir()
  return S.DATA_HOME .. "/fonts"
end

local function version_file(dir, version)
  return U.read(dir .. "/.signal-font-version") == version .. "\n"
end

local function write_marker(dir, version)
  U.mkdir(dir)
  U.write(dir .. "/.signal-font-version", version .. "\n")
end

local function ensure_archive(entry, log, opts)
  local dest = S.DEPS .. "/" .. entry.archive
  if opts.dry_run then
    log("  → would fetch " .. entry.name .. " " .. entry.version)
    return dest, true
  end
  local status, err = require("signal.download").fetch(entry.url, dest, entry.sha, log)
  if not status then return nil, false, err end
  log("  " .. entry.name .. ": " .. (status == "cached" and "cached" or "downloaded"))
  return dest, true
end

local function install_source_sans(entry, log, opts)
  local dest = fonts_dir() .. "/SourceSansPro"
  local version = entry.version
  if version_file(dest, version) and not opts.force then
    log("  ✓ " .. entry.name .. " (already installed)")
    return true
  end
  local archive, ok, err = ensure_archive(entry, log, opts)
  if not ok then return false, err end
  if opts.dry_run then
    log("  → would install Source Sans Pro OTF files to " .. dest)
    return true
  end
  local tmp = S.CACHE .. "/fonts-source-sans.tmp"
  U.rm(tmp)
  U.mkdir(tmp)
  local ok_unzip, _, out = U.run("unzip -j -o " .. U.shell_quote(archive) ..
    " '*/OTF/*.otf' '*/LICENSE.txt' -d " .. U.shell_quote(tmp),
    { log = "/dev/null" })
  if not ok_unzip then
    U.rm(tmp)
    return false, "could not extract Source Sans Pro: " .. U.truncate(U.trim(out), 200)
  end
  U.rm(dest)
  U.mkdir(dest)
  local ok_cp = U.run("cp -f " .. U.shell_quote(tmp) .. "/* " .. U.shell_quote(dest) .. "/",
    { log = "/dev/null" })
  U.rm(tmp)
  if not ok_cp then return false, "could not copy Source Sans Pro fonts to " .. dest end
  write_marker(dest, version)
  log("  ✓ Source Sans Pro -> " .. dest)
  return true
end

local function install_source_code_pro_nerd(entry, log, opts)
  local dest = fonts_dir() .. "/SourceCodeProNerdFontMono"
  local version = entry.version
  if version_file(dest, version) and not opts.force then
    log("  ✓ " .. entry.name .. " (already installed)")
    return true
  end
  local archive, ok, err = ensure_archive(entry, log, opts)
  if not ok then return false, err end
  if opts.dry_run then
    log("  → would install Source Code Pro Nerd Font Mono files to " .. dest)
    return true
  end
  local tmp = S.CACHE .. "/fonts-source-code-pro-nerd.tmp"
  U.rm(tmp)
  U.mkdir(tmp)
  local ok_tar, _, out = U.run("tar -xJf " .. U.shell_quote(archive) ..
    " -C " .. U.shell_quote(tmp) .. " --wildcards 'SauceCodeProNerdFontMono-*.ttf' 'LICENSE.txt'",
    { log = "/dev/null" })
  if not ok_tar then
    U.rm(tmp)
    return false, "could not extract Source Code Pro Nerd Font: " .. U.truncate(U.trim(out), 200)
  end
  U.rm(dest)
  U.mkdir(dest)
  local ok_cp = U.run("cp -f " .. U.shell_quote(tmp) .. "/* " .. U.shell_quote(dest) .. "/",
    { log = "/dev/null" })
  U.rm(tmp)
  if not ok_cp then return false, "could not copy Source Code Pro Nerd Font to " .. dest end
  write_marker(dest, version)
  log("  ✓ Source Code Pro Nerd Font Mono -> " .. dest)
  return true
end

function M.install_all(log, opts)
  opts = opts or {}
  log = log or function() end
  local ok, err = install_source_sans(D.upstream.source_sans, log, opts)
  if not ok then return false, err end
  ok, err = install_source_code_pro_nerd(D.upstream.source_code_pro_nerd, log, opts)
  if not ok then return false, err end
  if not opts.dry_run and U.which("fc-cache") then
    U.run("fc-cache -f " .. U.shell_quote(fonts_dir()), { log = "/dev/null" })
  end
  if not opts.dry_run then
    pcall(function()
      require("signal.installed").record("fonts", {
        kind = "core",
        name = "Signal fonts",
        version = D.upstream.source_sans.version .. "," ..
          D.upstream.source_code_pro_nerd.version,
        dirs = {
          fonts_dir() .. "/SourceSansPro",
          fonts_dir() .. "/SourceCodeProNerdFontMono",
        },
      })
    end)
  end
  log("Fonts ready (Source Sans Pro, Source Code Pro Nerd Font Mono)")
  return true
end

return M
