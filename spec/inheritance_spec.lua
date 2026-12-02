local tmpl = require("tmpl")

local function env_with(templates, opts)
  opts = opts or {}
  opts.loader = tmpl.dict_loader(templates)
  return tmpl.new(opts)
end

describe("include", function()
  it("renders another template with the current variables", function()
    local env = env_with({
      ["page"] = "<h1>{{ title }}</h1>{% include 'item' %}",
      ["item"] = "<p>{{ title | lower }}</p>",
    })
    assert.are.equal("<h1>Hi</h1><p>hi</p>", env:render("page", { title = "Hi" }))
  end)

  it("sees loop variables of the including template", function()
    local env = env_with({
      ["list"] = "{% for x in xs %}{% include 'row' %}{% endfor %}",
      ["row"] = "[{{ loop.index }}:{{ x }}]",
    })
    assert.are.equal("[1:a][2:b]", env:render("list", { xs = { "a", "b" } }))
  end)

  it("does not leak variables set inside the included template", function()
    local env = env_with({
      ["outer"] = "{% include 'inner' %}{{ secret }}",
      ["inner"] = "{% set secret = 'x' %}in:{{ secret }} ",
    })
    assert.are.equal("in:x ", env:render("outer"))
  end)

  it("accepts a template name from an expression", function()
    local env = env_with({ ["main"] = "{% include kind ~ '.txt' %}", ["a.txt"] = "A", ["b.txt"] = "B" })
    assert.are.equal("B", env:render("main", { kind = "b" }))
  end)

  it("stops recursive includes", function()
    local env = env_with({ ["loop"] = "x{% include 'loop' %}" })
    local ok, err = pcall(env.render, env, "loop")
    assert.is_false(ok)
    assert.matches("include nested deeper than 50 levels", tostring(err))
    assert.are.equal("loop", err.name)
    assert.are.equal(1, err.line)
    -- the environment is still usable afterwards
    local env2 = env_with({ ["ok"] = "{% include 'leaf' %}", ["leaf"] = "fine" })
    assert.are.equal("fine", env2:render("ok"))
  end)
end)

describe("extends and blocks", function()
  local base = table.concat({
    "<title>{% block title %}Site{% endblock %}</title>",
    "<main>{% block content %}default{% endblock %}</main>",
    "<footer>{% block footer %}(c){% endblock %}</footer>",
  }, "\n")

  it("renders the parent with blocks overridden by the child", function()
    local env = env_with({
      base = base,
      child = "{% extends 'base' %}{% block content %}Hello {{ name }}{% endblock %}",
    })
    assert.are.equal("<title>Site</title>\n<main>Hello Ada</main>\n<footer>(c)</footer>",
      env:render("child", { name = "Ada" }))
  end)

  it("renders a base template on its own with default blocks", function()
    local env = env_with({ base = base })
    assert.are.equal("<title>Site</title>\n<main>default</main>\n<footer>(c)</footer>", env:render("base"))
  end)

  it("ignores content outside blocks in a child", function()
    local env = env_with({
      base = "[{% block b %}{% endblock %}]",
      child = "{% extends 'base' %}ignored text{% block b %}kept{% endblock %}also ignored",
    })
    assert.are.equal("[kept]", env:render("child"))
  end)

  it("calls the parent block with super()", function()
    local env = env_with({
      base = base,
      child = "{% extends 'base' %}{% block title %}About – {{ super() }}{% endblock %}",
    })
    assert.matches("<title>About – Site</title>", env:render("child"), 1, true)
  end)

  it("supports multiple levels with super() chaining", function()
    local env = env_with({
      a = "{% block x %}A{% endblock %}",
      b = "{% extends 'a' %}{% block x %}B{{ super() }}{% endblock %}",
      c = "{% extends 'b' %}{% block x %}C{{ super() }}{% endblock %}",
    })
    assert.are.equal("CBA", env:render("c"))
    assert.are.equal("BA", env:render("b"))
  end)

  it("lets a middle template add new blocks", function()
    local env = env_with({
      layout = "<{% block body %}{% endblock %}>",
      section = "{% extends 'layout' %}{% block body %}nav|{% block main %}{% endblock %}{% endblock %}",
      page = "{% extends 'section' %}{% block main %}article{% endblock %}",
    })
    assert.are.equal("<nav|article>", env:render("page"))
  end)

  it("gives blocks access to variables", function()
    local env = env_with({
      base = "{% for x in xs %}{% block item %}{{ x }}{% endblock %},{% endfor %}",
      child = "{% extends 'base' %}{% block item %}<{{ x | upper }}>{% endblock %}",
    })
    assert.are.equal("<A>,<B>,", env:render("child", { xs = { "a", "b" } }))
  end)

  it("escapes values in super() content only once", function()
    local env = env_with({
      base = "{% block t %}{{ v }}{% endblock %}",
      child = "{% extends 'base' %}{% block t %}[{{ super() }}]{% endblock %}",
    })
    assert.are.equal("[&lt;b&gt;]", env:render("child", { v = "<b>" }))
  end)

  it("allows endblock with the block name", function()
    local env = env_with({ t = "{% block main %}x{% endblock main %}" })
    assert.are.equal("x", env:render("t"))
  end)

  it("works with templates from files", function()
    local env = tmpl.new({ loader = tmpl.file_loader("examples") })
    local html = env:render("page.html", { shop = "Shop", products = {}, menu = {}, params = {}, user = {} })
    assert.matches("<title>SHOP – Obchod</title>", html, 1, true)
    assert.matches("<li>Žádné produkty.</li>", html, 1, true)
    assert.matches("<nav>", html, 1, true)
  end)
end)
