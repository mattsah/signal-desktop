-- Tiny assertion helpers for Signal Desktop's dependency-free Lua test suite.
local M = {}

function M.eq(actual, expected, label)
  if actual ~= expected then
    error(string.format("%s: expected %s, got %s", label or "value",
      tostring(expected), tostring(actual)), 2)
  end
end

function M.ok(value, label)
  if not value then error(label or "expected value to be truthy", 2) end
end

function M.contains(text, needle, label)
  text, needle = tostring(text), tostring(needle)
  if not text:find(needle, 1, true) then
    error(string.format("%s: expected %q to contain %q",
      label or "text", text, needle), 2)
  end
end

function M.not_contains(text, needle, label)
  text, needle = tostring(text), tostring(needle)
  if text:find(needle, 1, true) then
    error(string.format("%s: expected %q not to contain %q",
      label or "text", text, needle), 2)
  end
end

return M
