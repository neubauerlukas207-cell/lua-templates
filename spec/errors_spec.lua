local tmpl = require("tmpl")

-- Runs fn, expects it to fail and returns the error object.
local function failure(fn, ...)
  local ok, err = pcall(fn, ...)
  assert.is_false(ok, "expected an error")
  return err
end

local function render_error(src, data, opts)
  return failure(tmpl.render, src, data, opts)
end

describe("syntax errors", function()
  local cases = {
    { "line 1\nline 2 {{ user.name\nline 3", 2, "unclosed '{{' (missing '}}')" },
    { "a\n{% if x %}\nb\n", 2, "'if' is never closed (expected 'elif' or 'else' or 'endif')" },
    { "{% for x in xs %}\n{% endif %}", 2, "unexpected 'endif', expected 'else' or 'endfor' (to close 'for' on line 1)" },
    { "ok\n\n{% endfor %}", 3, "unexpected 'endfor'" },
    { "{% frobnicate %}", 1, "unknown tag 'frobnicate'" },
    { "\n\n{{ name | uper }}", 3, "unknown filter 'uper'" },
    { "{% if x is weird %}{% endif %}", 1, "unknown test 'weird'" },
    { "{{ 1 + }}", 1, "unexpected end of tag in expression" },
    { "{{ a b }}", 1, "unexpected 'b'" },
    { "{{ }}", 1, "empty expression in {{ }}" },
    { "{{ 'abc }}", 1, "unclosed '{{'" },
    { "{% for in xs %}{% endfor %}", 1, "expected a loop variable, got 'in'" },
    { "{% for x of xs %}{% endfor %}", 1, "expected 'in', got 'of'" },
    { "{% set = 1 %}", 1, "expected a variable name, got '='" },
    { "x\n{% extends 'base' %}", 2, "'extends' must be the first tag in the template" },
    { "{% extends base %}", 1, "'extends' expects a template name in quotes" },
    { "{% block a %}{% endblock %}\n{% block a %}{% endblock %}", 2, "block 'a' is defined twice (first on line 1)" },
    { "{% block a %}\n{% endblock b %}", 2, "'endblock b' closes block 'a'" },
    { "{{ super() }}", 1, "super() can only be used inside a block" },
    { "{% raw %}\n{{ x }}", 1, "'raw' is never closed" },
    { "{{ x @ y }}", 1, "unexpected character '@'" },
    { "{# never closed", 1, "unclosed '{#'" },
  }
  for _, c in ipairs(cases) do
    local src, line, message = c[1], c[2], c[3]
    it(("reports %q on line %d"):format(message, line), function()
      local err = render_error(src)
      assert.is_true(tmpl.TemplateError.is_error(err))
      assert.are.equal("syntax", err.kind)
      assert.are.equal(line, err.line)
      assert.are.equal("<string>", err.name)
      assert.matches(message, err.message, 1, true)
    end)
  end

  it("formats errors as name:line: message", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({ ["page.html"] = "\n\n{% endif %}" }) })
    local err = failure(env.render, env, "page.html")
    assert.are.equal("page.html:3: unexpected 'endif'", tostring(err))
  end)

  it("counts lines inside multi-line tags", function()
    local err = render_error("{{\n  a +\n  }}")
    assert.are.equal(3, err.line)
  end)
end)

