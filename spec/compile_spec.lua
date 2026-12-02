local tmpl = require("tmpl")

describe("compilation and caching", function()
  local function counting_loader(templates)
    local calls = {}
    local loader = function(name)
      calls[name] = (calls[name] or 0) + 1
      return templates[name]
    end
    return loader, calls
  end

  it("compiles a template to Lua code with a root function", function()
    local code = tmpl.compile_to_lua("Hi {{ name }}!")
    assert.matches("local function _root(ctx, _out, _chain)", code, 1, true)
    assert.matches('_out[#_out + 1] = _esc(_get(ctx, "name"))', code, 1, true)
    assert.is_function(load(code, "=generated", "t", {}))
  end)

  it("compiles each block into its own function", function()
    local code = tmpl.compile_to_lua("{% block a %}{% block b %}{% endblock %}{% endblock %}")
    assert.matches('_blocks["a"] = function', code, 1, true)
    assert.matches('_blocks["b"] = function', code, 1, true)
  end)

  it("loads and compiles a template only once", function()
    local loader, calls = counting_loader({
      page = "{% include 'part' %}{% include 'part' %}",
      part = "{{ x }}",
    })
    local env = tmpl.new({ loader = loader })
    for i = 1, 5 do
      assert.are.equal(i .. i, env:render("page", { x = i }))
    end
    assert.are.equal(1, calls.page)
    assert.are.equal(1, calls.part)
    assert.are.equal(2, env.stats.compiled)
    assert.is_true(env.stats.cache_hits >= 9)
  end)

  it("returns the same compiled object from the cache", function()
    local env = tmpl.new({ loader = tmpl.dict_loader({ t = "x" }) })
    assert.are.equal(env:get("t"), env:get("t"))
  end)

  it("recompiles after clear_cache", function()
    local templates = { t = "v1" }
    local env = tmpl.new({ loader = tmpl.dict_loader(templates) })
    assert.are.equal("v1", env:render("t"))
    templates.t = "v2"
    assert.are.equal("v1", env:render("t"))
    env:clear_cache()
    assert.are.equal("v2", env:render("t"))
  end)

  it("does not cache failed compilations", function()
    local templates = { t = "{% if %}" }
    local env = tmpl.new({ loader = tmpl.dict_loader(templates) })
    assert.has_error(function() env:render("t") end)
    templates.t = "fixed"
    assert.are.equal("fixed", env:render("t"))
  end)

  it("renders a compiled template many times with different data", function()
    local env = tmpl.new()
    local t = env:from_string("{% for x in xs %}{{ x }}{% endfor %}")
    assert.are.equal("123", t:render({ xs = { 1, 2, 3 } }))
    assert.are.equal("", t:render({ xs = {} }))
    assert.are.equal("ab", t:render({ xs = { "a", "b" } }))
  end)

  it("runs templates without access to Lua globals", function()
    -- names resolve only in the data and the template globals
    assert.are.equal("", tmpl.render("{{ os }}{{ io }}{{ require }}{{ _G }}"))
    local err = select(2, pcall(tmpl.render, "{{ os.exit() }}"))
    assert.matches("'os.exit' is not a function", tostring(err), 1, true)
  end)

  it("does not let template names escape the template directory", function()
    local loader = tmpl.file_loader("examples")
    assert.is_nil(loader("../README.md"))
    assert.is_nil(loader("partials/../../README.md"))
    assert.is_nil(loader("/etc/passwd"))
    assert.is_string(loader("partials/nav.html"))
  end)

  it("exposes registered filters to new templates", function()
    local env = tmpl.new()
    env:add_filter("twice", function(v) return v .. v end)
    assert.are.equal("abab", env:from_string("{{ 'ab' | twice }}"):render())
  end)
end)
