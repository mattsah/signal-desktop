-- Tests for URL allow-listing and browser-window selection.
local H = require("harness")
local OpenURL = require("cli.open_url")

local tests = {}

tests["URL allow-list accepts web/mail/tel and rejects unsafe schemes"] = function()
  H.eq(OpenURL.is_allowed_url("https://example.com/path"), true)
  H.eq(OpenURL.is_allowed_url("HTTP://example.com"), true)
  H.eq(OpenURL.is_allowed_url("mailto:a@example.com"), true)
  H.eq(OpenURL.is_allowed_url("tel:+123456"), true)
  H.eq(OpenURL.is_allowed_url("file:///etc/passwd"), false)
  H.eq(OpenURL.is_allowed_url("javascript:alert(1)"), false)
  H.eq(OpenURL.is_allowed_url("example.com"), false)
  H.eq(OpenURL.is_allowed_url(""), false)
end

tests["browser window picker prefers new or title-changed browser windows"] = function()
  local ids = { ["firefox-esr"] = true, ["chromium"] = true }
  local windows = {
    { id = 1, app_id = "Alacritty", title = "terminal" },
    { id = 2, app_id = "firefox-esr", title = "Existing" },
    { id = 3, app_id = "firefox-esr", title = "New Tab Loaded" },
    { id = 4, app_id = "chromium", title = "New Window" },
  }
  local before = { [2] = "Old title", [3] = "Old title" }
  local picked, score = OpenURL.pick_browser_window(windows, before, ids)
  H.ok(score >= 3, "preferred score")
  H.ok(picked.id == 3 or picked.id == 4, "new/changed browser window")
  local existing, existing_score = OpenURL.pick_browser_window(
    { { id = 2, app_id = "firefox-esr", title = "Existing" } },
    { [2] = "Existing" }, ids)
  H.eq(existing.id, 2)
  H.eq(existing_score, 1)
  local none = OpenURL.pick_browser_window(
    { { id = 1, app_id = "Alacritty", title = "x" } }, {}, ids)
  H.eq(none, nil)
end

tests["browser app ids include common browser classes"] = function()
  local ids = OpenURL.browser_app_ids()
  H.ok(ids["firefox-esr"], "firefox-esr")
  H.ok(ids["firefox"] or ids["firefox-esr"], "firefox")
  H.ok(ids["chromium"] or ids["google-chrome"], "chromium/chrome")
end

return tests
