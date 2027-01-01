-- Terminal output helpers for the Signal Desktop installer.
-- Plain line-oriented CLI: colours, progress bars, prompts and collapsible logs.
local U = require("signal.util")

local M = {}

local function check_tty()
  local ok = os.execute("test -t 1")
  return ok == true and (os.getenv("TERM") or "") ~= "dumb"
end

local function check_stdin_tty()
  local ok = os.execute("test -t 0")
  return ok == true and (os.getenv("TERM") or "") ~= "dumb"
end

M.tty = check_tty()
M.stdin_tty = check_stdin_tty()
local color = M.tty and not os.getenv("NO_COLOR") and os.getenv("SIGNAL_NO_COLOR") ~= "1"

local ansi = {
  reset = "\27[0m",
  bold = "\27[1m",
  dim = "\27[2m",
  accent = "\27[38;5;208m",
  green = "\27[32m",
  red = "\27[31m",
  yellow = "\27[33m",
  blue = "\27[34m",
  magenta = "\27[35m",
  cyan = "\27[36m",
}

local function wrap(name, text)
  text = tostring(text or "")
  if not color then return text end
  return ansi[name] .. text .. ansi.reset
end

function M.accent(s) return wrap("accent", s) end
function M.bold(s) return wrap("bold", s) end
function M.dim(s) return wrap("dim", s) end
function M.green(s) return wrap("green", s) end
function M.red(s) return wrap("red", s) end
function M.yellow(s) return wrap("yellow", s) end
function M.blue(s) return wrap("blue", s) end
function M.magenta(s) return wrap("magenta", s) end
function M.cyan(s) return wrap("cyan", s) end

