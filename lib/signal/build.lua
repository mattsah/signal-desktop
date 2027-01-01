-- Build-from-source recipes for every Signal dependency.
-- Sources are expected under ~/.cache/signal-de/deps (downloaded first by download.lua).
-- Already-satisfied dependencies are skipped unless opts.rebuild is set.
local S = require("signal")
local U = require("signal.util")
local D = require("signal.deps")
local Sudo = require("signal.sudo")

local M = {}

-- Prefer rustup-managed shims in ~/.cargo/bin over any distro Rust.
local function rust_bin(name)
  local home_bin = S.HOME .. "/.cargo/bin/" .. name
  if U.exists(home_bin) then return home_bin end
  return U.which(name)
end

local function extract_tar(archive, dest, strip)
  U.mkdir(dest)
  local cmd = "tar -xzf " .. U.shell_quote(archive) .. (strip and (" --strip-components=" .. strip) or "") ..
              " -C " .. U.shell_quote(dest)
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if not ok then return nil, "extract failed: " .. U.truncate(out, 300) end
  return true
end

M.NIRI_PATCH = S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"
-- Marker present in the final text-only hold-Super helper build. Keep in sync
-- with the compiled overlay symbols so an older staged binary is not treated
-- as current just because it still carries the old completion marker.
M.NIRI_PATCH_MARKER = "niri::ui::hotkey_overlay::HelperWord"
M.NIRI_PATCH_STAMP = S.CACHE .. "/niri-patch.sha256"
M.NIRI_TARGET = S.CACHE .. "/niri-target"

