-- Runtime helpers called from compiled templates.

local errors = require("tmpl.errors")

local R = {}

---------------------------------------------------------------------------
-- Safe strings: values that must not be HTML-escaped again

local Safe = {}
Safe.__index = Safe
Safe.__tostring = function(s) return s.value end
Safe.__concat = function(a, b) return R.str(a) .. R.str(b) end

function R.is_safe(v)
  return getmetatable(v) == Safe
end

function R.str(v)
  if v == nil then return "" end
  local t = type(v)
  if t == "string" then return v end
  if t == "table" and getmetatable(v) == Safe then return v.value end
  return tostring(v)
end

function R.safe(v)
  if R.is_safe(v) then return v end
  return setmetatable({ value = R.str(v) }, Safe)
end

local HTML_ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" }

function R.escape_html(s)
  return (s:gsub("[&<>\"']", HTML_ESCAPES))
end

--- Converts a value for output with autoescaping.
function R.escape(v)
  if R.is_safe(v) then return v.value end
  return R.escape_html(R.str(v))
end

---------------------------------------------------------------------------
-- Truthiness like Jinja/Python: nil, false, 0, "" and empty tables are false.

function R.truthy(v)
  if v == nil or v == false or v == 0 or v == "" then return false end
  if type(v) == "table" then
    if R.is_safe(v) then return v.value ~= "" end
    return next(v) ~= nil
  end
  return true
end

---------------------------------------------------------------------------
-- Tables

--- A table is a sequence when its keys are exactly 1..n.
function R.is_array(t)
  local n = #t
  local count = 0
  for k in pairs(t) do
    if math.type(k) ~= "integer" or k < 1 or k > n then return false end
    count = count + 1
  end
  return count == n
end

-- Keys of mixed types sort numbers first, then strings, then the rest.
local TYPE_ORDER = { number = 1, string = 2, boolean = 3 }

local function key_less(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then
    return (TYPE_ORDER[ta] or 9) < (TYPE_ORDER[tb] or 9)
  end
  if ta == "number" or ta == "string" then return a < b end
  return tostring(a) < tostring(b)
end

--- Keys of a table in a stable order (so output is deterministic).
function R.sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, key_less)
  return keys
end

--- Prepares a for loop. Returns two lists (first and second loop variable)
--- and their length.
---   arrays:  for v in xs -> values;        for i, v in xs -> index, value
---   maps:    for k in m  -> sorted keys;   for k, v in m  -> key, value
---   strings: UTF-8 characters
function R.iter(value, nvars)
  local firsts, seconds = {}, {}
  local tv = type(value)
  if value == nil then
    return firsts, seconds, 0
  elseif tv == "string" then
    local i = 0
    for ch in value:gmatch(utf8.charpattern) do
      i = i + 1
      firsts[i], seconds[i] = (nvars == 2 and i or ch), ch
    end
    return firsts, seconds, i
  elseif tv ~= "table" or R.is_safe(value) then
    error(("cannot loop over a %s"):format(R.is_safe(value) and "string" or tv), 0)
  end

  if R.is_array(value) then
    for i, v in ipairs(value) do
      if nvars == 2 then
        firsts[i], seconds[i] = i, v
      else
        firsts[i] = v
      end
    end
    return firsts, seconds, #value
  end
  local keys = R.sorted_keys(value)
  for i, k in ipairs(keys) do
    firsts[i], seconds[i] = k, value[k]
  end
  return firsts, seconds, #keys
end

--- The `loop` variable inside for loops.
function R.loop_info(i, n)
  return {
    index = i, index0 = i - 1,
    revindex = n - i + 1, revindex0 = n - i,
    first = i == 1, last = i == n, length = n,
  }
end

--- `x in container`
function R.contains(container, item)
  local tc = type(container)
  if tc == "string" or R.is_safe(container) then
    return R.str(container):find(R.str(item), 1, true) ~= nil
  elseif tc == "table" then
    if R.is_array(container) then
      for _, v in ipairs(container) do
        if v == item then return true end
      end
      return false
    end
    return container[item] ~= nil
  end
  return false
end

---------------------------------------------------------------------------
-- Variable access

