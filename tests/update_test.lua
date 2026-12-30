-- Tests for update status/state text handling (no filesystem writes).
local H = require("harness")
local Update = require("signal.update")

local tests = {}

tests["update status shows live installer step and detail while updating"] = function()
  local text = Update.status_text({
    phase = "updating",
    message = "Updating Signal…",
    progress = {
      total = 8, index = 4, title = "Install baseline packages",
      detail = "system libraries, runtime dependencies, and selected app packages",
      status = "running", progress_detail = "compiling · 42 crates",
    },
  })
  H.eq(text, "Step 04/08 · Install baseline packages — compiling · 42 crates")
end

tests["update status ignores progress detail when it repeats the step detail"] = function()
  local text = Update.status_text({
    phase = "updating",
    progress = {
      total = 8, index = 2, title = "Fetch core dependencies",
      detail = "download and verify", status = "running",
      progress_detail = "download and verify",
    },
  })
  H.eq(text, "Step 02/08 · Fetch core dependencies")
end

tests["update status falls back to updating message without a step"] = function()
  H.eq(Update.status_text({ phase = "updating", message = "Checking for updates…" }),
    "Checking for updates…")
  H.eq(Update.status_text({ phase = "updating" }), "Updating Signal…")
end

tests["update status reports available, local-only, done and error states"] = function()
  local fresh = { stale = false }
  H.eq(Update.status_text({ available = true, behind = 2 }, { build_info = fresh }),
    "2 updates available")
  H.eq(Update.status_text({ available = true, behind = 1, dirty = true },
      { build_info = fresh }),
    "1 update available · local changes present")
  H.contains(Update.status_text({ local_only = true,
    message = "No tracked branch on remote — Update will reinstall from local source" },
    { build_info = fresh }),
    "local source")
  H.eq(Update.status_text({ phase = "done", needs_logout = true }),
    "Updated — log out and back in to apply")
  H.eq(Update.status_text({ phase = "error",
    message = "Installer update failed (exit 1) — see ~/.cache/signal-de/logs/update.log" }),
    "Installer update failed (exit 1) — see ~/.cache/signal-de/logs/update.log")
  H.eq(Update.status_text({}, { build_info = false }), "Not checked yet")
end

tests["update status describes remote, local drift, dirty and rebuild actions"] = function()
  local fresh = { stale = false }
  local avail = Update.status_info({ available = true, behind = 3, target = "origin/main" },
    { build_info = fresh })
  H.eq(avail.text, "3 updates available", "remote updates reported")
  H.eq(avail.action, "pull", "remote updates pull")
  H.contains(avail.detail or "", "origin/main", "remote target shown")
  local dirty = Update.status_info({
    available = true, behind = 1, dirty = true, target = "origin/main",
  }, { build_info = fresh })
  H.eq(dirty.action, "commit-or-stash", "dirty tree blocks pull")
  local drift = Update.status_info({
    checked_at = 1, available = false, local_only = false,
  }, {
    build_info = {
      stale = true,
      reasons = { "local checkout has 2 commits since the installed build (abc1234 → def5678)" },
    },
  })
  H.eq(drift.text, "Rebuild needed", "local checkout drift says rebuild")
  H.eq(drift.action, "rebuild", "local drift rebuilds")
  H.contains(drift.detail or "", "local checkout has 2 commits", "drift detail shown")
  local local_only = Update.status_info({
    local_only = true, message = "No git remote — Update will reinstall from local source",
  }, { build_info = fresh })
  H.eq(local_only.action, "rebuild-local", "local-only rebuilds locally")
  local clean_dirty = Update.status_info({
    checked_at = 1, available = false, dirty = true, local_only = false,
  }, { build_info = fresh })
  H.eq(clean_dirty.action, "rebuild-local", "dirty checkout offers local rebuild")
  local patch = Update.status_info({
    checked_at = 1, available = false, local_only = false,
  }, {
    build_info = {
      stale = true,
      reasons = { "Niri patch changed since the installed compositor was built" },
    },
  })
  H.contains(patch.detail or "", "Niri patch changed", "patch drift detail shown")
end

return tests
