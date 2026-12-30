-- `signal-de-check`: print environment and session diagnostics.
local C = require("signal.check")

return { main = function(args)
  if #args > 0 then
    io.stderr:write("signal-de-check: takes no arguments\n")
    os.exit(2)
  end
  C.print()
end }