function M.pad(s, width)
  s = tostring(s or "")
  if #s >= width then return s end
  return s .. string.rep(" ", width - #s)
end

local cached_width
function M.width()
  if cached_width then return cached_width end
  local cols = tonumber(os.getenv("COLUMNS") or "")
  if not cols or cols <= 0 then
    local p = io.popen("tput cols 2>/dev/null")
    if p then
      cols = tonumber(p:read("*l") or "")
      p:close()
    end
  end
  cached_width = (cols and cols > 24) and cols or 80
  return cached_width
end

-- Keep installer lines within a readable 100-column measure even in wide terminals.
function M.content_width()
  return math.min(M.width(), 100)
end

function M.println(text)
  io.write((text or "") .. "\n")
  io.flush()
end

function M.header(title, subtitle)
  io.write("\n")
  M.println("  " .. M.accent("◆") .. " " .. M.bold(title))
  if subtitle and subtitle ~= "" then
    M.println("    " .. M.dim(subtitle))
  end
  io.write("\n")
end

local function zero_pad(value, width)
  local s = tostring(value or 0)
  if #s >= width then return s end
  return string.rep("0", width - #s) .. s
end

function M.step_counter(index, total)
  local width = math.max(2, #tostring(total or 0))
  return zero_pad(tonumber(index) or 0, width) .. "/" ..
    zero_pad(tonumber(total) or 0, width)
end

-- Register the list of step titles so the completed-step columns (and the
-- elapsed seconds) line up after the longest title.
local step_title_width
function M.set_step_titles(titles)
  local w = 0
  for _, title in ipairs(titles or {}) do
    w = math.max(w, #tostring(title or ""))
  end
  step_title_width = w
end

local function step_title_col(index, total)
  -- Width of the "  ✓ 01/08  " prefix before the title.
  local counter = M.step_counter(index, total)
  return 2 + 1 + 1 + #counter + 2
end

local function step_title_pad(title)
  local width = step_title_width or 0
  if width <= 0 then width = #tostring(title or "") end
  return M.pad(title or "", width)
end

function M.pad_step_title(title)
  return step_title_pad(title)
end

function M.numbered_item(index, total, title, detail)
  local width = math.max(2, #tostring(total or 0))
  local number = zero_pad(tonumber(index) or 0, width)
  M.println("    " .. M.accent(number) .. "  " .. M.bold(title or ""))
  if detail and detail ~= "" then
    M.println("        " .. M.dim(U.truncate(detail,
      math.max(16, M.content_width() - 8))))
  end
end

function M.plan_step(index, title, detail, total)
  M.numbered_item(index, total, title, detail)
end

function M.info(text)
  M.println("  " .. M.accent("•") .. " " .. text)
end

function M.note(text)
  M.println("  " .. M.dim(text))
end

function M.success(text)
  M.println("  " .. M.green("✓") .. " " .. text)
end

function M.warn(text)
  M.println("  " .. M.accent("!") .. " " .. M.accent(text))
end

function M.error(text)
  M.println("  " .. M.red("✗") .. " " .. M.red(text))
end

function M.bullet(text)
  M.println("    " .. M.dim("→") .. " " .. text)
end

function M.format_duration(sec)
  sec = math.max(0, math.floor(sec or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

-- Right-align the duration so the seconds column stays aligned: minutes have
-- no leading zeros (up to 3 digits), seconds are always 2 digits.
M.ELAPSED_WIDTH = 6
function M.format_duration_padded(sec)
  local text = M.format_duration(sec)
  return string.rep(" ", math.max(0, M.ELAPSED_WIDTH - #text)) .. text
end

local spinners = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
function M.spinner(tick)
  return spinners[(math.floor(tick or 0) % #spinners) + 1]
end

-- draw a progress bar; pass nil for an animated indeterminate bar
function M.bar(fraction, width, tick)
  width = width or 20
  local fill = color and "\27[32m" or ""
  local empty = color and "\27[2m" or ""
  local reset = color and "\27[0m" or ""
  if fraction ~= nil then
    fraction = math.max(0, math.min(1, fraction))
    local filled = math.floor(fraction * width + 0.5)
    return fill .. string.rep("█", filled) .. reset ..
           empty .. string.rep("░", width - filled) .. reset
  end
  local seg = math.max(3, math.floor(width / 4))
  local cycle = width + seg
  local pos = math.floor(tick or 0) % cycle
  local cells = {}
  for i = 1, width do
    local p = i - 1
    local on = p >= pos - seg and p < pos
    cells[i] = on and "█" or "░"
  end
  return fill .. table.concat(cells) .. reset
end

function M.clear_line()
  if M.tty then
    io.write("\r\27[2K")
    io.flush()
  end
end

function M.progress_line(text)
  if not M.tty then return end
  io.write("\r\27[2K" .. text)
  io.flush()
end

-- Two-line live progress block: the step header/bar line and a description
-- line beneath it (aligned to the title column). Redraws in place.
function M.progress_block(line1, line2, first)
  if not M.tty then return end
  if not first then io.write("\r\27[2K\27[1A") end
  io.write("\r\27[2K" .. tostring(line1 or "") .. "\n")
  io.write("\r\27[2K" .. tostring(line2 or ""))
  io.flush()
end

function M.clear_block()
  if not M.tty then return end
  io.write("\r\27[2K\27[1A\r\27[2K")
  io.flush()
end

-- Indent used for the description/summary line under a step title.
function M.step_detail_indent(index, total)
  return string.rep(" ", step_title_col(index, total))
end

function M.command_done(index, total, title, summary, elapsed, opts)
  opts = opts or {}
  local elapsed_str = M.format_duration_padded(elapsed)
  local counter = M.step_counter(index, total)
  local indent = string.rep(" ", step_title_col(index, total))
  local summary_max = math.max(16, M.content_width() - #indent)
  if opts.no_fraction then
    -- Show the step number but no "out of N" fraction (e.g. "01" not "01/09").
    local width = math.max(2, #tostring(total or 0))
    counter = zero_pad(tonumber(index) or 0, width)
    indent = string.rep(" ", 2 + 1 + 1 + #counter + 2)
    summary_max = math.max(16, M.content_width() - #indent)
  end
  local line = "  " .. M.green("✓") .. " " .. M.dim(counter) ..
    "  " .. M.bold(step_title_pad(title))
  if not opts.no_elapsed then
    line = line .. "  " .. M.dim("·  " .. elapsed_str)
  end
  M.println(line)
  if summary and summary ~= "" then
    M.println(indent .. M.dim(U.truncate(summary, summary_max)))
  end
end

function M.command_failed(index, total, title, code, tail, log_path)
  local counter = M.step_counter(index, total)
  local indent = string.rep(" ", step_title_col(index, total))
  M.println("  " .. M.red("✗") .. " " .. M.dim(counter) ..
    "  " .. M.bold(step_title_pad(title)) .. "  " ..
    M.red("failed (exit " .. tostring(code) .. ")"))
  if tail and #tail > 0 then
    M.println(indent .. M.dim("Last output:"))
    for _, line in ipairs(tail) do
      line = U.strip_ansi(line):match("^%s*(.-)%s*$")
      if line ~= "" then
        M.println(indent .. "  " .. M.dim(U.truncate(line,
          math.max(20, M.content_width() - #indent - 2))))
      end
    end
  end
  M.println(indent .. M.dim("Log: " .. tostring(log_path)))
  M.println("")
end

function M.confirm(question, default_yes)
  if os.getenv("SIGNAL_YES") == "1" or not M.tty then return true end
  local suffix = default_yes and " [y/n] " or " [y/n] "
  io.write("  " .. M.accent("?") .. " " .. question .. M.dim(suffix))
  io.flush()
  local ans = io.read("*l")
  M.println("")
  if not ans then return default_yes end
  ans = ans:match("^%s*(.-)%s*$"):lower()
  if ans == "" then return default_yes end
  return ans == "y" or ans == "yes"
end

function M.prompt(question)
  if not M.tty or os.getenv("SIGNAL_YES") == "1" then return "" end
  io.write("  " .. M.accent("?") .. " " .. question)
  io.flush()
  local ans = io.read("*l")
  M.println("")
  if not ans then return "" end
  return ans:match("^%s*(.-)%s*$")
end

-- Hidden-input prompt in the same visual language as confirm/prompt.
function M.password(question)
  if not M.stdin_tty then return nil end
  io.write("  " .. M.accent("?") .. " " .. question)
  io.flush()
  os.execute("stty -echo 2>/dev/null")
  local ans = io.read("*l")
  os.execute("stty echo 2>/dev/null")
  io.write("\n\n")
  io.flush()
  return ans
end

function M.show_log(title, path)
  M.println("  " .. M.accent("▸") .. " " .. M.bold("Log · " .. tostring(title)))
  M.println("    " .. M.dim(tostring(path)))
  local text = U.read(path)
  if not text or text == "" then
    M.println("    " .. M.dim("(no output captured)"))
    return
  end
  local less = U.which("less")
  if M.tty and less then
    io.flush()
    os.execute(U.shell_quote(less) .. " -R +G " .. U.shell_quote(path))
    return
  end
  local lines = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end
  local max = 120
  local start = math.max(1, #lines - max + 1)
  if start > 1 then
    M.println("    " .. M.dim(string.format("… showing last %d of %d lines", max, #lines)))
  end
  for i = start, #lines do
    M.println("    " .. U.strip_ansi(lines[i]))
  end
end

-- Interactive checkbox list: arrows/j/k move, Space toggles, a toggles all,
-- Enter confirms, q/Escape cancels with current marks.
function M.multi_select(title, items, opts)
  opts = opts or {}
  local checked = {}
  for i, item in ipairs(items) do
    checked[i] = item.selected ~= false
  end
  if not M.tty or not M.stdin_tty then
    local out = {}
    for i, item in ipairs(items) do
      if checked[i] then out[#out + 1] = item.value end
    end
    return out
  end
  local cursor = 1
  local total_lines = 4 -- title + blank below title + blank before footer + footer
  for _, item in ipairs(items) do
    total_lines = total_lines + 1 + ((item.detail and item.detail ~= "") and 1 or 0)
  end
  local old_stty = nil
  local p = io.popen("stty -g 2>/dev/null")
  if p then old_stty = p:read("*l"); p:close() end
  os.execute("stty -icanon -echo min 1 time 0 2>/dev/null")
  local function render(first)
    if not first then
      io.write("\27[" .. total_lines .. "A")
    end
    local width = M.content_width()
    local num_width = math.max(2, #tostring(#items))
    local col_widths = {}
    for _, item in ipairs(items) do
      for j, value in ipairs(item.columns or {}) do
        col_widths[j] = math.max(col_widths[j] or 0, #tostring(value or ""))
      end
    end
    local col_count = #col_widths
    local reserved = 0
    for _, w in ipairs(col_widths) do reserved = reserved + 2 + w end
    local label_width = 0
    for _, item in ipairs(items) do
      label_width = math.max(label_width, #(item.label or ""))
    end
    label_width = math.min(label_width, math.max(12, width - 12 - reserved))
    io.write("\r\27[K  " .. M.bold(title) .. "\n\n")
    for i, item in ipairs(items) do
      local mark = checked[i] and "[x]" or "[ ]"
      local pointer = (i == cursor) and M.accent("›") or " "
      local number = zero_pad(i, num_width)
      local label_text = M.pad(U.truncate(item.label or "", math.max(8, label_width)), label_width)
      local line = "  " .. pointer .. " " .. mark .. " " ..
        M.accent(number) .. "  " .. M.bold(label_text)
      if col_count > 0 then
        for j, value in ipairs(item.columns or {}) do
          local text = M.pad(U.truncate(tostring(value or ""), col_widths[j]), col_widths[j])
          local style = item.column_styles and item.column_styles[j]
          if style and M[style] then text = M[style](text) end
          line = line .. "  " .. text
        end
      end
      io.write("\r\27[K" .. line .. "\n")
      if item.detail and item.detail ~= "" then
        io.write("\r\27[K" .. string.rep(" ", 12) ..
          M.dim(U.truncate(item.detail, math.max(8, width - 12))) .. "\n")
      end
    end
    io.write("\r\27[K\n")
    io.write("\r\27[K  " .. M.dim("[↑/↓] move · [space] toggle · [a] all/none · [enter] confirm") .. "\n")
    io.flush()
  end
  render(true)
  while true do
    local ch = io.read(1)
    if not ch then break end
    if ch == "\27" then
      local c1 = io.read(1)
      local c2 = (c1 == "[") and io.read(1) or nil
      if c2 == "A" then
        cursor = math.max(1, cursor - 1)
      elseif c2 == "B" then
        cursor = math.min(#items, cursor + 1)
      else
        break
      end
    elseif ch == "k" then
      cursor = math.max(1, cursor - 1)
    elseif ch == "j" then
      cursor = math.min(#items, cursor + 1)
    elseif ch == " " then
      if items[cursor] then checked[cursor] = not checked[cursor] end
    elseif ch == "a" or ch == "A" then
      local all = true
      for i = 1, #items do if not checked[i] then all = false; break end end
      for i = 1, #items do checked[i] = not all end
    elseif ch == "\r" or ch == "\n" or ch == "q" or ch == "Q" then
      break
    end
    render(false)
  end
  if old_stty and old_stty ~= "" then
    os.execute("stty " .. U.shell_quote(old_stty) .. " 2>/dev/null")
  else
    os.execute("stty icanon echo 2>/dev/null")
  end
  io.write("\n")
  io.flush()
  local out = {}
  for i, item in ipairs(items) do
    if checked[i] then out[#out + 1] = item.value end
  end
  return out
end

return M
