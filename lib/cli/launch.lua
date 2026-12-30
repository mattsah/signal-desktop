-- `signal-de-launch`: open a default application role or a desktop entry.
local Apps = require("signal.apps")

local M = {}

local function extra_args(args, first)
  local out = {}
  for i = first or 1, #args do out[#out + 1] = args[i] end
  return out
end

local function usage()
  print("Usage: signal-de-launch <role>")
  print("       signal-de-launch app <desktop-id> [args...]")
  print("       signal-de-launch --in-terminal <command> [args...]")
  print("       signal-de-launch --list")
  print("  Roles: terminal, browser, files, editor, markdown, mail, images, video, music")
end

function M.main(args)
  args = args or {}
  local cmd = args[1]
  if not cmd or cmd == "--help" or cmd == "-h" then
    usage()
    return
  elseif cmd == "--in-terminal" then
    local ok, err = Apps.run_in_terminal(extra_args(args, 2))
    if not ok then
      io.stderr:write("signal-de-launch: " .. tostring(err) .. "\n")
      os.exit(1)
    end
    return
  elseif cmd == "--list" then
    for _, role in ipairs(Apps.roles()) do
      local id = Apps.get(role.id)
      local e = id and Apps.find(id)
      print(string.format("%-9s %-16s %s", role.id, e and e.name or "-", id or "-"))
    end
    return
  elseif cmd == "app" then
    local id = args[2]
    if not id then
      io.stderr:write("signal-de-launch: app requires a desktop file id\n")
      os.exit(2)
    end
    local ok, err = Apps.launch_entry(id, extra_args(args, 3))
    if not ok then
      io.stderr:write("signal-de-launch: " .. tostring(err) .. "\n")
      os.exit(1)
    end
    return
  end
  local ok, err = Apps.launch(cmd, extra_args(args, 2))
  if not ok then
    io.stderr:write("signal-de-launch: " .. tostring(err) .. "\n")
    os.exit(1)
  end
end

return M
