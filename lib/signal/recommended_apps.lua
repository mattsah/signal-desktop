-- Curated optional applications: distinct from required runtime dependencies.
-- Preference order is GTK4 first, then Rust/TUI apps; Rust utilities build via
-- cargo so Update Signal can rebuild them from upstream.
local S = require("signal")
local U = require("signal.util")
local Preferred = require("signal.preferred_apps")

local M = {}

local RUST_BUILD_DEPS = {
  "gcc", "g++", "make", "cmake", "clang", "lld", "llvm", "pkg-config",
  "libasound2-dev", "libdbus-1-dev", "libfontconfig-dev", "libgit2-dev",
  "libglib2.0-dev", "libssl-dev", "libva-dev", "libvulkan1",
  "libwayland-dev", "libx11-xcb-dev", "libxkbcommon-x11-dev",
  "libzstd-dev", "libxkbcommon-dev", "libx11-dev", "libxcb1-dev",
  "libxcb-shape0-dev", "libxcb-xfixes0-dev", "libxcursor-dev",
  "libsqlite3-dev", "jq", "git", "curl", "gettext-base",
  "elfutils", "musl-tools", "musl-dev", "build-essential", "patch",
  "pipewire", "xdg-desktop-portal",
}

M.APPS = {
  {
    id = "regreet", role_label = "Login screen", name = "ReGreet",
    package = "greetd", source = "source", rust = true,
    build_deps = {
      "build-essential", "pkg-config", "libglib2.0-dev", "libgtk-4-dev",
      "libadwaita-1-dev", "libseccomp-dev", "liblcms2-dev", "gettext",
      "greetd", "accountsservice", "glycin-loaders",
    },
    detail = "GTK4 · patched greetd login screen",
  },
  {
    id = "firefox-esr", role = "browser", name = "Firefox ESR",
    package = "firefox-esr", source = "apt",
    desktop_ids = { "firefox-esr.desktop", "firefox.desktop" },
    detail = "Gecko · themed + media bridge",
  },
  {
    id = "nautilus", role = "files", name = "Nautilus",
    package = "nautilus", source = "apt",
    desktop_ids = { "org.gnome.Nautilus.desktop" },
    detail = "GTK4 · clean and familiar",
  },
  {
    id = "gnome-calculator", role = "calculator", name = "GNOME Calculator",
    package = "gnome-calculator", source = "apt",
    desktop_ids = { "org.gnome.Calculator.desktop" },
    detail = "GTK4 · libadwaita · scientific calculator",
  },
  {
    id = "gnome-text-editor", role = "editor", name = "GNOME Text Editor",
    package = "gnome-text-editor", source = "apt",
    desktop_ids = { "org.gnome.TextEditor.desktop" },
    detail = "GTK4 · Adwaita · simple editor",
  },
  {
    id = "manuscript", role = "markdown", name = "Manuscript",
    package = "manuscript", source = "source", rust = true,
    git_url = "https://gitlab.com/ilshat-apps/manuscript.git",
    git_ref = "d45870355a4777d5e25d0d1eb20c1c8543bb550f",
    patch = S.ROOT .. "/patches/manuscript-1.8.0-signal-theme.patch",
    source_dir = S.CACHE .. "/recommended-src/manuscript",
    build_cmd = "make install",
    cargo_bin = "manuscript",
    cargo_jobs = { per_job_gb = 2, max = 4 },
    binary = S.HOME .. "/.local/bin/manuscript",
    build_deps = {
      "build-essential", "pkg-config", "libgtk-4-dev", "libadwaita-1-dev",
      "libgtksourceview-5-dev", "libsoup-3.0-dev", "libpango1.0-dev",
      "libspelling-1-dev", "libonig-dev", "libglib2.0-dev",
      "desktop-file-utils",
    },
    desktop_ids = { "io.gitlab.ilshat_apps.manuscript.desktop" },
    artifacts = {
      files = {
        S.HOME .. "/.local/share/metainfo/io.gitlab.ilshat_apps.manuscript.metainfo.xml",
        S.HOME .. "/.local/share/icons/hicolor/scalable/apps/io.gitlab.ilshat_apps.manuscript.svg",
        S.HOME .. "/.local/share/licenses/manuscript/LICENSE",
      },
      dirs = { S.HOME .. "/.local/share/licenses/manuscript" },
    },
    match_tokens = { "manuscript" },
    detail = "GTK4 · split preview",
  },
  {
    id = "flectar-mail", roles = { "mail", "calendar", "contacts" }, name = "Flectar Mail",
    package = "flectar-mail", source = "source", rust = true,
    git_url = "https://github.com/flectar/mail.git",
    git_ref = "v0.1.0-beta.2",
    patch = S.ROOT .. "/patches/flectar-v0.1.0-beta.2-goa-bridge.patch",
    source_dir = S.CACHE .. "/recommended-src/flectar-mail",
    target_dir = S.CACHE .. "/flectar-mail-target",
    cargo_jobs = { per_job_gb = 8, max = 2 },
    cargo_lto = "off",
    cargo_bin = "flectar-mail",
    binary = S.HOME .. "/.local/bin/flectar-mail",
    desktop_file = "resources/com.flectar.mail.desktop",
    desktop_id = "com.flectar.mail.desktop",
    desktop_files = {
      { src = "resources/com.flectar.mail.calendar.desktop",
        id = "com.flectar.mail.calendar.desktop" },
      { src = "resources/com.flectar.mail.contacts.desktop",
        id = "com.flectar.mail.contacts.desktop" },
    },
    role_desktop_ids = {
      mail = "com.flectar.mail.desktop",
      calendar = "com.flectar.mail.calendar.desktop",
      contacts = "com.flectar.mail.contacts.desktop",
    },
    icon_file = "resources/app-icon/flectar-mail-masked-512.png",
    icon_name = "com.flectar.mail",
    build_deps = RUST_BUILD_DEPS,
    desktop_ids = {
      "com.flectar.mail.desktop",
      "com.flectar.mail.calendar.desktop",
      "com.flectar.mail.contacts.desktop",
    },
    match_tokens = { "flectar" },
    detail = "Rust · native Slint UI · GOA-backed",
  },
  {
    id = "loupe", role = "images", name = "Loupe",
    package = "loupe", source = "apt", rust = true,
    desktop_ids = { "org.gnome.Loupe.desktop" },
    detail = "GTK4 · Rust · quick viewer",
  },
  {
    id = "amberol", role = "music", name = "Amberol",
    package = "amberol", source = "apt", rust = true,
    extra_packages = {
      "gstreamer1.0-libav", "gstreamer1.0-plugins-base",
      "gstreamer1.0-plugins-good", "gstreamer1.0-plugins-bad",
      "gstreamer1.0-plugins-ugly",
    },
    desktop_ids = { "io.bassi.Amberol.desktop" },
    detail = "GTK4 · Rust · simple library",
  },
  {
    id = "showtime", role = "video", name = "Showtime",
    package = "showtime", source = "apt",
    extra_packages = {
      "gstreamer1.0-libav", "gstreamer1.0-plugins-base",
      "gstreamer1.0-plugins-good", "gstreamer1.0-plugins-bad",
      "gstreamer1.0-plugins-ugly",
    },
    desktop_ids = { "org.gnome.Showtime.desktop" },
    match_tokens = { "showtime" },
    detail = "GTK4 · GStreamer playback",
  },
  {
    id = "starship", name = "Starship", source = "source", rust = true,
    git_url = "https://github.com/starship/starship.git",
    git_ref = "v1.28.1",
    source_dir = S.CACHE .. "/recommended-src/starship",
    target_dir = S.CACHE .. "/starship-target",
    cargo_bin = "starship",
    binary = S.HOME .. "/.local/bin/starship-sde",
    cargo_jobs = { per_job_gb = 2, max = 4 },
    build_deps = { "build-essential", "pkg-config", "git" },
    detail = "Rust · themed shell prompt",
  },
}

