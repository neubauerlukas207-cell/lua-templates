-- Parser: template tokens -> AST.
--
-- Statements:  Text, Output, If, For, Set, Include, Block (+ extends, which is
--              stored on the template, not in the body)
-- Expressions: Literal, Name, Attr, Index, Call, Filter, Test, Unary, Binary,
--              And, Or, Not, In, List, Dict

local lexer = require("tmpl.lexer")
local errors = require("tmpl.errors")

local M = {}

---------------------------------------------------------------------------
-- Token stream over the tokens of one tag

local Stream = {}
Stream.__index = Stream

local function new_stream(tokens, name)
  return setmetatable({ tokens = tokens, pos = 1, name = name }, Stream)
end

function Stream:peek(offset)
  return self.tokens[self.pos + (offset or 0)] or self.tokens[#self.tokens]
end

function Stream:next()
  local t = self:peek()
  if self.pos < #self.tokens then self.pos = self.pos + 1 end
  return t
end

function Stream:error(tok, fmt, ...)
  errors.syntax(self.name, tok.line, fmt, ...)
end

local function describe(tok)
  if tok.type == "eof" then return "end of tag" end
  if tok.type == "string" then return ("string %q"):format(tok.value) end
  return ("'%s'"):format(tostring(tok.value))
end

--- Is the next token the given operator or keyword?
function Stream:check(value, offset)
  local t = self:peek(offset)
  return (t.type == "op" or t.type == "name") and t.value == value
end

function Stream:accept(value)
  if self:check(value) then return self:next() end
  return nil
end

function Stream:expect(value)
  local t = self:next()
  if (t.type ~= "op" and t.type ~= "name") or t.value ~= value then
    self:error(t, "expected '%s', got %s", value, describe(t))
  end
  return t
end

function Stream:expect_name(what)
  local t = self:next()
  if t.type ~= "name" then
    self:error(t, "expected %s, got %s", what or "a name", describe(t))
  end
  return t.value
end

local RESERVED = {
  ["and"] = true, ["or"] = true, ["not"] = true, ["in"] = true, ["is"] = true,
  ["true"] = true, ["false"] = true, ["nil"] = true, ["none"] = true,
}

--- A name that will be assigned to (loop or set variable).
function Stream:expect_var(what)
  local t = self:peek()
  if t.type == "name" and RESERVED[t.value] then
    self:error(t, "expected %s, got %s", what, describe(t))
  end
  return self:expect_name(what)
end

function Stream:expect_end()
  local t = self:peek()
  if t.type ~= "eof" then
    self:error(t, "unexpected %s", describe(t))
  end
end

---------------------------------------------------------------------------
-- Expressions (lowest to highest precedence):
--   or < and < not < comparisons, in, is < ~ < + - < * / % < unary - < postfix

local KEYWORD_LITERALS = { ["true"] = true, ["false"] = false }
local COMPARE = { ["=="] = true, ["!="] = true, ["<"] = true, [">"] = true, ["<="] = true, [">="] = true }

local parse_expression

local function parse_args(s, closer)
  local args = {}
  if not s:accept(closer) then
    repeat
      args[#args + 1] = parse_expression(s)
    until not s:accept(",")
    s:expect(closer)
  end
  return args
end

local function parse_primary(s)
  local t = s:next()
  if t.type == "number" or t.type == "string" then
    return { type = "Literal", value = t.value, line = t.line }
  elseif t.type == "name" then
    if KEYWORD_LITERALS[t.value] ~= nil then
      return { type = "Literal", value = KEYWORD_LITERALS[t.value], line = t.line }
    elseif t.value == "nil" or t.value == "none" then
      return { type = "Literal", value = nil, line = t.line }
    end
    return { type = "Name", name = t.value, line = t.line }
  elseif t.type == "op" and t.value == "(" then
    local e = parse_expression(s)
    s:expect(")")
    return e
  elseif t.type == "op" and t.value == "[" then
    return { type = "List", items = parse_args(s, "]"), line = t.line }
  elseif t.type == "op" and t.value == "{" then
    local pairs_ = {}
    if not s:accept("}") then
      repeat
        local key = s:peek()
        local k
        if key.type == "name" and s:check(":", 1) then
          s:next()
          k = { type = "Literal", value = key.value, line = key.line } -- {a: 1} means {"a": 1}
        else
          k = parse_expression(s)
        end
        s:expect(":")
        pairs_[#pairs_ + 1] = { key = k, value = parse_expression(s) }
      until not s:accept(",")
      s:expect("}")
    end
    return { type = "Dict", pairs = pairs_, line = t.line }
  end
  s:error(t, "unexpected %s in expression", describe(t))
end

local function parse_postfix(s)
  local e = parse_primary(s)
  while true do
    local t = s:peek()
    if s:accept(".") then
      local key = s:next()
      if key.type ~= "name" and key.type ~= "number" then
        s:error(key, "expected an attribute name after '.', got %s", describe(key))
      end
      e = { type = "Attr", object = e, key = { type = "Literal", value = key.value }, line = t.line }
    elseif s:accept("[") then
      local key = parse_expression(s)
      s:expect("]")
      e = { type = "Attr", object = e, key = key, line = t.line }
    elseif s:accept("(") then
      e = { type = "Call", callee = e, args = parse_args(s, ")"), line = t.line }
    elseif s:accept("|") then
      local name = s:expect_name("a filter name")
      local args = {}
      if s:accept("(") then args = parse_args(s, ")") end
      e = { type = "Filter", name = name, value = e, args = args, line = t.line }
    else
      return e
    end
  end
end

local function parse_unary(s)
  local t = s:peek()
  if s:accept("-") then
    return { type = "Unary", op = "-", operand = parse_unary(s), line = t.line }
  end
  return parse_postfix(s)
end

local function binary_level(next_level, ops)
  return function(s)
    local left = next_level(s)
    while true do
      local t = s:peek()
      if t.type == "op" and ops[t.value] then
        s:next()
        left = { type = "Binary", op = t.value, left = left, right = next_level(s), line = t.line }
      else
        return left
      end
    end
  end
end

local parse_mul = binary_level(parse_unary, { ["*"] = true, ["/"] = true, ["%"] = true })
local parse_add = binary_level(parse_mul, { ["+"] = true, ["-"] = true })
local parse_concat = binary_level(parse_add, { ["~"] = true })

local function parse_compare(s)
  local left = parse_concat(s)
  while true do
    local t = s:peek()
    if t.type == "op" and COMPARE[t.value] then
      s:next()
      left = { type = "Binary", op = t.value, left = left, right = parse_concat(s), line = t.line }
    elseif s:check("in") then
      s:next()
      left = { type = "In", item = left, container = parse_concat(s), line = t.line }
    elseif s:check("not") and s:check("in", 1) then
      s:next()
      s:next()
      local node = { type = "In", item = left, container = parse_concat(s), line = t.line }
      left = { type = "Not", operand = node, line = t.line }
    elseif s:check("is") then
      s:next()
      local negated = s:accept("not") ~= nil
      local test = s:expect_name("a test name")
      local args = {}
      if s:accept("(") then args = parse_args(s, ")") end
      left = { type = "Test", name = test, value = left, args = args, line = t.line }
      if negated then left = { type = "Not", operand = left, line = t.line } end
    else
      return left
    end
  end
end

local function parse_not(s)
  local t = s:peek()
  if s:accept("not") then
    return { type = "Not", operand = parse_not(s), line = t.line }
  end
  return parse_compare(s)
end

local function parse_and(s)
  local left = parse_not(s)
  while s:check("and") do
    local t = s:next()
    left = { type = "And", left = left, right = parse_not(s), line = t.line }
  end
  return left
end

local function parse_or(s)
  local left = parse_and(s)
  while s:check("or") do
    local t = s:next()
    left = { type = "Or", left = left, right = parse_and(s), line = t.line }
  end
  return left
end

parse_expression = parse_or

---------------------------------------------------------------------------
-- Statements

local Parser = {}
Parser.__index = Parser

function Parser:next_token()
  local t = self.tokens[self.pos]
  self.pos = self.pos + 1
  return t
end

function Parser:stream(tok)
  return new_stream(lexer.tokenize_expr(tok.value, self.name, tok.line), self.name)
end

local function list_names(names)
  local quoted = {}
  for i, n in ipairs(names) do quoted[i] = "'" .. n .. "'" end
  return table.concat(quoted, " or ")
end

local END_TAGS = { endif = true, endfor = true, endblock = true, elif = true, ["else"] = true, endraw = true }

--- Parses nodes until one of the `enders` tags. Returns the nodes, the name of
--- the ender and the stream positioned after it.
function Parser:parse_body(enders, opener)
  if opener then self.depth = self.depth + 1 end
  local nodes, ender, s, tok = self:parse_nodes(enders, opener)
  if opener then self.depth = self.depth - 1 end
  return nodes, ender, s, tok
end

function Parser:parse_nodes(enders, opener)
  local nodes = {}
  while true do
    local tok = self:next_token()
    if not tok then
      if opener then
        errors.syntax(self.name, opener.line, "'%s' is never closed (expected %s)", opener.tag, list_names(enders))
      end
      return nodes
    end

    if tok.type == "text" then
      if tok.value ~= "" then
        nodes[#nodes + 1] = { type = "Text", value = tok.value, line = tok.line }
        if tok.value:find("%S") then self.has_content = true end
      end
    elseif tok.type == "var" then
      local s = self:stream(tok)
      if s:peek().type == "eof" then
        errors.syntax(self.name, tok.line, "empty expression in {{ }}")
      end
      local expr = parse_expression(s)
      s:expect_end()
      nodes[#nodes + 1] = { type = "Output", expr = expr, line = tok.line }
      self.has_content = true
    elseif tok.type == "block" then
      local s = self:stream(tok)
      local kw = s:peek()
      if kw.type ~= "name" then
        errors.syntax(self.name, tok.line, "expected a tag name, got %s", describe(kw))
      end
      for _, e in ipairs(enders) do
        if e == kw.value then
          s:next()
          return nodes, e, s, tok
        end
      end
      local handler = Parser["tag_" .. kw.value]
      if not handler then
        if END_TAGS[kw.value] then
          if opener then
            errors.syntax(self.name, tok.line, "unexpected '%s', expected %s (to close '%s' on line %d)",
              kw.value, list_names(enders), opener.tag, opener.line)
          end
          errors.syntax(self.name, tok.line, "unexpected '%s'", kw.value)
        end
        errors.syntax(self.name, tok.line, "unknown tag '%s'", kw.value)
      end
      s:next()
      local node = handler(self, s, tok)
      if node then
        nodes[#nodes + 1] = node
        self.has_content = true
      end
    end
  end
end

function Parser:tag_if(s, tok)
  local node = { type = "If", branches = {}, line = tok.line }
  local opener = { tag = "if", line = tok.line }
  local cond = parse_expression(s)
  s:expect_end()
  while true do
    local body, ender, es = self:parse_body({ "elif", "else", "endif" }, opener)
    node.branches[#node.branches + 1] = { cond = cond, body = body }
    if ender == "elif" then
      cond = parse_expression(es)
      es:expect_end()
    elseif ender == "else" then
      es:expect_end()
      local else_body, _, ees = self:parse_body({ "endif" }, opener)
      ees:expect_end()
      node.else_body = else_body
      return node
    else
      es:expect_end()
      return node
    end
  end
end

function Parser:tag_for(s, tok)
  local vars = { s:expect_var("a loop variable") }
  if s:accept(",") then
    vars[2] = s:expect_var("a second loop variable")
  end
  s:expect("in")
  local iter = parse_expression(s)
  s:expect_end()
  local opener = { tag = "for", line = tok.line }
  local body, ender, es = self:parse_body({ "else", "endfor" }, opener)
  es:expect_end()
  local node = { type = "For", vars = vars, iter = iter, body = body, line = tok.line }
  if ender == "else" then
    local else_body, _, ees = self:parse_body({ "endfor" }, opener)
    ees:expect_end()
    node.else_body = else_body
  end
  return node
end

function Parser.tag_set(_, s, tok)
  local name = s:expect_var("a variable name")
  s:expect("=")
  local expr = parse_expression(s)
  s:expect_end()
  return { type = "Set", name = name, expr = expr, line = tok.line }
end

function Parser.tag_include(_, s, tok)
  local expr = parse_expression(s)
  s:expect_end()
  return { type = "Include", template = expr, line = tok.line }
end

function Parser:tag_extends(s, tok)
  local t = s:next()
  if t.type ~= "string" then
    errors.syntax(self.name, tok.line, "'extends' expects a template name in quotes")
  end
  s:expect_end()
  if self.extends then
    errors.syntax(self.name, tok.line, "'extends' may appear only once")
  end
  if self.has_content or self.depth > 0 then
    errors.syntax(self.name, tok.line, "'extends' must be the first tag in the template")
  end
  self.extends = t.value
  self.extends_line = tok.line
  return nil
end

function Parser:tag_block(s, tok)
  local name = s:expect_name("a block name")
  s:expect_end()
  if self.blocks[name] then
    errors.syntax(self.name, tok.line, "block '%s' is defined twice (first on line %d)", name, self.blocks[name].line)
  end
  local node = { type = "Block", name = name, line = tok.line }
  self.blocks[name] = node
  local body, _, es = self:parse_body({ "endblock" }, { tag = "block " .. name, line = tok.line })
  local closing = es:peek()
  if closing.type == "name" then
    if closing.value ~= name then
      errors.syntax(self.name, closing.line, "'endblock %s' closes block '%s'", closing.value, name)
    end
    es:next()
  end
  es:expect_end()
  node.body = body
  return node
end

--- Parses a whole template. Returns
--- { body = nodes, blocks = { name = Block }, extends = name|nil, extends_line = n }
function M.parse(src, name)
  local p = setmetatable({
    tokens = lexer.tokenize(src, name),
    pos = 1,
    name = name,
    blocks = {},
    depth = 0,
    has_content = false,
  }, Parser)
  local body = p:parse_body({}, nil)
  return { body = body, blocks = p.blocks, extends = p.extends, extends_line = p.extends_line }
end

--- Parses a standalone expression (used by tests and tools).
function M.parse_expression(src, name)
  local s = new_stream(lexer.tokenize_expr(src, name or "<expr>", 1), name or "<expr>")
  local e = parse_expression(s)
  s:expect_end()
  return e
end

return M
