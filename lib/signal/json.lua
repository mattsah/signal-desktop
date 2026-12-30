-- Minimal JSON encoder/decoder for Signal helpers (no Lua JSON package in Debian base).
local M = {}

local escape_map = {
  ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
  ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
}

local function escape_char(c)
  return escape_map[c] or string.format("\\u%04x", c:byte())
end

local function encode_string(s)
  return '"' .. s:gsub('[%z\1-\31"\\]', escape_char) .. '"'
end

local function encode_value(v, seen)
  local tv = type(v)
  if tv == "nil" then return "null" end
  if tv == "boolean" then return v and "true" or "false" end
  if tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    if math.type and math.type(v) == "integer" then return tostring(v) end
    return string.format("%.14g", v)
  end
  if tv == "string" then return encode_string(v) end
  if tv == "table" then
    if seen[v] then error("json: cycle detected") end
    seen[v] = true
    local is_array = true
    local max_i = 0
    for k in pairs(v) do
      if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
        is_array = false
        break
      end
      if k > max_i then max_i = k end
    end
    if is_array and max_i ~= #v then is_array = false end
    local out = {}
    if is_array then
      for i = 1, #v do out[i] = encode_value(v[i], seen) end
      seen[v] = nil
      return "[" .. table.concat(out, ",") .. "]"
    end
    for k, val in pairs(v) do
      if type(k) == "string" then
        out[#out + 1] = encode_string(k) .. ":" .. encode_value(val, seen)
      end
    end
    seen[v] = nil
    return "{" .. table.concat(out, ",") .. "}"
  end
  error("json: unsupported type " .. tv)
end

function M.encode(v)
  return encode_value(v, {})
end

local function utf8_char(cp)
  if cp <= 0x7f then
    return string.char(cp)
  elseif cp <= 0x7ff then
    return string.char(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f))
  elseif cp <= 0xffff then
    return string.char(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f),
      0x80 | (cp & 0x3f))
  elseif cp <= 0x10ffff then
    return string.char(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f),
      0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f))
  end
  return "\u{FFFD}"
end

local function skip_ws(s, i)
  while true do
    local c = s:sub(i, i)
    if c == " " or c == "\t" or c == "\r" or c == "\n" then
      i = i + 1
    else
      return i
    end
  end
end

local parse_value

local function parse_string(s, i)
  -- s:sub(i,i) is the opening quote
  i = i + 1
  local out = {}
  while true do
    local j = s:find('["\\]', i)
    if not j then error("json: unterminated string") end
    if j > i then out[#out + 1] = s:sub(i, j - 1) end
    local c = s:sub(j, j)
    if c == '"' then return table.concat(out), j + 1 end
    local e = s:sub(j + 1, j + 1)
    if e == '"' or e == "\\" or e == "/" then
      out[#out + 1] = e
      i = j + 2
    elseif e == "b" then out[#out + 1] = "\b"; i = j + 2
    elseif e == "f" then out[#out + 1] = "\f"; i = j + 2
    elseif e == "n" then out[#out + 1] = "\n"; i = j + 2
    elseif e == "r" then out[#out + 1] = "\r"; i = j + 2
    elseif e == "t" then out[#out + 1] = "\t"; i = j + 2
    elseif e == "u" then
      local hex = s:sub(j + 2, j + 5)
      if #hex ~= 4 or not hex:match("^%x%x%x%x$") then
        error("json: invalid unicode escape")
      end
      local cp = tonumber(hex, 16)
      i = j + 6
      if cp >= 0xd800 and cp <= 0xdbff and s:sub(i, i + 1) == "\\u" then
        local hex2 = s:sub(i + 2, i + 5)
        if hex2:match("^%x%x%x%x$") then
          local low = tonumber(hex2, 16)
          if low >= 0xdc00 and low <= 0xdfff then
            cp = 0x10000 + ((cp - 0xd800) << 10) + (low - 0xdc00)
            i = i + 6
          end
        end
      end
      out[#out + 1] = utf8_char(cp)
    else
      error("json: invalid escape")
    end
  end
end

local function parse_number(s, i)
  local j = i
  if s:sub(j, j) == "-" then j = j + 1 end
  while s:sub(j, j):match("%d") do j = j + 1 end
  if s:sub(j, j) == "." then
    j = j + 1
    while s:sub(j, j):match("%d") do j = j + 1 end
  end
  local e = s:sub(j, j)
  if e == "e" or e == "E" then
    j = j + 1
    if s:sub(j, j) == "+" or s:sub(j, j) == "-" then j = j + 1 end
    while s:sub(j, j):match("%d") do j = j + 1 end
  end
  local num = tonumber(s:sub(i, j - 1))
  if not num then error("json: invalid number") end
  return num, j
end

local function parse_array(s, i)
  i = skip_ws(s, i + 1)
  local arr = {}
  if s:sub(i, i) == "]" then return arr, i + 1 end
  local n = 0
  while true do
    local val
    val, i = parse_value(s, i)
    n = n + 1
    arr[n] = val
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == "]" then return arr, i + 1 end
    if c ~= "," then error("json: expected , or ]") end
    i = skip_ws(s, i + 1)
  end
end

local function parse_object(s, i)
  i = skip_ws(s, i + 1)
  local obj = {}
  if s:sub(i, i) == "}" then return obj, i + 1 end
  while true do
    if s:sub(i, i) ~= '"' then error("json: expected object key") end
    local key
    key, i = parse_string(s, i)
    i = skip_ws(s, i)
    if s:sub(i, i) ~= ":" then error("json: expected :") end
    i = skip_ws(s, i + 1)
    local val
    val, i = parse_value(s, i)
    obj[key] = val
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == "}" then return obj, i + 1 end
    if c ~= "," then error("json: expected , or }") end
    i = skip_ws(s, i + 1)
  end
end

parse_value = function(s, i)
  i = skip_ws(s, i)
  local c = s:sub(i, i)
  if c == '"' then return parse_string(s, i) end
  if c == "{" then return parse_object(s, i) end
  if c == "[" then return parse_array(s, i) end
  if c == "t" and s:sub(i, i + 3) == "true" then return true, i + 4 end
  if c == "f" and s:sub(i, i + 4) == "false" then return false, i + 5 end
  if c == "n" and s:sub(i, i + 3) == "null" then return nil, i + 4 end
  if c == "-" or c:match("%d") then return parse_number(s, i) end
  error("json: unexpected character at " .. tostring(i))
end

function M.decode(s)
  if type(s) ~= "string" then return nil, "not a string" end
  local ok, value, pos = pcall(function()
    local v, p = parse_value(s, 1)
    p = skip_ws(s, p)
    if p <= #s then error("json: trailing data") end
    return v, p
  end)
  if not ok then return nil, value end
  return value, pos
end

return M
