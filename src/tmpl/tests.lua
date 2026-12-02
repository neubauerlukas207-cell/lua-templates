-- Built-in tests for `is`: {% if n is odd %}, {% if user is defined %}.

local R = require("tmpl.runtime")

local T = {}

function T.defined(v) return v ~= nil end
function T.undefined(v) return v == nil end
T.none = T.undefined
T["nil"] = T.undefined

function T.odd(v) return math.type(v) == "integer" and v % 2 == 1 end
function T.even(v) return math.type(v) == "integer" and v % 2 == 0 end

function T.divisibleby(v, n)
  return math.type(v) == "integer" and math.type(n) == "integer" and n ~= 0 and v % n == 0
end

function T.number(v) return type(v) == "number" end
function T.string(v) return type(v) == "string" or R.is_safe(v) end
function T.boolean(v) return type(v) == "boolean" end
function T.table(v) return type(v) == "table" and not R.is_safe(v) end
function T.sequence(v) return T.table(v) and R.is_array(v) end
function T.empty(v) return not R.truthy(v) end

return T
