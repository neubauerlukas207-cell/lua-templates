-- Built-in filters. A filter receives the value and the arguments written in
-- parentheses: {{ name | truncate(10, "…") }} calls truncate(name, 10, "…").

local R = require("tmpl.runtime")

local F = {}

local str = R.str

local function ulen(s)
  return utf8.len(s) or #s
end

local function usub(s, i, j)
  local n = ulen(s)
  if i < 0 then i = n + i + 1 end
  j = j or n
  if j < 0 then j = n + j + 1 end
  if i > j or i > n then return "" end
  local from = utf8.offset(s, i) or (#s + 1)
  local to = (utf8.offset(s, j + 1) or (#s + 1)) - 1
  return s:sub(from, to)
end

local function list(v, filter)
  if v == nil then return {} end
  if type(v) ~= "table" or R.is_safe(v) then
    error(("filter '%s' expects a list, got %s"):format(filter, type(v)), 0)
  end
  if not R.is_array(v) then
    error(("filter '%s' expects a list, got a table with non-sequence keys"):format(filter), 0)
  end
  return v
end

local function pick(item, attr)
  if attr == nil then return item end
  if type(item) ~= "table" then return nil end
  return item[attr]
end

-- strings ------------------------------------------------------------------

function F.upper(v) return str(v):upper() end
function F.lower(v) return str(v):lower() end

function F.capitalize(v)
  local s = str(v)
  return s:sub(1, 1):upper() .. s:sub(2):lower()
end

function F.title(v)
  return (str(v):gsub("(%a)([%w']*)", function(first, rest)
    return first:upper() .. rest:lower()
  end))
end

function F.trim(v)
  return (str(v):gsub("^%s+", ""):gsub("%s+$", ""))
end

function F.replace(v, old, new)
  local s, o = str(v), str(old)
  if o == "" then return s end
  local escaped = o:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
  return (s:gsub(escaped, (str(new):gsub("%%", "%%%%"))))
end

--- Shortens text to `length` characters (UTF-8 aware) and appends `ending`.
function F.truncate(v, length, ending)
  local s = str(v)
  length = length or 255
  ending = ending == nil and "..." or str(ending)
  if ulen(s) <= length then return s end
  local cut = usub(s, 1, math.max(length - ulen(ending), 0))
  return (cut:gsub("%s+$", "")) .. ending
end

function F.wordcount(v)
  local n = 0
  for _ in str(v):gmatch("%S+") do n = n + 1 end
  return n
end

function F.striptags(v)
  local s = str(v):gsub("<[^>]*>", ""):gsub("%s+", " ")
  return (s:gsub("^ ", ""):gsub(" $", ""))
end

function F.urlencode(v)
  return (str(v):gsub("[^%w%-%._~]", function(c)
    return ("%%%02X"):format(c:byte())
  end))
end

--- Escapes the text and turns newlines into <br>.
function F.nl2br(v)
  local escaped = R.escape(v)
  return R.safe((escaped:gsub("\r?\n", "<br>\n")))
end

--- printf-style formatting: {{ "%.2f" | format(price) }}
function F.format(v, ...)
  local ok, res = pcall(string.format, str(v), ...)
  if not ok then
    error(("filter 'format': %s"):format(tostring(res):gsub("^.-:%d+: ", "")), 0)
  end
  return res
end

-- escaping -------------------------------------------------------------------

function F.escape(v) return R.safe(R.escape(v)) end
F.e = F.escape
function F.safe(v) return R.safe(v) end
F.string = function(v) return str(v) end

-- values -----------------------------------------------------------------------

--- Value for nil (or, with boolean = true, for any falsy value like "").
function F.default(v, fallback, boolean)
  if v == nil or (boolean and not R.truthy(v)) then
    return fallback
  end
  return v
end
F.d = F.default

function F.length(v)
  if v == nil then return 0 end
  if type(v) == "string" or R.is_safe(v) then return ulen(str(v)) end
  if type(v) == "table" then
    local n = 0
    for _ in pairs(v) do n = n + 1 end
    return n
  end
  error(("filter 'length' cannot measure a %s"):format(type(v)), 0)
end
F.count = F.length

function F.int(v, fallback)
  local n = tonumber(type(v) == "string" and F.trim(v) or v)
  if n == nil then return fallback or 0 end
  return math.tointeger(n >= 0 and math.floor(n) or math.ceil(n))
end

function F.float(v, fallback)
  local n = tonumber(type(v) == "string" and F.trim(v) or v)
  if n == nil then return fallback or 0.0 end
  return n + 0.0
end

function F.abs(v) return math.abs(tonumber(v) or error("filter 'abs' expects a number", 0)) end

--- Rounds half away from zero. precision 0 gives an integer.
function F.round(v, precision)
  local n = tonumber(v)
  if n == nil then error("filter 'round' expects a number", 0) end
  precision = precision or 0
  local m = 10 ^ precision
  local r = (n >= 0 and math.floor(n * m + 0.5) or math.ceil(n * m - 0.5)) / m
  if precision == 0 then return math.tointeger(r) or r end
  return r
end

-- lists ------------------------------------------------------------------------

--- Joins list items; with attr joins that attribute of each item.
function F.join(v, sep, attr)
  local parts = {}
  for i, item in ipairs(list(v, "join")) do
    parts[i] = str(pick(item, attr))
  end
  return table.concat(parts, sep == nil and "" or str(sep))
end

function F.first(v)
  if type(v) == "string" then return usub(v, 1, 1) end
  return list(v, "first")[1]
end

function F.last(v)
  if type(v) == "string" then return usub(v, -1, -1) end
  local l = list(v, "last")
  return l[#l]
end

function F.reverse(v)
  if type(v) == "string" then
    local chars = {}
    for ch in v:gmatch(utf8.charpattern) do table.insert(chars, 1, ch) end
    return table.concat(chars)
  end
  local l, out = list(v, "reverse"), {}
  for i = #l, 1, -1 do out[#out + 1] = l[i] end
  return out
end

--- Sorted copy; sort("price") sorts by an attribute, sort(nil, true) descending.
function F.sort(v, attr, descending)
  local out = {}
  for i, item in ipairs(list(v, "sort")) do out[i] = item end
  local ok, err = pcall(table.sort, out, function(a, b)
    local x, y = pick(a, attr), pick(b, attr)
    if descending then x, y = y, x end
    return x < y
  end)
  if not ok then
    error(("filter 'sort': cannot compare items (%s)"):format(tostring(err):gsub("^.-:%d+: ", "")), 0)
  end
  return out
end

--- List of one attribute of every item: users | map("name").
function F.map(v, attr)
  local out = {}
  for i, item in ipairs(list(v, "map")) do out[i] = pick(item, attr) end
  return out
end

function F.sum(v, attr)
  local total = 0
  for _, item in ipairs(list(v, "sum")) do
    total = total + (tonumber(pick(item, attr)) or 0)
  end
  return total
end

function F.unique(v)
  local seen, out = {}, {}
  for _, item in ipairs(list(v, "unique")) do
    if not seen[item] then
      seen[item] = true
      out[#out + 1] = item
    end
  end
  return out
end

--- Splits a list into rows of `size` items.
function F.batch(v, size)
  size = math.tointeger(size)
  if not size or size < 1 then error("filter 'batch' expects a positive size", 0) end
  local rows = {}
  for i, item in ipairs(list(v, "batch")) do
    local r = (i - 1) // size + 1
    rows[r] = rows[r] or {}
    table.insert(rows[r], item)
  end
  return rows
end

function F.keys(v)
  if type(v) ~= "table" then return {} end
  return R.sorted_keys(v)
end

function F.values(v)
  if type(v) ~= "table" then return {} end
  local out = {}
  for i, k in ipairs(R.sorted_keys(v)) do out[i] = v[k] end
  return out
end

return F
