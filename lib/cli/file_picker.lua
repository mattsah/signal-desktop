-- `signal-de-file-picker`: reusable themed file picker app.
local S = require("signal")
local U = require("signal.util")
local C = require("cli.init")

local M = {}

local function usage()
  print("Usage: signal-de-file-picker [options]")
  print("  --title TEXT        Window/panel title (default: Choose file)")
  print("  --start DIR         Starting directory (default: HOME)")
  print("  --images            Show image files only")
  print("  --filter images|all File filter (default: all)")
  print("  --result-file PATH  Write selected path (empty on cancel) to PATH")
  print("  --ready-file PATH   Touch PATH once the picker window is mapped")
  print("  --pid-file PATH     Write the picker process id to PATH")
  print("  Prints the selected file path to stdout; exits 1 on cancel.")
end

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function write_result(path, value)
  if not path or path == "" then return end
  local parent = path:match("^(.*)/[^/]+$")
  if parent then U.mkdir(parent) end
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999))
  if not U.write(tmp, value or "") then
    os.remove(tmp)
    return
  end
  if not os.rename(tmp, path) then os.remove(tmp) end
end

function M.main(args)
  args = args or {}
  local opts = {
    title = "Choose file",
    start = S.HOME,
    images = false,
    result_file = nil,
    ready_file = nil,
    pid_file = nil,
  }
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--help" or a == "-h" then
      usage()
      return
    elseif a == "--title" then
      opts.title = args[i + 1] or opts.title
      i = i + 1
    elseif a == "--start" then
      opts.start = args[i + 1]
      i = i + 1
    elseif a == "--images" then
      opts.images = true
    elseif a == "--filter" then
      local f = args[i + 1]
      if f == "images" then
        opts.images = true
      elseif f == "all" then
        opts.images = false
      else
        C.exit_error("signal-de-file-picker: unknown filter '" ..
          tostring(f) .. "'", 2)
      end
      i = i + 1
    elseif a == "--result-file" then
      opts.result_file = args[i + 1]
      i = i + 1
    elseif a == "--ready-file" then
      opts.ready_file = args[i + 1]
      i = i + 1
    elseif a == "--pid-file" then
      opts.pid_file = args[i + 1]
      i = i + 1
    elseif a:sub(1, 1) == "-" then
      C.exit_error("signal-de-file-picker: unknown option '" .. a .. "'", 2)
    else
      C.exit_error("signal-de-file-picker: unexpected argument '" .. a .. "'", 2)
    end
    i = i + 1
  end

  if opts.pid_file and opts.pid_file ~= "" then
    write_result(opts.pid_file, tostring(own_pid()) .. "\n")
  end
  local ok, result = xpcall(function()
    return require("file_picker.gui").run({
      title = opts.title,
      start = opts.start or S.HOME,
      images = opts.images,
      ready_file = opts.ready_file,
    })
  end, debug.traceback)
  if not ok then
    write_result(opts.result_file, "")
    io.stderr:write("signal-de-file-picker: " .. tostring(result) .. "\n")
    os.exit(1)
  end
  write_result(opts.result_file, result or "")
  if result then
    print(result)
    return
  end
  os.exit(1)
end

return M
