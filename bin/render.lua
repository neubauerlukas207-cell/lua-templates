#!/usr/bin/env lua
-- Renders a template file with data from a Lua file.
--
--   lua bin/render.lua TEMPLATE [DATA.lua] [--strict] [--no-escape] [--lua]
--
-- DATA.lua must return a table. Templates referenced by include/extends are
-- looked up relative to the directory of TEMPLATE.

local script_dir = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
package.path = ("%s/../src/?.lua;%s/../src/?/init.lua;"):format(script_dir, script_dir) .. package.path

local tmpl = require("tmpl")

local USAGE = [[
usage: lua bin/render.lua TEMPLATE [DATA.lua] [options]

options:
  --strict      undefined variables are errors
  --no-escape   do not HTML-escape {{ }} output
  --lua         print the generated Lua code instead of rendering
  -h, --help    show this help
]]

local function fail(msg, code)
  io.stderr:write(msg, "\n")
  os.exit(code or 1)
end

local positional, opts = {}, { strict = false, autoescape = true, lua = false }
for _, a in ipairs(arg) do
  if a == "--strict" then
    opts.strict = true
  elseif a == "--no-escape" then
    opts.autoescape = false
  elseif a == "--lua" then
    opts.lua = true
  elseif a == "-h" or a == "--help" then
    io.write(USAGE)
    os.exit(0)
  elseif a:sub(1, 1) == "-" then
    fail("unknown option " .. a .. "\n\n" .. USAGE, 2)
  else
    positional[#positional + 1] = a
  end
end
if #positional < 1 or #positional > 2 then
  fail(USAGE, 2)
end

local template_path, data_path = positional[1], positional[2]
local dir, name = template_path:match("^(.*)[/\\]([^/\\]+)$")
if not dir then dir, name = ".", template_path end

-- data files run in a small sandbox: they describe data, they do not need io/os
local function load_data(path)
  local sandbox = {
    string = string, math = math, table = table, utf8 = utf8,
    os = { date = os.date, time = os.time },
    ipairs = ipairs, pairs = pairs, tostring = tostring, tonumber = tonumber,
    type = type, select = select, setmetatable = setmetatable,
  }
  local chunk, err = loadfile(path, "t", sandbox)
  if not chunk then fail("error: " .. err) end
  local ok, data = pcall(chunk)
  if not ok then fail("error: " .. tostring(data)) end
  if type(data) ~= "table" then
    fail(("error: %s must return a table, got %s"):format(path, type(data)))
  end
  return data
end

local data = data_path and load_data(data_path) or {}
local env = tmpl.new({
  loader = tmpl.file_loader(dir),
  strict = opts.strict,
  autoescape = opts.autoescape,
})

local ok, result = pcall(function()
  if opts.lua then
    return env:get(name).code
  end
  return env:render(name, data)
end)
if not ok then
  fail("error: " .. tostring(result))
end
io.write(result)