M.BY_ID = {}
for _, app in ipairs(M.APPS) do M.BY_ID[app.id] = app end

local function app_roles(app)
  if app.roles and #app.roles > 0 then return app.roles end
  return app.role and { app.role } or {}
end

-- Decide whether install should preserve the user's explicit default for a role
-- instead of re-asserting the recommended app. Pure so it can be tested: keep
-- only when there is an explicit default, it differs from the recommended app,
-- and it is still installed. Otherwise install (re)sets the recommended app.
function M.keep_user_choice(explicit_default, recommended_id, explicit_installed)
  return explicit_default ~= nil
    and explicit_default ~= recommended_id
    and explicit_installed == true
end

M.SELECTION_FILE = S.USER_CONFIG .. "/recommended-apps.json"
M.CACHE_SELECTION = S.CACHE .. "/install-recommended-apps.json"

local function encode_selection(ids)
  return require("signal.json").encode({ selected = ids or {} }) .. "\n"
end

-- Removed recommended apps map to their GTK4 replacement when reading an old
-- saved selection, so update mode installs the replacement automatically.
local REPLACED_IDS = {
  chord = "gnome-text-editor",
}

local function decode_selection(path)
  local text = U.read(path)
  if not text or text == "" then return nil end
  local ok, data = pcall(function() return require("signal.json").decode(text) end)
  if not ok or type(data) ~= "table" or type(data.selected) ~= "table" then return nil end
  local out, seen = {}, {}
  for _, id in ipairs(data.selected) do
    id = tostring(id)
    if not M.BY_ID[id] and REPLACED_IDS[id] then
      id = REPLACED_IDS[id]
    end
    if M.BY_ID[id] and not seen[id] then
      seen[id] = true
      out[#out + 1] = id
    end
  end
  return out
end

function M.all_ids()
  local out = {}
  for _, app in ipairs(M.APPS) do out[#out + 1] = app.id end
  return out
end

function M.load_selection()
  return decode_selection(M.CACHE_SELECTION) or decode_selection(M.SELECTION_FILE) or {}
end

-- Without any saved selection (for example a direct module call), treat the
-- full curated set as selected. Once saved, an omitted id means declined.
function M.is_selected(id)
  local cached = decode_selection(M.CACHE_SELECTION)
  local saved = decode_selection(M.SELECTION_FILE)
  if cached == nil and saved == nil then
    for _, app in ipairs(M.APPS) do
      if app.id == id then return true end
    end
    return false
  end
  for _, selected in ipairs(cached or saved or {}) do
    if selected == id then return true end
  end
  return false
end

function M.save_selection(ids, opts)
  opts = opts or {}
  U.mkdir(S.CACHE)
  U.write(M.CACHE_SELECTION, encode_selection(ids))
  if not opts.cache_only then
    U.mkdir(S.USER_CONFIG)
    U.write(M.SELECTION_FILE, encode_selection(ids))
  end
end

local function selected_apps(ids)
  local out = {}
  for _, id in ipairs(ids or M.load_selection()) do
    local app = M.BY_ID[tostring(id)]
    if app then out[#out + 1] = app end
  end
  return out
end

-- Packages the selected recommended apps need before their first run, so the
-- installer's Debian packages step can resolve them up front alongside core
-- dependencies (apt apps, extra runtime packages, and source build deps).
function M.apt_packages(ids)
  local out, seen = {}, {}
  local function add(pkg)
    if pkg and not seen[pkg] then
      seen[pkg] = true
      out[#out + 1] = pkg
    end
  end
  for _, app in ipairs(selected_apps(ids)) do
    if app.source == "apt" then
      add(app.package)
      for _, pkg in ipairs(app.extra_packages or {}) do add(pkg) end
    else
      for _, pkg in ipairs(app.build_deps or {}) do add(pkg) end
    end
  end
  table.sort(out)
  return out
end

function M.for_role(role_id)
  local out = {}
  for _, app in ipairs(M.APPS) do
    local matches = false
    for _, role in ipairs(app_roles(app)) do
      if role == role_id then matches = true end
    end
    if matches and app.package then
      out[#out + 1] = { pkg = app.package, label = app.name }
    end
  end
  return out
end

function M.rows(ids)
  local Apps = require("signal.apps")
  local wanted = nil
  if ids then
    wanted = {}
    for _, id in ipairs(ids) do wanted[id] = true end
  end
  local out = {}
  for _, app in ipairs(M.APPS) do
    if not wanted or wanted[app.id] then
      local role = app.role_label or "Utility"
      local labels = {}
      for _, role_id in ipairs(app_roles(app)) do
        local def = Apps.role(role_id)
        labels[#labels + 1] = def and def.label or role_id
      end
      if #labels > 0 then role = table.concat(labels, ", ") end
      out[#out + 1] = {
        id = app.id,
        role = role,
        name = app.name,
        source = tostring(app.source or "source"):lower(),
        detail = app.detail or "",
      }
    end
  end
  return out
end

local SOURCE_STYLES = {
  apt = "blue",
  source = "red",
  cargo = "yellow",
}

local function role_style(_)
  return "cyan"
end

local function source_style(source)
  return SOURCE_STYLES[source] or "yellow"
end

function M.print_table(T, ids, heading)
  T.println("  " .. T.bold(heading or "Recommended applications"))
  T.println("")
  local rows = M.rows(ids)
  local width = math.min((T.width and T.width()) or 100, 100)
  local name_w, role_w, src_w = 15, 24, 6
  local desc_w = math.max(16, width - 8)
  local num_w = math.max(2, #tostring(#rows))
  for i, row in ipairs(rows) do
    local number = string.format("%0" .. num_w .. "d", i)
    T.println("    " .. T.accent(number) .. "  " ..
      T.bold(T.pad(U.truncate(row.name, name_w), name_w)) .. "  " ..
      T[role_style(row.role)](T.pad(U.truncate(row.role, role_w), role_w)) .. "  " ..
      T[source_style(row.source)](T.pad(row.source, src_w)))
    T.println("        " .. T.dim(U.truncate(row.detail, desc_w)))
  end
  T.println("")
end

local function selection_items(rows, checked)
  local items = {}
  for _, row in ipairs(rows) do
    items[#items + 1] = {
      label = row.name,
      columns = { row.role, row.source },
      column_styles = { role_style(row.role), source_style(row.source) },
      detail = row.detail,
      value = row.id,
      selected = checked ~= false,
    }
  end
  return items
end

function M.prompt(T)
  M.print_table(T)
  T.note("One preferred app per role; all picks are optional.")
  T.println("")
  if not T.tty or not T.stdin_tty or os.getenv("SIGNAL_YES") == "1" then
    return M.all_ids()
  end
  while true do
    local ans = T.prompt("Install all suggested applications? [y/n] ([c] customize): ")
    local low = tostring(ans or ""):lower()
    if low == "" or low == "y" or low == "yes" then
      return M.all_ids()
    elseif low == "n" or low == "no" then
      return {}
    elseif low == "c" or low == "custom" or low == "choose" or low == "l"
      or low == "list" or low == "e" or low == "edit" then
      return T.multi_select("Choose recommended apps",
        selection_items(M.rows(), true))
    else
      T.note("enter [y], [n] or [c].")
      T.println("")
    end
  end
end

-- Prompt only for recommended apps introduced since the saved selection.
function M.prompt_new(T, ids)
  ids = ids or {}
  if #ids == 0 then return {} end
  M.print_table(T, ids, "New recommended applications")
  T.note("New optional suggestions are available since your last setup.")
  T.println("")
  if not T.tty or not T.stdin_tty or os.getenv("SIGNAL_YES") == "1" then
    return {}
  end
  while true do
    local ans = T.prompt("Install new suggested applications? [y/n] ([c] customize): ")
    local low = tostring(ans or ""):lower()
    if low == "" or low == "y" or low == "yes" then
      return ids
    elseif low == "n" or low == "no" then
      return {}
    elseif low == "c" or low == "custom" or low == "choose" or low == "l"
      or low == "list" or low == "e" or low == "edit" then
      return T.multi_select("Choose new recommended apps",
        selection_items(M.rows(ids), true))
    else
      T.note("enter [y], [n] or [c].")
      T.println("")
    end
  end
end

local function install_regreet(app, log, opts)
  local ok_pkgs, err_pkgs = require("signal.build").ensure_packages(log, {
    packages = app.build_deps or {},
    dry_run = opts.dry_run == true,
    log_file = opts.log_file,
  })
  if not ok_pkgs then return false, err_pkgs end
  local ok, err = require("signal.build").ensure_regreet(log, {
    dry_run = opts.dry_run == true,
    rebuild = opts.rebuild == true,
    log_file = opts.log_file,
  })
  if not ok then return false, err end
  if not opts.dry_run then
    log("  ✓ " .. app.name .. " -> " .. require("signal.deps").REGREET_BIN)
  end
  return true
end

local function desktop_for(app, role_id)
  local Apps = require("signal.apps")
  role_id = role_id or app.role or app_roles(app)[1]
  -- The preferred_apps flag is the source of truth for which desktop entry is
  -- recommended for a role; prefer it before the app's own list/aliases.
  local preferred_id = role_id and Preferred.preferred_id(role_id) or nil
  if preferred_id and Apps.find(preferred_id) then return preferred_id end
  if role_id and app.role_desktop_ids and app.role_desktop_ids[role_id] then
    local id = app.role_desktop_ids[role_id]
    if Apps.find(id) then return id end
  end
  for _, id in ipairs(app.desktop_ids or {}) do
    if Apps.find(id) then return id end
  end
  local def = role_id and Apps.role(role_id) or nil
  local tokens = app.match_tokens or { app.id }
  for _, e in ipairs(Apps.visible_entries()) do
    if not def or def.match(e) then
      local hay = ((e.id or "") .. " " .. (e.name or "") .. " " .. (e.exec or "")):lower()
      for _, token in ipairs(tokens) do
        if hay:find(token:lower(), 1, true) then return e.id end
      end
    end
  end
  return nil
end

local function cargo_bin()
  local home_bin = S.HOME .. "/.cargo/bin/cargo"
  if U.exists(home_bin) then return home_bin end
  return U.which("cargo")
end

local function is_commit_sha(ref)
  return type(ref) == "string" and #ref == 40 and ref:match("^[0-9a-f]+$") ~= nil
end

-- Clone a pinned source tree shallow. A raw commit SHA cannot be passed to
-- `git clone --branch`, since it is not advertised as a branch/tag name, so
-- clone the default branch and fetch/reset to the pinned commit instead.
local function clone_source(app, src)
  if app.git_ref and is_commit_sha(app.git_ref) then
    local ok, _, out = U.run("git clone --depth 1 " .. U.shell_quote(app.git_url) ..
      " " .. U.shell_quote(src), { log = "/dev/null" })
    if not ok then return false, out end
    ok, _, out = U.run("git -C " .. U.shell_quote(src) ..
      " fetch --depth 1 origin " .. U.shell_quote(app.git_ref), { log = "/dev/null" })
    if not ok then return false, out end
    ok, _, out = U.run("git -C " .. U.shell_quote(src) ..
      " reset --hard --quiet FETCH_HEAD", { log = "/dev/null" })
    return ok, out
  end
  local clone_cmd = "git clone --depth 1"
  if app.git_ref then
    clone_cmd = clone_cmd .. " --branch " .. U.shell_quote(app.git_ref)
  end
  clone_cmd = clone_cmd .. " " .. U.shell_quote(app.git_url) .. " " .. U.shell_quote(src)
  return U.run(clone_cmd, { log = "/dev/null" })
end

local function source_patch_applied(app, src)
  if not app.patch then return true end
  if not U.exists(app.patch) then return false end
  return U.run("patch -d " .. U.shell_quote(src) ..
    " -p1 --reverse --dry-run --batch -f < " .. U.shell_quote(app.patch),
    { log = "/dev/null" }) == true
end

local function source_patch_sha(app)
  if not app.patch or not U.exists(app.patch) then return "" end
  local ok, _, out = U.run("sha256sum " .. U.shell_quote(app.patch) ..
    " 2>/dev/null", { log = "/dev/null" })
  if not ok then return "" end
  return tostring(out or ""):match("^(%x+)") or ""
end
M.source_patch_sha = source_patch_sha

local function source_patch_stamp_path(src)
  return src .. "/.signal-de-patch.sha256"
end

local function source_patch_stamp_matches(app, src)
  if not app.patch then return true end
  local want = source_patch_sha(app)
  if want == "" then return false end
  return U.trim(U.read(source_patch_stamp_path(src)) or "") == want
end

local function apply_source_patch(app, src, log)
  if not app.patch then return true end
  if not U.exists(app.patch) then
    return false, "missing " .. app.name .. " patch: " .. app.patch
  end
  if source_patch_applied(app, src) then
    log(app.name .. " patch already applied")
    return true
  end
  log("Applying " .. app.name .. " bridge patch")
  local ok, _, out = U.run("patch -d " .. U.shell_quote(src) ..
    " -p1 --batch --forward < " .. U.shell_quote(app.patch), { log = "/dev/null" })
  if not ok then
    return false, app.name .. " patch failed: " .. U.truncate(U.trim(out), 300)
  end
  return true
end

function M.source_build_can_reuse(app, src, opts)
  opts = opts or {}
  if opts.rebuild or not app or not app.git_ref or not app.cargo_bin then
    return false
  end
  if not app.binary or not U.exists(app.binary) then return false end
  if not src or not U.exists(src .. "/.git") then return false end
  local ok_head, _, head = U.run("git -C " .. U.shell_quote(src) ..
    " rev-parse HEAD", { log = "/dev/null" })
  local ok_tag, _, tag = U.run("git -C " .. U.shell_quote(src) ..
    " rev-parse --verify -q " .. U.shell_quote(app.git_ref .. "^{commit}"),
    { log = "/dev/null" })
  return ok_head and ok_tag and U.trim(head) == U.trim(tag)
    and source_patch_applied(app, src)
    and source_patch_stamp_matches(app, src)
end

local function install_source(app, log, opts)
  if #(app.build_deps or {}) > 0 then
    local ok, err = require("signal.build").ensure_packages(log, {
      packages = app.build_deps,
      dry_run = opts.dry_run == true,
      log_file = opts.log_file,
    })
    if not ok then return false, err end
  end
  local src = app.source_dir
  if opts.dry_run then
    log("  → would git clone/update " .. app.git_url .. " in " .. src)
    if app.patch then log("  → would apply patch " .. app.patch) end
    log("  → would build " .. app.name .. " (" .. (app.build_cmd or "cargo build --release") .. ")")
    return true
  end
  local cargo = cargo_bin()
  if not cargo then
    return false, "cargo not found (Rust/rustup bootstrap is required)"
  end
  U.mkdir(S.CACHE .. "/recommended-src")
  local logfile = opts.log_file or (S.LOGS .. "/recommended-apps.log")
  U.mkdir(S.LOGS)
  local pinned_unchanged = false
  local reuse_build = M.source_build_can_reuse(app, src, opts)
  if U.exists(src .. "/.git") then
    if app.git_ref then
      -- Avoid resetting/cleaning an already checked-out pinned source and
      -- reapplying its patch: every rewrite changes mtimes and forces Cargo
      -- to recompile the whole crate on an otherwise up-to-date install.
      local ok_head, _, head = U.run("git -C " .. U.shell_quote(src) ..
        " rev-parse HEAD", { log = "/dev/null" })
      local ok_tag, _, tag = U.run("git -C " .. U.shell_quote(src) ..
        " rev-parse --verify -q " .. U.shell_quote(app.git_ref .. "^{commit}"),
        { log = "/dev/null" })
      local at_ref = ok_head and ok_tag and U.trim(head) == U.trim(tag)
        and source_patch_applied(app, src)
      pinned_unchanged = at_ref or false
      if at_ref then
        log(app.name .. " source already at " .. app.git_ref)
      else
        log("Updating " .. app.name .. " source to " .. app.git_ref .. "…")
        local refspec = "refs/tags/" .. app.git_ref
        local ok_fetch, _, out = U.run("git -C " .. U.shell_quote(src) ..
          " fetch --depth 1 origin " .. U.shell_quote(refspec) ..
          " 2>/dev/null || git -C " .. U.shell_quote(src) ..
          " fetch --depth 1 origin " .. U.shell_quote(app.git_ref),
          { log = "/dev/null" })
        local ok_co = false
        if ok_fetch then
          ok_co = U.run("git -C " .. U.shell_quote(src) ..
            " reset --hard --quiet FETCH_HEAD", { log = "/dev/null" })
          if ok_co then
            -- Patches add new tracked files; remove them before re-applying.
            U.run("git -C " .. U.shell_quote(src) .. " clean -fdq",
              { log = "/dev/null" })
          end
        end
        if not ok_fetch or not ok_co then
          return false, "could not check out " .. app.name .. " " .. app.git_ref ..
            " (" .. U.truncate(U.trim(out), 160) .. ")"
        end
      end
    else
      log("Updating " .. app.name .. " source…")
      local ok_up, _, out = U.run("git -C " .. U.shell_quote(src) .. " pull --ff-only",
        { log = "/dev/null" })
      if not ok_up then
        return false, "could not update " .. app.name .. " source: " ..
          U.truncate(U.trim(out), 240)
      end
    end
  else
    log("Cloning " .. app.name .. " source (shallow" ..
      (app.git_ref and (", " .. app.git_ref) or "") .. ")…")
    local ok_cl, _, out = clone_source(app, src)
    if not ok_cl then
      return false, "could not clone " .. app.name .. ": " .. U.truncate(U.trim(out), 240)
    end
  end
  local ok_patch, err_patch = apply_source_patch(app, src, log)
  if not ok_patch then return false, err_patch end
  local target_dir = app.target_dir or (src .. "/target")
  local reused_build = reuse_build and pinned_unchanged
  if reused_build then
    log("  ✓ " .. app.name .. " already built (" .. tostring(app.git_ref) .. ")")
  else
    local jobs = U.cargo_jobs(app.cargo_jobs)
    log("Building " .. app.name .. " (" ..
      (app.build_cmd or "cargo build --release") .. ", " .. jobs ..
      " cargo job" .. (jobs == "1" and "" or "s") .. ", first build takes a few minutes)…")
    local build_env = "CARGO_TARGET_DIR=" .. U.shell_quote(target_dir) ..
      " CARGO_BUILD_JOBS=" .. U.shell_quote(jobs)
    if app.cargo_lto then
      build_env = build_env .. " CARGO_PROFILE_RELEASE_LTO=" .. U.shell_quote(app.cargo_lto)
    end
    local cmd
    if app.build_cmd then
      -- U.run executes through the shell already; run the recipe directly so
      -- commands like "make install" are not passed to bash as a file name.
      cmd = "cd " .. U.shell_quote(src) .. " && " .. build_env .. " " .. app.build_cmd
    else
      cmd = "cd " .. U.shell_quote(src) .. " && " .. build_env .. " " ..
        U.shell_quote(cargo) .. " build --release --locked --bin " ..
        U.shell_quote(app.cargo_bin or app.id)
    end
    local ok, code, out = U.run(cmd, {
      log = logfile,
      append = opts.log_file ~= nil,
    })
    if not ok then
      return false, "building " .. app.name .. " failed (exit " .. tostring(code) ..
        "): " .. U.truncate(out or "", 240)
    end
  end
  if app.cargo_bin then
    if not reused_build then
      local built = target_dir .. "/release/" .. app.cargo_bin
      local dest = app.binary or (S.HOME .. "/.local/bin/" .. app.cargo_bin)
      local ok_cp = U.run("install -Dm0755 " .. U.shell_quote(built) .. " " ..
        U.shell_quote(dest), { log = "/dev/null" })
      if not ok_cp then
        return false, "could not install " .. app.name .. " binary to " .. dest
      end
    end
    local desktop_entries = {}
    if app.desktop_file then
      desktop_entries[#desktop_entries + 1] = {
        src = app.desktop_file,
        id = app.desktop_id or (app.id .. ".desktop"),
      }
    end
    for _, entry in ipairs(app.desktop_files or {}) do
      desktop_entries[#desktop_entries + 1] = entry
    end
    for _, entry in ipairs(desktop_entries) do
      local desktop_text = U.read(src .. "/" .. entry.src)
      if desktop_text then
        if app.desktop_name then
          local name = "Name=" .. tostring(app.desktop_name)
          if desktop_text:sub(1, 5) == "Name=" then
            desktop_text = desktop_text:gsub("^Name=[^\n]*", name, 1)
          else
            desktop_text = desktop_text:gsub("\nName=[^\n]*", "\n" .. name, 1)
          end
        end
        if app.binary then
          local exec_path = app.binary
          if exec_path:find("%s") then exec_path = '"' .. exec_path .. '"' end
          local token = app.desktop_exec or app.cargo_bin or app.id
          local pat = tostring(token):gsub("([^%w])", "%%%1")
          desktop_text = desktop_text:gsub("Exec=" .. pat .. "(%s)",
            function(after) return "Exec=" .. exec_path .. after end)
          desktop_text = desktop_text:gsub("Exec=" .. pat .. "$",
            "Exec=" .. exec_path)
        end
        U.mkdir(S.HOME .. "/.local/share/applications")
        U.write(S.HOME .. "/.local/share/applications/" .. entry.id, desktop_text)
      end
    end
    if app.icon_file and U.exists(src .. "/" .. app.icon_file) then
      local icon_dest = S.HOME .. "/.local/share/icons/hicolor/512x512/apps/" ..
        (app.icon_name or app.id) .. ".png"
      U.mkdir(icon_dest:match("^(.*)/[^/]+$"))
      U.run("install -Dm0644 " .. U.shell_quote(src .. "/" .. app.icon_file) ..
        " " .. U.shell_quote(icon_dest), { log = "/dev/null" })
    end
    for _, file in ipairs(app.install_files or {}) do
      local source_file = src .. "/" .. file.src
      if not U.exists(source_file) then
        return false, "missing " .. source_file
      end
      U.mkdir(file.dst:match("^(.*)/[^/]+$"))
      local ok_file = U.run("install -Dm" .. (file.mode or "0644") .. " " ..
        U.shell_quote(source_file) .. " " .. U.shell_quote(file.dst),
        { log = "/dev/null" })
      if not ok_file then
        return false, "could not install " .. app.name .. " file " .. file.dst
      end
    end
    if #desktop_entries > 0 then
      pcall(function()
        U.run("update-desktop-database " .. U.shell_quote(S.HOME .. "/.local/share/applications") ..
          " >/dev/null 2>&1 || true", { log = "/dev/null" })
      end)
    end
  end
  if app.binary and not U.exists(app.binary) then
    return false, app.name .. " build finished but " .. app.binary .. " is missing"
  end
  if app.patch then
    local sha = source_patch_sha(app)
    if sha ~= "" then
      U.write(source_patch_stamp_path(src), sha .. "\n")
    end
  end
  log("  ✓ " .. app.name .. " -> " .. (app.binary or "~/.local/bin"))
  return true
end

M.clone_source = clone_source

function M.install_selected(log, opts)
  opts = opts or {}
  log = log or function() end
  local ids = opts.selection or M.load_selection()
  local selected = {}
  for _, id in ipairs(ids or {}) do
    local app = M.BY_ID[id]
    if app then selected[#selected + 1] = app end
  end
  if #selected == 0 then
    log("recommended applications: skipped")
    return true, nil, 0, 0
  end
  local apt_pkgs, seen = {}, {}
  for _, app in ipairs(selected) do
    if app.source == "apt" then
      local function add(pkg)
        if pkg and not seen[pkg] then seen[pkg] = true; apt_pkgs[#apt_pkgs + 1] = pkg end
      end
      add(app.package)
      for _, p in ipairs(app.extra_packages or {}) do add(p) end
    end
  end
  if #apt_pkgs > 0 then
    local Meta = require("signal.meta_package")
    local missing = false
    for _, pkg in ipairs(apt_pkgs) do
      if not U.pkg_installed(pkg) then missing = true; break end
    end
    -- When the signal-de metapackage owns these dependencies, avoid an
    -- explicit apt install (which would mark them manual and defeat
    -- autoremove on uninstall) unless something is actually missing.
    if missing or not Meta.installed() then
      local ok, err = require("signal.build").ensure_packages(log, {
        packages = apt_pkgs,
        dry_run = opts.dry_run == true,
        upgrade = not Meta.installed(),
        log_file = opts.log_file,
      })
      if not ok then return false, err, 0, 0 end
    end
  end
  local installed, skipped = 0, 0
  local Installed = require("signal.installed")
  local function record_app(app)
    if opts.dry_run then return end
    if app.source == "source" then
      Installed.record_app(app)
    else
      Installed.record(app.id, {
        kind = "apt",
        name = app.name,
        package = app.package,
        source = "apt",
        version = "",
        desktop_ids = app.desktop_ids or {},
      })
    end
  end
  for _, app in ipairs(selected) do
    if app.source == "source" then
      local ok, err
      if app.id == "regreet" then
        ok, err = install_regreet(app, log, opts)
      else
        ok, err = install_source(app, log, opts)
      end
      if not ok then return false, err, installed, #selected end
      installed = installed + 1
      record_app(app)
    else
      if opts.dry_run or U.pkg_installed(app.package) then
        log(string.format("  ✓ %s (%s)", app.name, app.package))
        installed = installed + 1
        record_app(app)
      else
        skipped = skipped + 1
      end
    end
  end
  if not opts.dry_run then
    local Apps = require("signal.apps")
    Apps.refresh()
    for _, app in ipairs(selected) do
      for _, role_id in ipairs(app_roles(app)) do
        local id = desktop_for(app, role_id)
        if id then
          -- Preserve an explicit, still-installed user choice for this role
          -- instead of re-asserting the recommended app on every install/update.
          local explicit = Apps.default_id(role_id)
          if M.keep_user_choice(explicit, id, Apps.find(explicit) ~= nil) then
            local e = Apps.find(explicit)
            log(string.format("  ✓ kept %s as the %s default (user choice)",
              e and e.name or explicit, Apps.role(role_id).label:lower()))
          else
            local ok, err = Apps.set(role_id, id)
            if ok then
              log(string.format("  ✓ %s set as default for %s", app.name,
                Apps.role(role_id).label:lower()))
            else
              log(string.format("  ! could not set %s as default for %s: %s", app.name,
                Apps.role(role_id).label:lower(), tostring(err)))
            end
          end
        else
          log(string.format("  ! desktop entry not found for %s (%s)", app.name,
            Apps.role(role_id).label:lower()))
        end
      end
    end
    pcall(function() require("signal.shell_prompt").sync(log) end)
  end
  return true, nil, installed, #selected
end

return M
