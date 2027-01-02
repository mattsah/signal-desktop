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
  local j = s:find("[^ \t\r\n]", i)
  return j or (#s + 1)
end

local parse_value

local function parse_string(s, i)
  -- s:byte(i) is the opening quote. Fast path returns the common unescaped
  -- string with one substring instead of building a chunk table.
  i = i + 1
  local chunks = nil
  while true do
    local j = s:find('["\\]', i)
    if not j then error("json: unterminated string") end
    if s:byte(j) == 34 then -- closing quote
      local tail = s:sub(i, j - 1)
      if not chunks then return tail, j + 1 end
      chunks[#chunks + 1] = tail
      return table.concat(chunks), j + 1
    end
    chunks = chunks or {}
    if j > i then chunks[#chunks + 1] = s:sub(i, j - 1) end
    local e = s:byte(j + 1)
    if e == 34 or e == 92 or e == 47 then -- " \ /
      chunks[#chunks + 1] = string.char(e)
      i = j + 2
    elseif e == 98 then chunks[#chunks + 1] = "\b"; i = j + 2
    elseif e == 102 then chunks[#chunks + 1] = "\f"; i = j + 2
    elseif e == 110 then chunks[#chunks + 1] = "\n"; i = j + 2
    elseif e == 114 then chunks[#chunks + 1] = "\r"; i = j + 2
    elseif e == 116 then chunks[#chunks + 1] = "\t"; i = j + 2
    elseif e == 117 then -- u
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
      chunks[#chunks + 1] = utf8_char(cp)
    else
      error("json: invalid escape")
    end
  end
end

local function parse_number(s, i)
  local j = i
  if s:byte(j) == 45 then j = j + 1 end -- -
  local digits = s:match("^%d+", j)
  if digits then j = j + #digits end
  if s:byte(j) == 46 then -- .
    j = j + 1
    local frac = s:match("^%d*", j)
    if frac then j = j + #frac end
  end
  local e = s:byte(j)
  if e == 101 or e == 69 then -- e E
    j = j + 1
    local sign = s:byte(j)
    if sign == 43 or sign == 45 then j = j + 1 end
    local exp = s:match("^%d*", j)
    if exp then j = j + #exp end
  end
  local num = tonumber(s:sub(i, j - 1))
  if not num then error("json: invalid number") end
  return num, j
end

local function parse_array(s, i)
  i = skip_ws(s, i + 1)
  local arr = {}
  if s:byte(i) == 93 then return arr, i + 1 end -- ]
  local n = 0
  while true do
    local val
    val, i = parse_value(s, i)
    n = n + 1
    arr[n] = val
    i = skip_ws(s, i)
    local c = s:byte(i)
    if c == 93 then return arr, i + 1 end
    if c ~= 44 then error("json: expected , or ]") end -- ,
    i = skip_ws(s, i + 1)
  end
end

local function parse_object(s, i)
  i = skip_ws(s, i + 1)
  local obj = {}
  if s:byte(i) == 125 then return obj, i + 1 end -- }
  while true do
    if s:byte(i) ~= 34 then error("json: expected object key") end
    local key
    key, i = parse_string(s, i)
    i = skip_ws(s, i)
    if s:byte(i) ~= 58 then error("json: expected :") end
    i = skip_ws(s, i + 1)
    local val
    val, i = parse_value(s, i)
    obj[key] = val
    i = skip_ws(s, i)
    local c = s:byte(i)
    if c == 125 then return obj, i + 1 end
    if c ~= 44 then error("json: expected , or }") end
    i = skip_ws(s, i + 1)
  end
end

parse_value = function(s, i)
  i = skip_ws(s, i)
  local c = s:byte(i)
  if c == 34 then return parse_string(s, i) end
  if c == 123 then return parse_object(s, i) end
  if c == 91 then return parse_array(s, i) end
  if c == 116 and s:byte(i + 1) == 114 and s:byte(i + 2) == 117 and
     s:byte(i + 3) == 101 then
    return true, i + 4
  end
  if c == 102 and s:byte(i + 1) == 97 and s:byte(i + 2) == 108 and
     s:byte(i + 3) == 115 and s:byte(i + 4) == 101 then
    return false, i + 5
  end
  if c == 110 and s:byte(i + 1) == 117 and s:byte(i + 2) == 108 and
     s:byte(i + 3) == 108 then
    return nil, i + 4
  end
  if c == 45 or (c and c >= 48 and c <= 57) then return parse_number(s, i) end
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
