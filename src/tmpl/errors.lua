-- Error objects with the template name and line.

local M = {}

local TemplateError = {}
TemplateError.__index = TemplateError

TemplateError.__tostring = function(e)
  if e.name and e.line then
    return ("%s:%d: %s"):format(e.name, e.line, e.message)
  elseif e.name then
    return ("%s: %s"):format(e.name, e.message)
  end
  return e.message
end

--- Creates an error. kind is "syntax", "runtime" or "not_found".
function M.new(kind, message, name, line)
  return setmetatable({ kind = kind, message = message, name = name, line = line }, TemplateError)
end

--- Raises a syntax error at a template position.
function M.syntax(name, line, fmt, ...)
  error(M.new("syntax", fmt:format(...), name, line), 0)
end

function M.is_error(v)
  return getmetatable(v) == TemplateError
end

return M
