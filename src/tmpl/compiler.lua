-- Compiler: AST -> Lua source code.
--
-- Every template becomes one Lua chunk that returns its root function and one
-- function per block. Each generated line is mapped back to a template line
-- so that runtime errors can name the line in the template.

local errors = require("tmpl.errors")

local M = {}

-- Lua string literal on a single line (%q would continue newlines with "\").
local function quote(s)
  return (("%q"):format(s):gsub("\\\n", "\\n"))
end

local function number_literal(v)
  if math.type(v) == "integer" then
    return ("%d"):format(v)
  end
  local s = ("%.17g"):format(v)
  if not s:find("[%.eEn]") then s = s .. ".0" end
  return s
end

local Compiler = {}
Compiler.__index = Compiler

function Compiler:emit(code, line)
  local n = #self.lines + 1
  self.lines[n] = ("  "):rep(self.indent) .. code
  self.linemap[n] = line or self.current_line
end

function Compiler:error(node, fmt, ...)
  errors.syntax(self.name, node.line or self.current_line, fmt, ...)
end

---------------------------------------------------------------------------
-- Expressions

local function describe_callee(node)
  if node.type == "Name" then return node.name end
  if node.type == "Attr" and node.key.type == "Literal" then
    return describe_callee(node.object) .. "." .. tostring(node.key.value)
  end
  return "expression"
end

local ARITH = { ["+"] = true, ["-"] = true, ["*"] = true, ["/"] = true, ["%"] = true }
local ORDER = { ["<"] = true, [">"] = true, ["<="] = true, [">="] = true }
-- tests that must not fail on undefined names in strict mode
local LENIENT_TESTS = { defined = true, undefined = true, none = true, ["nil"] = true }
-- {{ missing | default("x") }} works in strict mode too
local LENIENT_FILTERS = { default = true, d = true }

function Compiler:expr(node)
  local t = node.type
  if t == "Literal" then
    local v = node.value
    if v == nil then return "nil" end
    if type(v) == "boolean" then return tostring(v) end
    if type(v) == "number" then return number_literal(v) end
    return quote(v)
  elseif t == "Name" then
    return ("_get(ctx, %s)"):format(quote(node.name))
  elseif t == "Attr" then
    return ("_attr(%s, %s)"):format(self:expr(node.object), self:expr(node.key))
  elseif t == "Call" then
    if node.callee.type == "Name" and node.callee.name == "super" then
      if not self.block then
        self:error(node, "super() can only be used inside a block")
      end
      if #node.args > 0 then
        self:error(node, "super() takes no arguments")
      end
      return ("_super(_chain, %s, _depth, ctx)"):format(quote(self.block))
    end
    local args = { self:expr(node.callee), quote(describe_callee(node.callee)) }
    for _, a in ipairs(node.args) do args[#args + 1] = self:expr(a) end
    return ("_call(%s)"):format(table.concat(args, ", "))
  elseif t == "Filter" then
    if self.filters[node.name] == nil then
      self:error(node, "unknown filter '%s'", node.name)
    end
    local value
    if LENIENT_FILTERS[node.name] and node.value.type == "Name" then
      value = ("ctx[%s]"):format(quote(node.value.name))
    else
      value = self:expr(node.value)
    end
    local args = { value }
    for _, a in ipairs(node.args) do args[#args + 1] = self:expr(a) end
    return ("_F[%s](%s)"):format(quote(node.name), table.concat(args, ", "))
  elseif t == "Test" then
    if self.tests[node.name] == nil then
      self:error(node, "unknown test '%s'", node.name)
    end
    local value
    if LENIENT_TESTS[node.name] and node.value.type == "Name" then
      value = ("ctx[%s]"):format(quote(node.value.name))
    else
      value = self:expr(node.value)
    end
    local args = { value }
    for _, a in ipairs(node.args) do args[#args + 1] = self:expr(a) end
    return ("_T[%s](%s)"):format(quote(node.name), table.concat(args, ", "))
  elseif t == "Unary" then
    return ("_neg(%s)"):format(self:expr(node.operand))
  elseif t == "Binary" then
    local a, b, op = self:expr(node.left), self:expr(node.right), node.op
    if ARITH[op] then
      return ("_arith[%s](%s, %s)"):format(quote(op), a, b)
    elseif op == "~" then
      return ("_concat(%s, %s)"):format(a, b)
    elseif op == "==" then
      return ("(%s == %s)"):format(a, b)
    elseif op == "!=" then
      return ("(%s ~= %s)"):format(a, b)
    elseif ORDER[op] then
      return ("_cmp(%s, %s, %s)"):format(quote(op), a, b)
    end
    self:error(node, "unknown operator '%s'", op)
  elseif t == "And" then
    -- Jinja semantics: returns the first falsy operand or the last one,
    -- and the right side is evaluated only when needed
    return ("(function() local _v = %s; if not _truthy(_v) then return _v end; return %s end)()")
      :format(self:expr(node.left), self:expr(node.right))
  elseif t == "Or" then
    return ("(function() local _v = %s; if _truthy(_v) then return _v end; return %s end)()")
      :format(self:expr(node.left), self:expr(node.right))
  elseif t == "Not" then
    return ("(not _truthy(%s))"):format(self:expr(node.operand))
  elseif t == "In" then
    return ("_in(%s, %s)"):format(self:expr(node.container), self:expr(node.item))
  elseif t == "List" then
    local items = {}
    for i, e in ipairs(node.items) do items[i] = self:expr(e) end
    return "{" .. table.concat(items, ", ") .. "}"
  elseif t == "Dict" then
    local items = {}
    for i, p in ipairs(node.pairs) do
      items[i] = ("[%s] = %s"):format(self:expr(p.key), self:expr(p.value))
    end
    return "{" .. table.concat(items, ", ") .. "}"
  end
  self:error(node, "cannot compile expression of type %s", tostring(t))
end

---------------------------------------------------------------------------
-- Statements

function Compiler:body(nodes)
  for _, node in ipairs(nodes) do
    self:stmt(node)
  end
end

function Compiler:stmt(node)
  self.current_line = node.line
  local t = node.type
  if t == "Text" then
    self:emit(("_out[#_out + 1] = %s"):format(quote(node.value)))
  elseif t == "Output" then
    local fn = self.autoescape and "_esc" or "_str"
    self:emit(("_out[#_out + 1] = %s(%s)"):format(fn, self:expr(node.expr)))
  elseif t == "If" then
    for i, branch in ipairs(node.branches) do
      self.current_line = branch.cond.line or node.line
      local kw = i == 1 and "if" or "elseif"
      self:emit(("%s _truthy(%s) then"):format(kw, self:expr(branch.cond)))
      self.indent = self.indent + 1
      self:body(branch.body)
      self.indent = self.indent - 1
    end
    if node.else_body then
      self:emit("else", node.line)
      self.indent = self.indent + 1
      self:body(node.else_body)
      self.indent = self.indent - 1
    end
    self:emit("end", node.line)
  elseif t == "For" then
    local line = node.line
    self:emit("do", line)
    self.indent = self.indent + 1
    self:emit(("local _l1, _l2, _n = _iter(%s, %d)"):format(self:expr(node.iter), #node.vars), line)
    self:emit("if _n == 0 then", line)
    self.indent = self.indent + 1
    if node.else_body then self:body(node.else_body) end
    self.indent = self.indent - 1
    self:emit("else", line)
    self.indent = self.indent + 1
    self:emit("local ctx = _scope(ctx)", line)
    self:emit("for _i = 1, _n do", line)
    self.indent = self.indent + 1
    self:emit(("ctx[%s] = _l1[_i]"):format(quote(node.vars[1])), line)
    if node.vars[2] then
      self:emit(("ctx[%s] = _l2[_i]"):format(quote(node.vars[2])), line)
    end
    self:emit("ctx.loop = _loop(_i, _n)", line)
    self:body(node.body)
    self.indent = self.indent - 1
    self:emit("end", line)
    self.indent = self.indent - 1
    self:emit("end", line)
    self.indent = self.indent - 1
    self:emit("end", line)
  elseif t == "Set" then
    self:emit(("ctx[%s] = %s"):format(quote(node.name), self:expr(node.expr)))
  elseif t == "Include" then
    self:emit(("_include(_env, %s, ctx, _out)"):format(self:expr(node.template)))
  elseif t == "Block" then
    self:emit(("_block(_chain, %s, ctx, _out)"):format(quote(node.name)))
  else
    self:error(node, "cannot compile statement of type %s", tostring(t))
  end
end

---------------------------------------------------------------------------

local PRELUDE = {
  "local _R, _F, _T, _env = ...",
  "local _esc, _str, _truthy, _attr, _call = _R.escape, _R.str, _R.truthy, _R.%s, _R.call",
  "local _get = _R.%s",
  "local _iter, _loop, _scope, _in, _concat = _R.iter, _R.loop_info, _R.scope, _R.contains, _R.concat",
  "local _arith, _neg, _cmp = _R.arith, _R.neg, _R.compare",
  "local _block, _super, _include = _R.block, _R.super, _R.include",
  "local _blocks = {}",
}

--- Compiles a parsed template. Returns the Lua source and a table mapping
--- generated line numbers to template line numbers.
--- opts: strict, autoescape, filters, tests
function M.compile(ast, name, opts)
  local c = setmetatable({
    name = name,
    lines = {},
    linemap = {},
    indent = 0,
    current_line = nil,
    autoescape = opts.autoescape,
    filters = opts.filters,
    tests = opts.tests,
    block = nil,
  }, Compiler)

  for i, template_line in ipairs(PRELUDE) do
    local code = template_line
    if i == 2 then
      code = code:format(opts.strict and "attr_strict" or "attr")
    elseif i == 3 then
      code = code:format(opts.strict and "get_strict" or "get")
    end
    c:emit(code, nil)
  end

  -- blocks, in a stable order
  local names = {}
  for block_name in pairs(ast.blocks) do names[#names + 1] = block_name end
  table.sort(names)
  for _, block_name in ipairs(names) do
    local node = ast.blocks[block_name]
    c.block = block_name
    c:emit(("_blocks[%s] = function(ctx, _out, _chain, _depth)"):format(quote(block_name)), node.line)
    c.indent = 1
    c:body(node.body)
    c.indent = 0
    c:emit("end", node.line)
  end
  c.block = nil

  c:emit("local function _root(ctx, _out, _chain)", 1)
  c.indent = 1
  if not ast.extends then
    -- in a child template everything outside blocks is ignored
    c:body(ast.body)
  end
  c.indent = 0
  c:emit("end", nil)
  c:emit("return { root = _root, blocks = _blocks }", nil)

  return table.concat(c.lines, "\n") .. "\n", c.linemap
end

return M