local function file_sha(path)
  local ok, _, out = U.run("sha256sum " .. U.shell_quote(path) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if not ok then return nil end
  return (out or ""):match("^([0-9a-fA-F]+)")
end

local function patch_sha()
  local ok, _, out = U.run("sha256sum " .. U.shell_quote(M.NIRI_PATCH) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if not ok then return nil end
  return (out or ""):match("^([0-9a-fA-F]+)")
end

local function apply_niri_patch(src, log)
  if not U.exists(M.NIRI_PATCH) then
    return false, "missing Niri patch: " .. M.NIRI_PATCH
  end
  -- Already applied? Reverse dry-run succeeds only when all hunks are present.
  local applied = U.run("patch -d " .. U.shell_quote(src) .. " -p1 --reverse --dry-run --batch -f < " ..
                        U.shell_quote(M.NIRI_PATCH), { log = "/dev/null" })
  if applied then return true end

  log("applying Niri opacity fade animation patch")
  local ok, _, out = U.run("patch -d " .. U.shell_quote(src) .. " -p1 --batch --forward < " ..
                           U.shell_quote(M.NIRI_PATCH), { log = "/dev/null" })
  if not ok then
    return false, "Niri patch failed: " .. U.truncate(out, 300)
  end
  return true
end

-- Build pinned Niri from cargo (with our opacity-fade patch) and install it.
function M.build_niri(log, opts)
  opts = opts or {}
  local e = D.upstream.niri
  local archive = S.DEPS .. "/" .. e.archive
  local src = S.DEPS .. "/" .. e.srcdir

  if not U.exists(src .. "/Cargo.toml") then
    log("extracting " .. e.name .. " " .. e.version)
    local ok, err = extract_tar(archive, S.DEPS, false)
    if not ok then return false, err end
    if not U.exists(src .. "/Cargo.toml") then
      return false, "expected " .. src .. "/Cargo.toml after extraction"
    end
  end

  local okp, errp = apply_niri_patch(src, log)
  if not okp then
    -- A previously cached source tree may already carry an older version of
    -- the patch. Re-extract the pristine tarball and try once more.
    log("resetting cached Niri source for updated patch")
    U.rm(src)
    local okx, errx = extract_tar(archive, S.DEPS, false)
    if not okx then return false, errx end
    okp, errp = apply_niri_patch(src, log)
    if not okp then return false, errp end
  end

  local cargo = rust_bin("cargo")
  if not cargo then
    return false, "cargo not found (run the Rust/rustup bootstrap first)"
  end

  log("cargo build --release --locked (first build takes a few minutes)")
  local build_log = opts.log_file or (S.LOGS .. "/niri-build.log")
  local cmd = "CARGO_BUILD_JOBS=" .. U.shell_quote(U.cargo_jobs({ per_job_gb = 4, max = 2 })) .. " CARGO_TARGET_DIR=" .. U.shell_quote(M.NIRI_TARGET) ..
              " " .. U.shell_quote(cargo) .. " build --release --locked --manifest-path " ..
              U.shell_quote(src .. "/Cargo.toml")
  local ok, _, out = U.run(cmd, { log = build_log, append = opts.log_file ~= nil })
  if not ok then return false, "cargo build failed (see " .. build_log .. "): " .. U.truncate(out, 300) end

  log("installing " .. D.NIRI_BIN)
  local built = M.NIRI_TARGET .. "/release/niri"
  local ok2, _, out2 = U.run(Sudo.prefix() .. "install -m 0755 " .. U.shell_quote(built) ..
                             " " .. U.shell_quote(D.NIRI_BIN), { log = "/dev/null" })
  if not ok2 then return false, "niri install failed: " .. U.truncate(out2, 300) end
  local sha = patch_sha()
  local built_sha = file_sha(built)
  if sha and built_sha then
    U.mkdir(S.CACHE)
    U.write(M.NIRI_PATCH_STAMP, sha .. " " .. built_sha .. "\n")
  end
  log("note: log out and back in to start the new compositor binary")
  return true
end

M.ALACRITTY_TARGET = S.CACHE .. "/alacritty-target"

function M.alacritty_current()
  local bin = D.ALACRITTY_BIN
  if not U.exists(bin) then return false end
  local p = io.popen(U.shell_quote(bin) .. " --version 2>/dev/null")
  if not p then return false end
  local ver = p:read("*l") or ""
  p:close()
  if not ver:find(D.ALACRITTY_VERSION:gsub("^v", ""), 1, true) then return false end
  return true
end

-- Build pinned Alacritty (Wayland-only, no Python) from cargo and install it.
function M.build_alacritty(log, opts)
  opts = opts or {}
  local e = D.upstream.alacritty
  local archive = S.DEPS .. "/" .. e.archive
  local src = S.DEPS .. "/" .. e.srcdir

  if not U.exists(src .. "/Cargo.toml") then
    log("extracting " .. e.name .. " " .. e.version)
    local ok, err = extract_tar(archive, S.DEPS, false)
    if not ok then return false, err end
    if not U.exists(src .. "/Cargo.toml") then
      return false, "expected " .. src .. "/Cargo.toml after extraction"
    end
  end

  local cargo = rust_bin("cargo")
  if not cargo then
    return false, "cargo not found (run the Rust/rustup bootstrap first)"
  end

  log("cargo build --release --locked --no-default-features --features=wayland (first build takes a few minutes)")
  local build_log = opts.log_file or (S.LOGS .. "/alacritty-build.log")
  local cmd = "CARGO_BUILD_JOBS=" .. U.shell_quote(U.cargo_jobs({ per_job_gb = 3, max = 3 })) .. " CARGO_TARGET_DIR=" .. U.shell_quote(M.ALACRITTY_TARGET) ..
              " " .. U.shell_quote(cargo) ..
              " build --release --locked --no-default-features --features=wayland" ..
              " --manifest-path " .. U.shell_quote(src .. "/Cargo.toml")
  local ok, _, out = U.run(cmd, { log = build_log, append = opts.log_file ~= nil })
  if not ok then return false, "alacritty cargo build failed (see " .. build_log .. "): " .. U.truncate(out, 300) end

  log("installing " .. D.ALACRITTY_BIN .. " + terminfo/desktop entry")
  local built = M.ALACRITTY_TARGET .. "/release/alacritty"
  local SU = Sudo.prefix()
  local desktop = U.read(src .. "/extra/linux/Alacritty.desktop") or
    "[Desktop Entry]\nType=Application\nExec=alacritty\n"
  desktop = desktop:gsub("TryExec=alacritty", "TryExec=" .. D.ALACRITTY_BIN)
  desktop = desktop:gsub("Exec=alacritty", "Exec=" .. D.ALACRITTY_BIN)
  desktop = desktop:gsub("Icon=Alacritty", "Icon=signal-de-alacritty")
  desktop = desktop:gsub("StartupWMClass=Alacritty", "StartupWMClass=signal-de-alacritty")
  local desktop_tmp = S.CACHE .. "/signal-de-alacritty.desktop"
  U.mkdir(S.CACHE)
  assert(U.write(desktop_tmp, desktop))
  local install_cmd =
    SU .. "install -m 0755 " .. U.shell_quote(built) .. " " .. U.shell_quote(D.ALACRITTY_BIN) ..
    " && " .. SU .. "install -Dm0644 " .. U.shell_quote(desktop_tmp) ..
    " /usr/share/applications/signal-de-alacritty.desktop" ..
    " && " .. SU .. "install -Dm0644 " .. U.shell_quote(src .. "/extra/logo/alacritty-term.svg") ..
    " /usr/share/icons/hicolor/scalable/apps/signal-de-alacritty.svg" ..
    " && " .. SU .. "tic -xe alacritty,alacritty-direct " .. U.shell_quote(src .. "/extra/alacritty.info")
  local ok2, _, out2 = U.run(install_cmd, { log = "/dev/null" })
  if not ok2 then return false, "alacritty install failed: " .. U.truncate(out2, 300) end
  log("note: open a new terminal window to use the rebuilt Alacritty")
  return true
end

local function record_installed(id, spec)
  pcall(function() require("signal.installed").record(id, spec) end)
end

local function record_alacritty()
  record_installed("alacritty", {
    kind = "core",
    name = "Alacritty",
    version = D.ALACRITTY_VERSION,
    files = {
      D.ALACRITTY_BIN,
      "/usr/share/applications/signal-de-alacritty.desktop",
      "/usr/share/icons/hicolor/scalable/apps/signal-de-alacritty.svg",
    },
    dirs = { M.ALACRITTY_TARGET },
  })
end

function M.ensure_alacritty(log, opts)
  opts = opts or {}
  if opts.dry_run then
    log(M.alacritty_current() and ("  ✓ alacritty " .. D.ALACRITTY_VERSION .. " already installed") or
        ("  → would cargo build alacritty " .. D.ALACRITTY_VERSION .. " -> " .. D.ALACRITTY_BIN))
    return true
  end
  if M.alacritty_current() and not opts.rebuild then
    log("alacritty " .. D.ALACRITTY_VERSION .. " already installed")
    record_alacritty()
    return true
  end
  local ok, err = M.build_alacritty(log, opts)
  if ok then record_alacritty() end
  return ok, err
end

M.REGREET_TARGET = S.CACHE .. "/regreet-target"
M.REGREET_PATCH = S.ROOT .. "/patches/regreet-0.5.0-signal-login.patch"
M.REGREET_PATCH_MARKER = "signal-regreet-clean-login-v8"
M.REGREET_GEOMETRY_PATCH = S.ROOT .. "/patches/regreet-0.5.0-signal-geometry.patch"
M.REGREET_GEOMETRY_MARKER = "signal-regreet-dynamic-geometry-v6"

function M.regreet_current()
  local bin = D.REGREET_BIN
  if not U.exists(bin) then return false end
  local ok, _, out = U.run(U.shell_quote(bin) .. " --version 2>/dev/null", { log = "/dev/null" })
  if not ok then return false end
  if not (out or ""):find(D.REGREET_VERSION, 1, true) then return false end
  for _, marker in ipairs({ M.REGREET_PATCH_MARKER, M.REGREET_GEOMETRY_MARKER }) do
    if not U.run("grep -aq " .. U.shell_quote(marker) ..
        " " .. U.shell_quote(bin) .. " 2>/dev/null", { log = "/dev/null" }) then
      return false
    end
  end
  return true
end

local function apply_patch_file(src, patch, label, log)
  if not U.exists(patch) then
    return false, "missing " .. label .. " patch: " .. patch
  end
  local applied = U.run("patch -d " .. U.shell_quote(src) .. " -p1 --reverse --dry-run --batch -f < " ..
                        U.shell_quote(patch), { log = "/dev/null" })
  if applied then return true end
  log("applying " .. label .. " patch")
  local ok, _, out = U.run("patch -d " .. U.shell_quote(src) .. " -p1 --batch --forward < " ..
                           U.shell_quote(patch), { log = "/dev/null" })
  if not ok then return false, label .. " patch failed: " .. U.truncate(out, 300) end
  return true
end

local function apply_regreet_patch(src, log)
  for _, p in ipairs({
    { M.REGREET_PATCH, "ReGreet clean login layout" },
    { M.REGREET_GEOMETRY_PATCH, "ReGreet dynamic geometry" },
  }) do
    local ok, err = apply_patch_file(src, p[1], p[2], log)
    if not ok then return false, err end
  end
  return true
end

-- Build pinned ReGreet (Rust GTK4/libadwaita greetd greeter) and install it.
function M.build_regreet(log, opts)
  opts = opts or {}
  local e = D.upstream.regreet
  local archive = S.DEPS .. "/" .. e.archive
  local src = S.DEPS .. "/" .. e.srcdir

  if not U.exists(src .. "/Cargo.toml") then
    log("extracting " .. e.name .. " " .. e.version)
    local ok, err = extract_tar(archive, S.DEPS, false)
    if not ok then return false, err end
    if not U.exists(src .. "/Cargo.toml") then
      return false, "expected " .. src .. "/Cargo.toml after extraction"
    end
  end

  local okp, errp = apply_regreet_patch(src, log)
  if not okp then
    log("resetting cached ReGreet source for updated patch")
    U.rm(src)
    local okx, errx = extract_tar(archive, S.DEPS, false)
    if not okx then return false, errx end
    okp, errp = apply_regreet_patch(src, log)
    if not okp then return false, errp end
  end

  local cargo = rust_bin("cargo")
  if not cargo then
    return false, "cargo not found (run the Rust/rustup bootstrap first)"
  end

  log("cargo build --release --locked (first build takes a few minutes)")
  local build_log = opts.log_file or (S.LOGS .. "/regreet-build.log")
  local cmd = "CARGO_BUILD_JOBS=" .. U.shell_quote(U.cargo_jobs({ per_job_gb = 2, max = 4 })) .. " CARGO_TARGET_DIR=" .. U.shell_quote(M.REGREET_TARGET) ..
              " " .. U.shell_quote(cargo) .. " build --release --locked --manifest-path " ..
              U.shell_quote(src .. "/Cargo.toml")
  local ok, _, out = U.run(cmd, { log = build_log, append = opts.log_file ~= nil })
  if not ok then return false, "regreet cargo build failed (see " .. build_log .. "): " .. U.truncate(out, 300) end

  log("installing " .. D.REGREET_BIN)
  local built = M.REGREET_TARGET .. "/release/regreet"
  local ok2, _, out2 = U.run(Sudo.prefix() .. "install -m 0755 " .. U.shell_quote(built) ..
                             " " .. U.shell_quote(D.REGREET_BIN), { log = "/dev/null" })
  if not ok2 then return false, "regreet install failed: " .. U.truncate(out2, 300) end
  return true
end

local function record_regreet()
  record_installed("regreet", {
    kind = "source",
    name = "ReGreet",
    version = D.REGREET_VERSION,
    files = { D.REGREET_BIN },
    dirs = { M.REGREET_TARGET },
  })
end

function M.ensure_regreet(log, opts)
  opts = opts or {}
  if opts.dry_run then
    log(M.regreet_current() and ("  ✓ regreet " .. D.REGREET_VERSION .. " already installed") or
        ("  → would cargo build ReGreet " .. D.REGREET_VERSION .. " -> " .. D.REGREET_BIN))
    return true
  end
  if M.regreet_current() and not opts.rebuild then
    log("ReGreet " .. D.REGREET_VERSION .. " already installed")
    record_regreet()
    return true
  end
  local ok, err = M.build_regreet(log, opts)
  if ok then record_regreet() end
  return ok, err
end

M.GTKLOCK_TARGET = S.CACHE .. "/gtklock-target"
M.GTKLOCK_PATCH = S.ROOT .. "/patches/gtklock-4.0.0-signal-geometry.patch"
M.GTKLOCK_PATCH_MARKER = "signal-gtklock-dynamic-geometry-v3"

function M.gtklock_current()
  local bin = D.GTKLOCK_BIN
  if not U.exists(bin) then return false end
  return U.run("grep -aq " .. U.shell_quote(M.GTKLOCK_PATCH_MARKER) ..
    " " .. U.shell_quote(bin) .. " 2>/dev/null", { log = "/dev/null" })
end

local function apply_gtklock_patch(src, log)
  if not U.exists(M.GTKLOCK_PATCH) then
    return false, "missing gtklock patch: " .. M.GTKLOCK_PATCH
  end
  local applied = U.run("patch -d " .. U.shell_quote(src) .. " -p1 --reverse --dry-run --batch -f < " ..
                        U.shell_quote(M.GTKLOCK_PATCH), { log = "/dev/null" })
  if applied then return true end
  log("applying gtklock dynamic-geometry patch")
  local ok, _, out = U.run("patch -d " .. U.shell_quote(src) .. " -p1 --batch --forward < " ..
                           U.shell_quote(M.GTKLOCK_PATCH), { log = "/dev/null" })
  if not ok then return false, "gtklock patch failed: " .. U.truncate(out, 300) end
  return true
end

-- Build pinned gtklock (C GTK3 ext-session-lock locker) and install it. The
-- apt package's /etc/pam.d/gtklock is reused (gtklock uses a fixed PAM service).
function M.build_gtklock(log, opts)
  opts = opts or {}
  local e = D.upstream.gtklock
  local archive = S.DEPS .. "/" .. e.archive
  local src = S.DEPS .. "/" .. e.srcdir

  if not U.exists(src .. "/meson.build") then
    log("extracting " .. e.name .. " " .. e.version)
    local ok, err = extract_tar(archive, S.DEPS, false)
    if not ok then return false, err end
    if not U.exists(src .. "/meson.build") then
      return false, "expected " .. src .. "/meson.build after extraction"
    end
  end

  local okp, errp = apply_gtklock_patch(src, log)
  if not okp then
    log("resetting cached gtklock source for updated patch")
    U.rm(src)
    local okx, errx = extract_tar(archive, S.DEPS, false)
    if not okx then return false, errx end
    okp, errp = apply_gtklock_patch(src, log)
    if not okp then return false, errp end
  end

  log("meson setup + ninja (gtklock)")
  local build_log = opts.log_file or (S.LOGS .. "/gtklock-build.log")
  local build_dir = M.GTKLOCK_TARGET
  U.rm(build_dir)
  local ok1, _, out1 = U.run("meson setup " .. U.shell_quote(build_dir) ..
    " -Dman-pages=disabled --prefix=/usr " .. U.shell_quote(src),
    { log = build_log })
  if not ok1 then
    return false, "gtklock meson setup failed (see " .. build_log .. "): " .. U.truncate(out1, 300)
  end
  local ok2, _, out2 = U.run("ninja -C " .. U.shell_quote(build_dir),
    { log = build_log, append = true })
  if not ok2 then
    return false, "gtklock ninja failed (see " .. build_log .. "): " .. U.truncate(out2, 300)
  end

  log("installing " .. D.GTKLOCK_BIN)
  local built = build_dir .. "/gtklock"
  local ok3, _, out3 = U.run(Sudo.prefix() .. "install -m 0755 " .. U.shell_quote(built) ..
                             " " .. U.shell_quote(D.GTKLOCK_BIN), { log = "/dev/null" })
  if not ok3 then return false, "gtklock install failed: " .. U.truncate(out3, 300) end
  return true
end

local function record_gtklock()
  record_installed("gtklock", {
    kind = "source",
    name = "gtklock",
    version = D.GTKLOCK_VERSION,
    files = { D.GTKLOCK_BIN },
    dirs = { M.GTKLOCK_TARGET },
  })
end

function M.ensure_gtklock(log, opts)
  opts = opts or {}
  if opts.dry_run then
    log(M.gtklock_current() and ("  ✓ gtklock " .. D.GTKLOCK_VERSION .. " already installed") or
        ("  → would build gtklock " .. D.GTKLOCK_VERSION .. " -> " .. D.GTKLOCK_BIN))
    return true
  end
  if M.gtklock_current() and not opts.rebuild then
    log("gtklock " .. D.GTKLOCK_VERSION .. " already installed")
    record_gtklock()
    return true
  end
  local ok, err = M.build_gtklock(log, opts)
  if ok then record_gtklock() end
  return ok, err
end

M.XWAYLAND_TARGET = S.CACHE .. "/xwayland-satellite-target"
M.XWAYLAND_BIN = S.LOCAL_BIN .. "/xwayland-satellite"

function M.xwayland_current()
  local bin = M.XWAYLAND_BIN
  if not U.exists(bin) then return false end
  local ver = D.XWAYLAND_SATELLITE_VERSION:gsub("^v", "")
  return U.run("grep -aq " .. U.shell_quote(ver) .. " " .. U.shell_quote(bin) ..
    " 2>/dev/null", { log = "/dev/null" })
end

-- Build pinned xwayland-satellite (rootless XWayland bridge) into ~/.local/bin.
function M.build_xwayland(log, opts)
  opts = opts or {}
  local e = D.upstream.xwayland_satellite
  local archive = S.DEPS .. "/" .. e.archive
  local src = S.DEPS .. "/" .. e.srcdir

  if not U.exists(src .. "/Cargo.toml") then
    log("extracting " .. e.name .. " " .. e.version)
    local ok, err = extract_tar(archive, S.DEPS, false)
    if not ok then return false, err end
    if not U.exists(src .. "/Cargo.toml") then
      return false, "expected " .. src .. "/Cargo.toml after extraction"
    end
  end

  local cargo = rust_bin("cargo")
  if not cargo then
    return false, "cargo not found (run the Rust/rustup bootstrap first)"
  end

  log("cargo build --release --locked (first build takes a few minutes)")
  local build_log = opts.log_file or (S.LOGS .. "/xwayland-satellite-build.log")
  local cmd = "CARGO_BUILD_JOBS=" .. U.shell_quote(U.cargo_jobs({ per_job_gb = 2, max = 4 })) .. " CARGO_TARGET_DIR=" .. U.shell_quote(M.XWAYLAND_TARGET) ..
              " " .. U.shell_quote(cargo) .. " build --release --locked --manifest-path " ..
              U.shell_quote(src .. "/Cargo.toml")
  local ok, _, out = U.run(cmd, { log = build_log, append = opts.log_file ~= nil })
  if not ok then
    return false, "xwayland-satellite cargo build failed (see " .. build_log .. "): " ..
      U.truncate(out, 300)
  end

  log("installing " .. M.XWAYLAND_BIN)
  local built = M.XWAYLAND_TARGET .. "/release/xwayland-satellite"
  U.mkdir(S.LOCAL_BIN)
  local ok2, _, out2 = U.run("install -m 0755 " .. U.shell_quote(built) .. " " ..
                             U.shell_quote(M.XWAYLAND_BIN), { log = "/dev/null" })
  if not ok2 then return false, "xwayland-satellite install failed: " .. U.truncate(out2, 300) end
  return true
end

local function record_xwayland()
  record_installed("xwayland-satellite", {
    kind = "core",
    name = "XWayland satellite",
    version = D.XWAYLAND_SATELLITE_VERSION,
    files = { M.XWAYLAND_BIN },
    dirs = { M.XWAYLAND_TARGET },
  })
end

function M.ensure_xwayland(log, opts)
  opts = opts or {}
  if opts.dry_run then
    log(M.xwayland_current() and
      ("  ✓ xwayland-satellite " .. D.XWAYLAND_SATELLITE_VERSION .. " already installed") or
      ("  → would cargo build xwayland-satellite " .. D.XWAYLAND_SATELLITE_VERSION ..
       " -> " .. M.XWAYLAND_BIN))
    return true
  end
  if M.xwayland_current() and not opts.rebuild then
    log("xwayland-satellite " .. D.XWAYLAND_SATELLITE_VERSION .. " already installed")
    record_xwayland()
    return true
  end
  local ok, err = M.build_xwayland(log, opts)
  if ok then record_xwayland() end
  return ok, err
end

-- Generic Debian source build recipe: works for ANY dependency in the manifest.
-- Downloads (.dsc + orig + debian patch) were made by download.lua.
function M.build_debian(pkg, log, opts)
  opts = opts or {}
  local dir = S.DEPS .. "/debian/" .. pkg
  local dsc
  local p = io.popen("ls -1 " .. U.shell_quote(dir) .. "/*.dsc 2>/dev/null | head -n1")
  if p then dsc = p:read("*l"); p:close() end
  if not dsc or not U.exists(dsc) then
    return false, "missing source for " .. pkg .. " (run download step first)"
  end

  local src_dir = dir .. "/build"
  if not U.exists(src_dir) then
    log("extracting Debian source: " .. pkg)
    local ok, _, out = U.run("dpkg-source -x " .. U.shell_quote(dsc) .. " " .. U.shell_quote(src_dir),
                             { log = "/dev/null" })
    if not ok then return false, "dpkg-source -x " .. pkg .. " failed: " .. U.truncate(out, 300) end
  end

  log("dpkg-buildpackage: " .. pkg)
  local build_log = opts.log_file or (S.LOGS .. "/build-" .. pkg .. ".log")
  local ok, _, out = U.run("cd " .. U.shell_quote(src_dir) .. " && dpkg-buildpackage -b -us -uc -d",
                           { log = build_log, append = opts.log_file ~= nil })
  if not ok then return false, pkg .. " source build failed (see " .. build_log .. "): " .. U.truncate(out, 300) end

  local debs = {}
  local pipe = io.popen("find " .. U.shell_quote(dir) .. " -maxdepth 1 -name '*.deb' | sort")
  if pipe then
    for line in (pipe:read("*a") .. "\n"):gmatch("(.-)\n") do
      if line ~= "" then debs[#debs + 1] = U.shell_quote(line) end
    end
    pipe:close()
  end
  if #debs == 0 then return false, pkg .. " build produced no .deb packages" end

  log("installing " .. #debs .. " built package(s) for " .. pkg)
  local ok2, _, out2 = U.run(Sudo.prefix() .. "apt-get install -y --no-install-recommends " ..
                             table.concat(debs, " "), { log = "/dev/null" })
  if not ok2 then return false, "installing built " .. pkg .. " failed: " .. U.truncate(out2, 300) end
  return true
end

function M.rust_version()
  local rustc = rust_bin("rustc")
  if not rustc then return nil end
  local ok, _, out = U.run(U.shell_quote(rustc) .. " --version 2>/dev/null", { log = "/dev/null" })
  if not ok then return nil end
  local line = (out or ""):match("^[^\n]+")
  return line and line ~= "" and line or nil
end

-- Always bootstrap the rustup-managed Rust toolchain/cargo (never distro
-- rustc/cargo packages). rustup-init is pre-downloaded by the source step;
-- existing rustup installs are updated with `rustup update`.
function M.ensure_rustup(log, opts)
  opts = opts or {}
  local cur = M.rust_version() or "not found"
  local home_bin = S.HOME .. "/.cargo/bin"
  local rustup = U.exists(home_bin .. "/rustup") and (home_bin .. "/rustup") or U.which("rustup")

  if not rustup then
    local item, err = D.rustup_item()
    if not item then return false, err end
    if opts.dry_run then
      log("  → would install rustup " .. item.version .. " (" .. item.target .. ") + Rust stable")
      return true
    end
    local init = S.DEPS .. "/" .. item.archive
    if not U.exists(init) then
      return false, "missing rustup-init (run download step first): " .. init
    end
    log("installing rustup " .. item.version .. " (profile minimal, stable toolchain)")
    local rustup_log = opts.log_file or (S.LOGS .. "/rustup.log")
    local cmd = "chmod +x " .. U.shell_quote(init) .. " && " ..
                U.shell_quote(init) .. " -y --profile minimal --default-toolchain stable"
    local ok, _, out = U.run(cmd, { log = rustup_log, append = opts.log_file ~= nil })
    if not ok then
      return false, "rustup-init failed (see " .. rustup_log .. "): " .. U.truncate(out, 300)
    end
    rustup = U.exists(home_bin .. "/rustup") and (home_bin .. "/rustup") or U.which("rustup")
    if not rustup then return false, "rustup installed but binary not found" end
    local ver = M.rust_version()
    if not ver then return false, "rustup installed but rustc not found" end
    log("rustup ready; " .. ver)
    return true
  end

  if os.getenv("SIGNAL_RUSTUP_BOOTSTRAPPED") == "1" then
    log("Rust " .. cur .. " (rustup updated during bootstrap)")
    return true
  end
  if opts.dry_run then
    log("  → would run rustup update (current: " .. cur .. ")")
    return true
  end
  log("updating Rust toolchains via rustup (current: " .. cur .. ")")
  local rustup_log = opts.log_file or (S.LOGS .. "/rustup.log")
  local ok, _, out = U.run(U.shell_quote(rustup) .. " update",
                           { log = rustup_log, append = opts.log_file ~= nil })
  if not ok then
    return false, "rustup update failed (see " .. rustup_log .. "): " .. U.truncate(out, 300)
  end
  if not M.rust_version() then
    local cmd = U.shell_quote(rustup) .. " toolchain install stable --profile minimal && " ..
                U.shell_quote(rustup) .. " default stable"
    local ok2, _, out2 = U.run(cmd, { log = rustup_log, append = opts.log_file ~= nil })
    if not ok2 then
      return false, "rustup stable install failed (see " .. rustup_log .. "): " .. U.truncate(out2, 300)
    end
  end
  log("Rust " .. (M.rust_version() or "updated"))
  return true
end

function M.niri_patched()
  local bin = D.NIRI_BIN
  if not U.exists(bin) then return false end
  if not U.run("grep -aq " .. U.shell_quote(M.NIRI_PATCH_MARKER) .. " " .. U.shell_quote(bin),
               { log = "/dev/null" }) then
    return false
  end
  local want = patch_sha()
  local have = U.read(M.NIRI_PATCH_STAMP)
  if not want or not have then return false end
  local have_patch, have_bin = have:match("^%s*([0-9a-fA-F]+)%s+([0-9a-fA-F]+)")
  if not have_patch or not have_bin or have_patch ~= want then return false end
  -- The stamp must match the installed binary itself, not just the patch.
  local installed_sha = file_sha(bin)
  if not installed_sha or installed_sha ~= have_bin then return false end
  -- If a cached build already exists and differs from the installed binary,
  -- let ./signal install refresh /usr/local/bin from it instead of skipping.
  local cached = M.NIRI_TARGET .. "/release/niri"
  if U.exists(cached) then
    local cached_sha = file_sha(cached)
    if cached_sha and cached_sha ~= installed_sha then return false end
  end
  return true
end

function M.niri_current()
  local bin = D.NIRI_BIN
  if not U.exists(bin) then return false end
  local p = io.popen(U.shell_quote(bin) .. " --version 2>/dev/null")
  if not p then return false end
  local ver = p:read("*l") or ""
  p:close()
  if not ver:find(D.NIRI_VERSION:gsub("^v", ""), 1, true) then return false end
  return M.niri_patched()
end

-- Install/verify all Debian packages; each has a source-build fallback/recipe.
function M.ensure_packages(log, opts)
  opts = opts or {}
  local packages = opts.packages or D.all_packages()
  if opts.dry_run then
    local missing, refresh = {}, {}
    for _, pkg in ipairs(packages) do
      if U.pkg_installed(pkg) then
        if opts.upgrade and not opts.from_source then
          refresh[#refresh + 1] = pkg
        end
      else
        missing[#missing + 1] = pkg
        log("  → " .. pkg .. " (would install)")
      end
    end
    if #missing > 0 then
      log(string.format("would install %d missing package%s", #missing,
        #missing == 1 and "" or "s"))
    end
    if #refresh > 0 then
      log(string.format("would refresh %d installed package%s", #refresh,
        #refresh == 1 and "" or "s"))
    end
    return true, nil, 0, #missing, #packages - #missing, #refresh
  end
  local missing, upgrades, skipped, built, installed, refreshed = {}, {}, 0, 0, 0, 0

  for _, pkg in ipairs(packages) do
    if U.pkg_installed(pkg) then
      if opts.rebuild then
        local ok, err = M.build_debian(pkg, log, opts)
        if not ok then return false, err, built, installed, skipped end
        built = built + 1
      else
        skipped = skipped + 1
        if opts.upgrade and not opts.from_source then
          upgrades[#upgrades + 1] = pkg
        end
      end
    else
      missing[#missing + 1] = pkg
    end
  end

  local apt_pkgs = {}
  for _, pkg in ipairs(missing) do apt_pkgs[#apt_pkgs + 1] = pkg end
  for _, pkg in ipairs(upgrades) do apt_pkgs[#apt_pkgs + 1] = pkg end
  if #apt_pkgs > 0 then
    log(string.format("apt-get update/install: %d new, %d refresh", #missing, #upgrades))
    if opts.from_source then
      for _, pkg in ipairs(missing) do
        local ok, err = M.build_debian(pkg, log, opts)
        if not ok then return false, err, built, installed, skipped end
        built = built + 1
      end
    else
      local SU = Sudo.prefix()
      local ok, _, out = U.run(SU .. "env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get update -qq && " ..
                               SU .. "env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends " ..
                               table.concat(apt_pkgs, " "), { log = opts.log_file or (S.LOGS .. "/apt-install.log"), append = opts.log_file ~= nil })
      if not ok then return false, "apt install failed (see " .. (opts.log_file or S.LOGS .. "/apt-install.log") .. "): " .. U.truncate(out, 300) end
      -- Report actual apt changes instead of requested packages that were
      -- already present or unchanged.
      local new_count, up_count
      for up, new in (out or ""):gmatch("(%d+) upgraded,%s+(%d+) newly installed") do
        up_count = tonumber(up)
        new_count = tonumber(new)
      end
      if new_count then installed = new_count else installed = #missing end
      refreshed = up_count or 0
    end
  end

  local changed = {}
  if installed > 0 then changed[#changed + 1] = installed .. " installed" end
  if refreshed > 0 then changed[#changed + 1] = refreshed .. " refreshed" end
  if built > 0 then changed[#changed + 1] = built .. " built from source" end
  if #changed > 0 then
    log("Debian packages: " .. table.concat(changed, ", "))
  end
  return true, nil, built, installed, skipped, refreshed
end

local function niri_resources_dir()
  local src = S.DEPS .. "/" .. D.upstream.niri.srcdir .. "/resources"
  if U.exists(src .. "/niri-session") then return src end
  local dest = S.CACHE .. "/niri-resources"
  if not U.exists(dest .. "/niri-session") then
    U.mkdir(dest)
    local archive = S.DEPS .. "/" .. D.upstream.niri.archive
    local files = {
      "resources/niri-session", "resources/niri.service", "resources/niri-shutdown.target",
    }
    local args = {}
    for _, f in ipairs(files) do
      args[#args + 1] = U.shell_quote(D.upstream.niri.srcdir .. "/" .. f)
    end
    U.run("tar -xzf " .. U.shell_quote(archive) .. " -C " .. U.shell_quote(dest) ..
          " --strip-components=2 " .. table.concat(args, " "), { log = "/dev/null" })
  end
  return dest
end

-- Transform an upstream niri resource for the Signal session. The session
-- script also sets a SIGNAL_DE_NIRI_SESSION marker in the user manager
-- environment so niri's autostart can skip units that
-- graphical-session.target already starts; niri always runs inside
-- niri-sde.service here, so INVOCATION_ID cannot tell launch paths apart.
function M.niri_resource_text(name, text)
  text = tostring(text or "")
  text = (text:gsub("%f[%w]niri%f[%W]", "niri-sde"))
  if name == "niri.service" then
    -- Launch the installed compositor by absolute path so systemd never
    -- depends on PATH resolution (e.g. a user PATH that puts /usr/local/bin
    -- ahead of ~/.local/bin could otherwise run a stale binary).
    text = text:gsub("(\nExecStart=)niri%-sde%f[%W]", "%1" .. D.NIRI_BIN)
  end
  if name == "niri-session" and not text:find("SIGNAL_DE_NIRI_SESSION", 1, true) then
    local marker = 'systemctl --user set-environment SIGNAL_DE_NIRI_SESSION=1\n'
    local anchor = "    # Import the login manager environment.\n"
    local pos = text:find(anchor, 1, true)
    if pos then
      text = text:sub(1, pos - 1) .. anchor .. marker .. text:sub(pos + #anchor)
    else
      local fallback = "if hash systemctl >/dev/null 2>&1; then\n"
      local fpos = text:find(fallback, 1, true)
      if fpos then
        local at = fpos + #fallback
        text = text:sub(1, at - 1) .. "    " .. marker .. text:sub(at)
      end
    end
  end
  if name == "niri-session" then
    -- Suppress systemctl's deprecation warning ("Calling import-environment
    -- without a list of variable names is deprecated") from the VT, but keep
    -- the output (and any real error) in the session log for later inspection.
    text = text:gsub("systemctl %-%-user import%-environment\n",
                     'mkdir -p "$HOME/.cache/signal-de/logs" && systemctl --user import-environment >> "$HOME/.cache/signal-de/logs/niri-session.log" 2>&1\n')
  end
  return text
end

-- Install niri-session + systemd user units so GDM starts niri as a user
-- service, which activates graphical-session.target (needed by portals).
function M.ensure_niri_resources(log, opts)
  opts = opts or {}
  local dir = niri_resources_dir()
  if not U.exists(dir .. "/niri-session") then
    return false, "niri session resources not found (run download step first)"
  end
  if opts.dry_run then
    log("  → would install niri-session-sde + systemd user units")
    return true
  end
  local function transformed(name)
    local text = assert(U.read(dir .. "/" .. name), "missing niri resource: " .. name)
    return M.niri_resource_text(name, text)
  end
  U.mkdir(S.CACHE)
  local session_tmp = S.CACHE .. "/niri-session-sde"
  local service_tmp = S.CACHE .. "/niri-sde.service"
  local target_tmp = S.CACHE .. "/niri-sde-shutdown.target"
  assert(U.write(session_tmp, transformed("niri-session")))
  assert(U.write(service_tmp, transformed("niri.service")))
  assert(U.write(target_tmp, transformed("niri-shutdown.target")))
  local SU = Sudo.prefix()
  local cmd = SU .. "install -m 0755 " .. U.shell_quote(session_tmp) ..
              " /usr/local/bin/niri-session-sde && " ..
              SU .. "install -Dm0644 " .. U.shell_quote(service_tmp) ..
              " /usr/lib/systemd/user/niri-sde.service && " ..
              SU .. "install -Dm0644 " .. U.shell_quote(target_tmp) ..
              " /usr/lib/systemd/user/niri-sde-shutdown.target && " ..
              "systemctl --user daemon-reload"
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if not ok then return false, "niri session resources install failed: " .. U.truncate(out, 300) end
  log("niri-session-sde + systemd user units installed")
  return true
end

local function record_niri()
  record_installed("niri", {
    kind = "core",
    name = "Niri",
    version = D.NIRI_VERSION,
    files = {
      D.NIRI_BIN,
      "/usr/local/bin/niri-session-sde",
      "/usr/lib/systemd/user/niri-sde.service",
      "/usr/lib/systemd/user/niri-sde-shutdown.target",
    },
    dirs = { M.NIRI_TARGET },
  })
end

function M.ensure_niri(log, opts)
  opts = opts or {}
  if opts.skip_niri then
    log("niri build skipped (--skip-niri)")
    return true
  end
  if opts.dry_run then
    log(M.niri_current() and ("  ✓ niri " .. D.NIRI_VERSION .. " already installed") or
        ("  → would cargo build niri " .. D.NIRI_VERSION .. " -> " .. D.NIRI_BIN))
    return M.ensure_niri_resources(log, opts)
  end
  if M.niri_current() and not opts.rebuild then
    log("niri " .. D.NIRI_VERSION .. " already installed")
    local ok, err = M.ensure_niri_resources(log, opts)
    if not ok then return false, err end
    record_niri()
    return true
  end
  local ok, err = M.build_niri(log, opts)
  if not ok then return false, err end
  local okr, errr = M.ensure_niri_resources(log, opts)
  if not okr then return false, errr end
  record_niri()
  return true
end

return M
