--- tmpl: a small Jinja-like template engine in pure Lua 5.4.
--
--   local tmpl = require("tmpl")
--   local env = tmpl.new({ loader = tmpl.file_loader("templates") })
--   print(env:render("page.html", { user = { name = "Ada" } }))
--
-- Templates are parsed, compiled into Lua source code, loaded as a Lua
-- function and cached by name.

local parser = require("tmpl.parser")
local compiler = require("tmpl.compiler")
local runtime = require("tmpl.runtime")
local errors = require("tmpl.errors")
local builtin_filters = require("tmpl.filters")
local builtin_tests = require("tmpl.tests")

local M = { _VERSION = "1.0.0" }

M.TemplateError = errors
M.safe = runtime.safe
M.escape = runtime.escape_html

-- chunk name -> { name, linemap }; weak values, the template keeps it alive
local chunks = setmetatable({}, { __mode = "v" })
local chunk_counter = 0

---------------------------------------------------------------------------
-- Error location

local function clean_message(msg, chunk_source)
  local prefix = chunk_source:sub(2) .. ":"
  if msg:sub(1, #prefix) == prefix then
    msg = msg:sub(#prefix + 1):gsub("^%d+: ", "", 1)
  end
  -- errors raised with a position inside a Lua module (e.g. a custom filter)
  return (msg:gsub("^[%w_%./\\%-]+%.lua:%d+: ", "", 1))
end

-- Finds the innermost compiled template on the stack and returns its info and
-- the template line being executed.
local function template_frame()
  for level = 2, 200 do
    local info = debug.getinfo(level, "Sl")
    if not info then return nil end
    local chunk = chunks[info.source]
    if chunk then
      return chunk, chunk.linemap[info.currentline], info.source
    end
  end
  return nil
end

-- xpcall message handler: turns any error into a TemplateError that points
-- at the template line.
local function locate(err)
  if errors.is_error(err) then
    if err.line == nil and err.kind ~= "syntax" then
      local chunk, line = template_frame()
      if chunk then
        err.name, err.line = chunk.name, line
      end
    end
    return err
  end
  local msg = tostring(err)
  local chunk, line, source = template_frame()
  if chunk then
    return errors.new("runtime", clean_message(msg, source), chunk.name, line)
  end
  return errors.new("runtime", msg)
end

---------------------------------------------------------------------------
-- Template

local Template = {}
Template.__index = Template

--- Renders the template with the given variables and returns a string.
function Template:render(data)
  local out = {}
  local scope = runtime.root_scope(data or {}, self.env.globals)
  local saved = runtime.reset_include_depth(0)
  local ok, err = xpcall(self.render_into, locate, self, scope, out)
  runtime.reset_include_depth(saved)
  if not ok then error(err, 0) end
  return table.concat(out)
end

--- Renders into an existing buffer with an existing scope (used by include).
function Template:render_into(ctx, out)
  local chain = {}
  local t, seen = self, {}
  while true do
    seen[t] = true
    for name, fn in pairs(t.blocks) do
      local list = chain[name]
      if not list then
        list = {}
        chain[name] = list
      end
      list[#list + 1] = fn
    end
    if not t.extends then break end

    local ok, parent = pcall(t.env.get, t.env, t.extends)
    if not ok then
      if errors.is_error(parent) and parent.kind == "not_found" then
        parent.name, parent.line = t.name, t.extends_line
      end
      error(parent, 0)
    end
    if seen[parent] then
      error(errors.new("runtime", ("circular extends: '%s' extends '%s'"):format(t.name, parent.name),
        t.name, t.extends_line), 0)
    end
    t = parent
  end
  t.root(ctx, out, chain)
end

---------------------------------------------------------------------------
-- Environment

local Environment = {}
Environment.__index = Environment

--- range(n) -> 1..n, range(a, b) -> a..b, range(a, b, step); like a numeric for.
local function range(a, b, step)
  if b == nil then a, b = 1, a end
  step = step or 1
  if step == 0 then error("range() step must not be 0", 0) end
  local out = {}
  for i = a, b, step do out[#out + 1] = i end
  return out
end

--- Creates an environment.
--   loader     function(name) -> source | nil, err   (see file_loader, dict_loader)
--   autoescape escape HTML in {{ }} (default true)
--   strict     undefined variables and attributes are errors (default false)
--   filters    extra filters { name = function(value, ...) }
--   globals    extra global variables and functions
function M.new(opts)
  opts = opts or {}
  local env = setmetatable({
    loader = opts.loader,
    autoescape = opts.autoescape ~= false,
    strict = opts.strict == true,
    filters = setmetatable({}, { __index = builtin_filters }),
    tests = setmetatable({}, { __index = builtin_tests }),
    globals = { range = range },
    cache = {},
    stats = { compiled = 0, cache_hits = 0 },
  }, Environment)
  for k, f in pairs(opts.filters or {}) do env.filters[k] = f end
  for k, v in pairs(opts.globals or {}) do env.globals[k] = v end
  return env
end

--- Compiles source into a Lua function. Not cached.
function Environment:from_string(source, name)
  name = name or "<string>"
  local ast = parser.parse(source, name)
  local code, linemap = compiler.compile(ast, name, {
    strict = self.strict,
    autoescape = self.autoescape,
    filters = self.filters,
    tests = self.tests,
  })
  chunk_counter = chunk_counter + 1
  local chunkname = ("=tmpl#%d:%s"):format(chunk_counter, name)
  local fn, err = load(code, chunkname, "t", {}) -- empty environment: no access to Lua globals
  if not fn then
    error(errors.new("syntax", "internal compiler error: " .. tostring(err), name), 0)
  end
  local module = fn(runtime, self.filters, self.tests, self)
  local info = { name = name, linemap = linemap }
  chunks[chunkname] = info
  self.stats.compiled = self.stats.compiled + 1
  return setmetatable({
    name = name,
    env = self,
    root = module.root,
    blocks = module.blocks,
    extends = ast.extends,
    extends_line = ast.extends_line,
    code = code,
    info = info,
  }, Template)
end

--- Loads, compiles and caches a template by name.
function Environment:get(name)
  local cached = self.cache[name]
  if cached then
    self.stats.cache_hits = self.stats.cache_hits + 1
    return cached
  end
  if not self.loader then
    error(errors.new("not_found", ("template '%s' not found (no loader configured)"):format(name)), 0)
  end
  local source, err = self.loader(name)
  if not source then
    local detail = err and (": " .. tostring(err)) or ""
    error(errors.new("not_found", ("template '%s' not found%s"):format(name, detail)), 0)
  end
  local template = self:from_string(source, name)
  self.cache[name] = template
  return template
end

--- Renders a template by name.
function Environment:render(name, data)
  local ok, template = xpcall(self.get, locate, self, name)
  if not ok then error(template, 0) end
  return template:render(data)
end

--- Forgets compiled templates (e.g. after the files changed).
function Environment:clear_cache()
  self.cache = {}
end

function Environment:add_filter(name, fn)
  self.filters[name] = fn
end

---------------------------------------------------------------------------
-- Loaders

--- Loads templates from files under `dir`. Names may contain subdirectories
--- ("partials/nav.html") but not "..".
function M.file_loader(dir)
  return function(name)
    if name:match("^[/\\]") or name:match("^%a:") then
      return nil, "absolute paths are not allowed"
    end
    for part in name:gmatch("[^/\\]+") do
      if part == ".." then return nil, "'..' is not allowed in template names" end
    end
    local path = dir .. "/" .. name
    local f, err = io.open(path, "rb")
    if not f then return nil, err end
    local source = f:read("a")
    f:close()
    return source
  end
end

--- Loads templates from a table { name = source }.
function M.dict_loader(templates)
  return function(name)
    return templates[name]
  end
end

---------------------------------------------------------------------------
-- Shortcuts

--- Renders a template string: tmpl.render("Hi {{ name }}", { name = "Ada" }).
function M.render(source, data, opts)
  local env = M.new(opts)
  local ok, template = xpcall(env.from_string, locate, env, source)
  if not ok then error(template, 0) end
  return template:render(data)
end

--- Returns the generated Lua code for a template string.
function M.compile_to_lua(source, name, opts)
  return M.new(opts):from_string(source, name).code
end

return M
