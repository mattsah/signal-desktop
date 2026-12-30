-- `signal-de-autotheme`: scan the wallpaper and generate (or audit) the auto palette.
local T = require("signal.theme")
local Auto = require("signal.autotheme")
local C = require("cli.init")

local M = {}

function M.main(args)
  local force, audit, apply = false, false, false
  for _, a in ipairs(args) do
    if a == "--force" then force = true
    elseif a == "--audit" then audit = true
    elseif a == "--apply" then apply = true
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-autotheme [--force] [--audit] [--apply]")
      print("  Scans the configured wallpaper, derives a contrast-checked palette")
      print("  for the active appearance (dark/light) and palette variant")
      print("  (default/inverted/complementary), writes ~/.config/signal-de/theme.auto.conf.")
      return
    else
      C.exit_error("signal-de-autotheme: unknown option '" .. a .. "'", 2)
    end
  end

  if force then os.remove(Auto.AUTO_FILE) end
  local raw = T.load_raw()
  if not audit or force or not Auto.is_fresh(raw) then
    local pal, err = Auto.generate(raw, function(line) print("signal-de-autotheme: " .. line) end)
    if not pal then
      io.stderr:write("signal-de-autotheme: " .. tostring(err) .. "\n")
      os.exit(1)
    end
  end
  if apply then
    local t = T.render()
    print(string.format("signal-de-autotheme: applied %s %s theme (accent %s)",
      t.theme_mode, t.appearance, t.accent))
  end
  if audit then
    local t = T.load()
    print(string.format("theme: mode=%s appearance=%s variant=%s wallpaper=%s",
      t.theme_mode, t.appearance, tostring(t.palette_variant or "default"),
      tostring(t.wallpaper)))
    local passed, total = 0, 0
    for _, row in ipairs(Auto.audit(t)) do
      total = total + 1
      if row.ok then passed = passed + 1 end
      print(string.format("  %-22s %s on %s  %.2f (>= %.1f) %s",
        row.label, row.fg, row.bg, row.ratio, row.required, row.ok and "ok" or "FAIL"))
    end
    print(string.format("contrast: %d/%d checks pass", passed, total))
  end
end

return M