describe("runtime errors", function()
  it("point at the template line", function()
    local err = render_error("line 1\n{{ 'ok' }}\n{{ n + 1 }}\n{{ fine }}", { n = "abc" })
    assert.are.equal("runtime", err.kind)
    assert.are.equal(3, err.line)
    assert.matches("cannot use string \"abc\" in arithmetic", err.message, 1, true)
  end)

  it("report errors inside loops and conditions", function()
    local src = "{% for x in xs %}\n  {% if x > 1 %}\n    {{ x.name.first }}\n  {% endif %}\n{% endfor %}"
    local err = render_error(src, { xs = { 1, "two" } })
    assert.are.equal(2, err.line)
    assert.matches("cannot compare string with number", err.message, 1, true)
  end)

  it("report calls of non-functions", function()
    local err = render_error("\n{{ user.save() }}", { user = {} })
    assert.are.equal(2, err.line)
    assert.matches("'user.save' is not a function (got nil)", err.message, 1, true)
  end)

  it("report errors raised by filters", function()
    local err = render_error("{{ 5 | join }}")
    assert.matches("filter 'join' expects a list, got number", err.message, 1, true)
    err = render_error("{{ n | batch(0) }}", { n = { 1 } })
    assert.matches("filter 'batch' expects a positive size", err.message, 1, true)
  end)

  it("report errors from custom filters and functions without Lua file noise", function()
    local err = render_error("\n\n{{ x | boom }}", { x = 1 }, { filters = { boom = function() error("kaput") end } })
    assert.are.equal(3, err.line)
    assert.are.equal("kaput", err.message)
  end)

  it("report looping over a number", function()
    local err = render_error("{% for x in 5 %}{% endfor %}")
    assert.matches("cannot loop over a number", err.message, 1, true)
  end)

  it("name the included template and its line", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({
      ["page"] = "header\n{% include 'part' %}",
      ["part"] = "a\nb\n{{ 1 + nothing }}",
    }) })
    local err = failure(env.render, env, "page")
    assert.are.equal("part", err.name)
    assert.are.equal(3, err.line)
  end)

  it("report a missing include at the include tag", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({ ["page"] = "x\n\n{% include 'nav' %}" }) })
    local err = failure(env.render, env, "page")
    assert.are.equal("page:3: template 'nav' not found", tostring(err))
  end)

  it("report a missing parent at the extends tag", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({ ["child"] = "\n{% extends 'nope' %}" }) })
    local err = failure(env.render, env, "child")
    assert.are.equal("child:2: template 'nope' not found", tostring(err))
  end)

  it("report syntax errors in a parent template with the parent's name", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({
      ["child"] = "{% extends 'base' %}",
      ["base"] = "ok\n{% if %}",
    }) })
    local err = failure(env.render, env, "child")
    assert.are.equal("base", err.name)
    assert.are.equal(2, err.line)
  end)

  it("detect circular extends", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({
      a = "{% extends 'b' %}",
      b = "{% extends 'a' %}",
    }) })
    local err = failure(env.render, env, "a")
    assert.matches("circular extends", tostring(err), 1, true)
  end)

  it("report a missing top-level template", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({}) })
    local err = failure(env.render, env, "nope.html")
    assert.are.equal("not_found", err.kind)
    assert.are.equal("template 'nope.html' not found", tostring(err))
  end)
end)

describe("strict mode", function()
  local strict = { strict = true }

  it("rejects undefined variables with their name", function()
    local err = render_error("ok\n{{ usr.name }}", { user = {} }, strict)
    assert.are.equal("<string>:2: undefined variable 'usr'", tostring(err))
  end)

  it("rejects undefined attributes", function()
    local err = render_error("{{ user.nmae }}", { user = { name = "x" } }, strict)
    assert.matches("undefined attribute 'nmae'", err.message, 1, true)
  end)

  it("still allows checking with 'is defined'", function()
    local src = "{% if user is defined %}{{ user.name }}{% else %}anon{% endif %}"
    assert.are.equal("anon", tmpl.render(src, {}, strict))
    assert.are.equal("Ada", tmpl.render(src, { user = { name = "Ada" } }, strict))
  end)

  it("lets the default filter handle undefined variables", function()
    assert.are.equal("anon", tmpl.render("{{ user | default('anon') }}", {}, strict))
  end)

  it("renders defined values normally, including false", function()
    assert.are.equal("false 0", tmpl.render("{{ f }} {{ z }}", { f = false, z = 0 }, strict))
  end)
end)