--- New scope whose missing names are looked up in `parent`.
function R.scope(parent)
  return setmetatable({}, { __index = parent })
end

--- Root scope: template variables first, then globals (functions such as range).
function R.root_scope(data, globals)
  local base = setmetatable({}, {
    __index = function(_, k)
      local v = data[k]
      if v == nil then v = globals[k] end
      return v
    end,
  })
  return R.scope(base)
end

function R.get(ctx, name)
  return ctx[name]
end

function R.get_strict(ctx, name)
  local v = ctx[name]
  if v == nil then
    error(("undefined variable '%s'"):format(name), 0)
  end
  return v
end

function R.attr(obj, key)
  if type(obj) == "table" then return obj[key] end
  return nil
end

function R.attr_strict(obj, key)
  if type(obj) ~= "table" then
    error(("cannot read attribute '%s' of %s"):format(R.str(key), obj == nil and "nil" or type(obj)), 0)
  end
  local v = obj[key]
  if v == nil then
    error(("undefined attribute '%s'"):format(R.str(key)), 0)
  end
  return v
end

local function callable(f)
  if type(f) == "function" then return true end
  local mt = getmetatable(f)
  return type(mt) == "table" and mt.__call ~= nil
end

function R.call(f, desc, ...)
  if not callable(f) then
    error(("'%s' is not a function (got %s)"):format(desc, f == nil and "nil" or type(f)), 0)
  end
  return f(...)
end

function R.concat(a, b)
  return R.str(a) .. R.str(b)
end

---------------------------------------------------------------------------
-- Arithmetic with readable errors

local function num(v, op)
  local n = tonumber(v)
  if n == nil then
    error(("cannot use %s in arithmetic ('%s')"):format(v == nil and "nil" or ("%s %q"):format(type(v), R.str(v)), op), 0)
  end
  return n
end

R.arith = {
  ["+"] = function(a, b) return num(a, "+") + num(b, "+") end,
  ["-"] = function(a, b) return num(a, "-") - num(b, "-") end,
  ["*"] = function(a, b) return num(a, "*") * num(b, "*") end,
  ["/"] = function(a, b) return num(a, "/") / num(b, "/") end,
  ["%"] = function(a, b) return num(a, "%") % num(b, "%") end,
}

function R.neg(a)
  return -num(a, "-")
end

function R.compare(op, a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb or (ta ~= "number" and ta ~= "string") then
    error(("cannot compare %s with %s ('%s')"):format(a == nil and "nil" or ta, b == nil and "nil" or tb, op), 0)
  end
  if op == "<" then return a < b end
  if op == ">" then return a > b end
  if op == "<=" then return a <= b end
  return a >= b
end

---------------------------------------------------------------------------
-- Inheritance and includes

--- Renders the most derived version of a block.
function R.block(chain, name, ctx, out)
  chain[name][1](ctx, out, chain, 1)
end

--- super(): renders the parent's version of the current block.
function R.super(chain, name, depth, ctx)
  local parent = chain[name][depth + 1]
  if not parent then
    error(("block '%s' has no parent block to call with super()"):format(name), 0)
  end
  local buf = {}
  parent(ctx, buf, chain, depth + 1)
  return R.safe(table.concat(buf))
end

R.MAX_INCLUDE_DEPTH = 50
local include_depth = 0

function R.include(env, name, ctx, out)
  if type(name) ~= "string" then
    error(("include expects a template name, got %s"):format(type(name)), 0)
  end
  if include_depth >= R.MAX_INCLUDE_DEPTH then
    error(("include nested deeper than %d levels (recursive include of '%s'?)"):format(R.MAX_INCLUDE_DEPTH, name), 0)
  end
  local template = env:get(name)
  -- no pcall here: an error must keep the included template's stack frame so
  -- that it is reported with that template's name and line
  include_depth = include_depth + 1
  template:render_into(R.scope(ctx), out)
  include_depth = include_depth - 1
end

-- Lets Template:render reset the counter (an error skips the decrement).
function R.reset_include_depth(v)
  local old = include_depth
  include_depth = v or 0
  return old
end

R.errors = errors

return R
