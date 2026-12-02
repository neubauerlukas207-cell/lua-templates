-- Lexer: splits a template into text and tag tokens, and tag contents into
-- expression tokens. Every token remembers its line for error messages.

local errors = require("tmpl.errors")

local M = {}

local function count_newlines(s)
  local _, n = s:gsub("\n", "")
  return n
end

local CLOSERS = { ["{"] = "}}", ["%"] = "%}", ["#"] = "#}" }
local KINDS = { ["{"] = "var", ["%"] = "block", ["#"] = "comment" }

-- Finds the closing delimiter of a tag, skipping over quoted strings, so that
-- {{ "}}" }} works. Returns the index of the delimiter or nil.
local function find_close(src, pos, close)
  local quote
  local i, len = pos, #src
  while i <= len do
    local c = src:sub(i, i)
    if quote then
      if c == "\\" then
        i = i + 1
      elseif c == quote then
        quote = nil
      end
    elseif c == "'" or c == '"' then
      quote = c
    elseif src:sub(i, i + 1) == close then
      return i
    end
    i = i + 1
  end
  return nil
end

--- Splits the source into tokens:
--   { type = "text", value = "...", line = n }
--   { type = "var" | "block" | "comment", value = "inner text", line = n,
--     lstrip = bool, rstrip = bool }
function M.tokenize(src, name)
  local tokens = {}
  local pos, line, len = 1, 1, #src

  local function push_text(text, at_line)
    if text ~= "" then
      tokens[#tokens + 1] = { type = "text", value = text, line = at_line }
    end
  end

  while pos <= len do
    local s = src:find("{[{%%#]", pos)
    if not s then
      push_text(src:sub(pos), line)
      break
    end
    local before = src:sub(pos, s - 1)
    push_text(before, line)
    line = line + count_newlines(before)

    local opener = src:sub(s + 1, s + 1)
    local kind, close = KINDS[opener], CLOSERS[opener]
    local p = s + 2
    local lstrip = src:sub(p, p) == "-"
    if lstrip then p = p + 1 end

    local e
    if kind == "comment" then
      e = src:find("#}", p, true)
    else
      e = find_close(src, p, close)
    end
    if not e then
      errors.syntax(name, line, "unclosed '%s' (missing '%s')", src:sub(s, s + 1), close)
    end

    local content = src:sub(p, e - 1)
    local rstrip = content:sub(-1) == "-"
    if rstrip then content = content:sub(1, -2) end
    local token = { type = kind, value = content, line = line, lstrip = lstrip, rstrip = rstrip }
    pos = e + 2

    -- {% raw %} ... {% endraw %}: everything in between is text
    if kind == "block" and content:match("^%s*raw%s*$") then
      local rs, re = src:find("{%%%-?%s*endraw%s*%-?%%}", pos)
      if not rs then
        errors.syntax(name, line, "'raw' is never closed (expected 'endraw')")
      end
      local raw = src:sub(pos, rs - 1)
      line = line + count_newlines(src:sub(s, rs - 1))
      token.type = "comment" -- the raw tag itself produces no output
      tokens[#tokens + 1] = token
      tokens[#tokens + 1] = { type = "text", value = raw, line = token.line, raw = true }
      tokens[#tokens + 1] = { type = "comment", value = "", line = line }
      line = line + count_newlines(src:sub(rs, re))
      pos = re + 1
    else
      tokens[#tokens + 1] = token
      line = line + count_newlines(src:sub(s, e + 1))
    end
  end

  M.apply_whitespace_control(tokens)
  return tokens
end

local function is_tag(t)
  return t and t.type ~= "text"
end

-- A tag is standalone when it is the only thing on its line apart from spaces.
local function is_standalone(tokens, i)
  local prev, nxt = tokens[i - 1], tokens[i + 1]
  if is_tag(prev) or is_tag(nxt) or (prev and prev.raw) or (nxt and nxt.raw) then
    return false
  end
  local prev_ok = prev == nil or prev.value:match("\n[ \t]*$") ~= nil
    or (i == 2 and prev.value:match("^[ \t]*$") ~= nil)
  local next_ok = nxt == nil or nxt.value:match("^[ \t]*\r?\n") ~= nil
    or (i == #tokens - 1 and nxt.value:match("^[ \t]*$") ~= nil)
  return prev_ok and next_ok
end

--- Whitespace handling:
--   * {%- / -%} (and the same for {{ }} and {# #}) strip all whitespace
--     before / after the tag;
--   * a block or comment tag that stands alone on its line removes the whole
--     line (like Mustache "standalone" tags), so control flow does not leave
--     empty lines in the output.
function M.apply_whitespace_control(tokens)
  for i, t in ipairs(tokens) do
    if is_tag(t) then
      local prev, nxt = tokens[i - 1], tokens[i + 1]
      if t.lstrip and prev and prev.type == "text" and not prev.raw then
        prev.value = prev.value:gsub("%s+$", "")
      end
      if t.rstrip and nxt and nxt.type == "text" and not nxt.raw then
        nxt.value = nxt.value:gsub("^%s+", "")
      end
    end
  end

  -- decide on the original text first, then strip: one text token can sit
  -- between two standalone tags and both decisions must see its newlines
  local standalone = {}
  for i, t in ipairs(tokens) do
    if (t.type == "block" or t.type == "comment") and is_standalone(tokens, i) then
      standalone[#standalone + 1] = i
    end
  end
  for _, i in ipairs(standalone) do
    local prev, nxt = tokens[i - 1], tokens[i + 1]
    if prev then prev.value = prev.value:gsub("[ \t]*$", "") end
    if nxt then nxt.value = nxt.value:gsub("^[ \t]*\r?\n?", "", 1) end
  end
end

---------------------------------------------------------------------------
-- Expression tokens

local TWO_CHAR = { ["=="] = true, ["!="] = true, ["<="] = true, [">="] = true }
local ONE_CHAR = "[%<%>%+%-%*/%%~%(%)%[%]{}%.,|:=]"

local ESCAPES = { n = "\n", t = "\t", r = "\r", ["\\"] = "\\", ["'"] = "'", ['"'] = '"' }

--- Tokenizes the inside of a tag. Token types: name, number, string, op, eof.
function M.tokenize_expr(src, name, line)
  local out = {}
  local pos, len = 1, #src
  while true do
    local ws = src:match("^%s+", pos)
    if ws then
      line = line + count_newlines(ws)
      pos = pos + #ws
    end
    if pos > len then break end
    local c = src:sub(pos, pos)

    local num = src:match("^%d+%.%d+", pos) or src:match("^%d+", pos)
    local ident = src:match("^[%a_][%w_]*", pos)
    if num then
      out[#out + 1] = { type = "number", value = math.tointeger(tonumber(num)) or tonumber(num), line = line }
      pos = pos + #num
    elseif ident then
      out[#out + 1] = { type = "name", value = ident, line = line }
      pos = pos + #ident
    elseif c == "'" or c == '"' then
      local buf, i = {}, pos + 1
      while true do
        if i > len then
          errors.syntax(name, line, "unterminated string")
        end
        local ch = src:sub(i, i)
        if ch == "\\" then
          local esc = src:sub(i + 1, i + 1)
          buf[#buf + 1] = ESCAPES[esc] or esc
          i = i + 2
        elseif ch == c then
          break
        else
          if ch == "\n" then line = line + 1 end
          buf[#buf + 1] = ch
          i = i + 1
        end
      end
      out[#out + 1] = { type = "string", value = table.concat(buf), line = line }
      pos = i + 1
    elseif TWO_CHAR[src:sub(pos, pos + 1)] then
      out[#out + 1] = { type = "op", value = src:sub(pos, pos + 1), line = line }
      pos = pos + 2
    elseif c:match(ONE_CHAR) then
      out[#out + 1] = { type = "op", value = c, line = line }
      pos = pos + 1
    else
      errors.syntax(name, line, "unexpected character '%s'", c)
    end
  end
  out[#out + 1] = { type = "eof", value = "end of tag", line = line }
  return out
end

return M
