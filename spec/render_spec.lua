local tmpl = require("tmpl")

local function render(src, data, opts)
  return tmpl.render(src, data, opts)
end

describe("variables", function()
  it("renders text without tags unchanged", function()
    assert.are.equal("Hello, world!\n", render("Hello, world!\n"))
    assert.are.equal("", render(""))
  end)

  it("substitutes variables and nested attributes", function()
    assert.are.equal("Ada Lovelace (36)", render("{{ user.first }} {{ user['last'] }} ({{ age }})",
      { user = { first = "Ada", last = "Lovelace" }, age = 36 }))
  end)

  it("indexes arrays from 1 like Lua", function()
    assert.are.equal("b c", render("{{ xs[2] }} {{ xs.3 }}", { xs = { "a", "b", "c" } }))
  end)

  it("renders nil and missing values as empty strings", function()
    assert.are.equal("[][]", render("[{{ missing }}][{{ user.address.city }}]", { user = {} }))
  end)

  it("renders numbers and booleans like Lua", function()
    assert.are.equal("3 2.5 5.0 true false", render("{{ 3 }} {{ 2.5 }} {{ 10 / 2 }} {{ t }} {{ f }}", { t = true, f = false }))
  end)
end)

describe("HTML escaping", function()
  it("escapes all five special characters", function()
    assert.are.equal("&lt;a href=&quot;x&quot;&gt;Tom &amp; Jerry&#39;s&lt;/a&gt;",
      render("{{ s }}", { s = [[<a href="x">Tom & Jerry's</a>]] }))
  end)

  it("does not escape values marked safe", function()
    assert.are.equal("<b>bold</b> &lt;i&gt;", render("{{ html | safe }} {{ raw }}", { html = "<b>bold</b>", raw = "<i>" }))
    assert.are.equal("<em>x</em>", render("{{ v }}", { v = tmpl.safe("<em>x</em>") }))
  end)

  it("escapes exactly once with the escape filter", function()
    assert.are.equal("&amp;lt;", render("{{ s | e }}", { s = "&lt;" }))
  end)

  it("can be switched off", function()
    assert.are.equal("<b>", render("{{ s }}", { s = "<b>" }, { autoescape = false }))
  end)

  it("never escapes template text", function()
    assert.are.equal("<p>&amp;</p>", render("<p>{{ s }}</p>", { s = "&" }))
  end)
end)

describe("expressions", function()
  local cases = {
    { "{{ 1 + 2 * 3 }}", "7" },
    { "{{ (1 + 2) * 3 }}", "9" },
    { "{{ 7 % 3 }} {{ -n }}", "1 -4" },
    { "{{ 'a' ~ 1 ~ none }}", "a1" },
    { "{{ n > 3 and 'big' or 'small' }}", "big" },
    { "{{ 0 or 'zero is falsy' }}", "zero is falsy" },
    { "{{ empty or 'empty table is falsy' }}", "empty table is falsy" },
    { "{{ not empty }}", "true" },
    { "{{ 'b' in 'abc' }} {{ 2 in [1, 2] }} {{ 'x' in {x: 1} }} {{ 5 not in [1, 2] }}", "true true true true" },
    { "{{ n == 4 }} {{ n != 4 }} {{ n >= 4 }} {{ 'a' < 'b' }}", "true false true true" },
    { "{{ n is even }} {{ n is odd }} {{ 9 is divisibleby(3) }} {{ nope is defined }} {{ n is not none }}",
      "true false true false true" },
    { "{{ {name: 'x', 'a b': 2}['a b'] }}", "2" },
    { [[{{ "escaped \"quote\" and \\ backslash" }}]], "escaped &quot;quote&quot; and \\ backslash" },
    { "{{ '}}' }}", "}}" },
  }
  for _, c in ipairs(cases) do
    it(c[1], function()
      assert.are.equal(c[2], render(c[1], { n = 4, empty = {} }))
    end)
  end

  it("short-circuits and/or", function()
    local calls = 0
    local function touch() calls = calls + 1; return "x" end
    assert.are.equal("10", render("{{ 1 or f() }}{{ 0 and f() }}", { f = touch }))
    assert.are.equal(0, calls)
  end)

  it("calls functions from the context and globals", function()
    assert.are.equal("HI 1,2,3 2,4", render("{{ shout('hi') }} {{ range(3) | join(',') }} {{ range(2, 4, 2) | join(',') }}",
      { shout = function(s) return s:upper() end }))
  end)
end)

describe("filters", function()
  local cases = {
    { "{{ 'hello' | upper }} {{ 'HeLLo' | lower }}", "HELLO hello" },
    { "{{ 'hello wORLD' | capitalize }} | {{ 'hello wORLD' | title }}", "Hello world | Hello World" },
    { "[{{ '  x  ' | trim }}]", "[x]" },
    { "{{ missing | default('n/a') }} {{ '' | default('empty') }} {{ '' | default('empty', true) }}", "n/a  empty" },
    { "{{ false | default('no') }}", "false" },
    { "{{ xs | join(', ') }}", "a, b, c" },
    { "{{ users | join(', ', 'name') }} {{ users | map('name') | join('+') }}", "Ada, Bob Ada+Bob" },
    { "{{ xs | first }}{{ xs | last }} {{ 'žluť' | first }} {{ 'žluť' | last }}", "ac ž ť" },
    { "{{ xs | reverse | join }} {{ 'abč' | reverse }}", "cba čba" },
    { "{{ [3, 1, 2] | sort | join }} {{ users | sort('age') | map('name') | join }}", "123 BobAda" },
    { "{{ [3, 1, 2] | sort(none, true) | join }}", "321" },
    { "{{ 'žluťoučký kůň' | length }} {{ xs | length }} {{ {a: 1, b: 2} | count }} {{ missing | length }}", "13 3 2 0" },
    { "{{ 'a.b.c' | replace('.', '%') }}", "a%b%c" },
    { "{{ 'Hello beautiful world' | truncate(11) }}|{{ 'short' | truncate(10) }}|{{ 'abcdef' | truncate(4, '…') }}",
      "Hello be...|short|abc…" },
    { "{{ 2.567 | round(2) }} {{ 2.5 | round }} {{ -2.5 | round }} {{ 7 | round }}", "2.57 3 -3 7" },
    { "{{ '42' | int + 1 }} {{ 'x' | int }} {{ -3.7 | int }} {{ '1.5' | float }}", "43 0 -3 1.5" },
    { "{{ (-4) | abs }} {{ -4 | abs }}", "4 -4" },
    { "{{ '%05.1f|%s' | format(3.14159, 'x') }}", "003.1|x" },
    { "{{ [1, 2, 2, 3, 1] | unique | join }}", "123" },
    { "{{ users | sum('age') }} {{ [1.5, 2] | sum }}", "56 3.5" },
    { "{{ 'a b  c' | wordcount }}", "3" },
    { "{{ '<p>Hi <b>there</b></p>' | striptags }}", "Hi there" },
    { "{{ 'a b&c/ž' | urlencode }}", "a%20b%26c%2F%C5%BE" },
    { "{{ text | nl2br }}", "a &lt;b&gt;<br>\nc" },
    { "{{ {b: 2, a: 1} | keys | join }} {{ {b: 2, a: 1} | values | join }}", "ab 12" },
  }
  for _, c in ipairs(cases) do
    it(c[1], function()
      assert.are.equal(c[2], render(c[1], {
        xs = { "a", "b", "c" },
        users = { { name = "Ada", age = 36 }, { name = "Bob", age = 20 } },
        text = "a <b>\nc",
      }))
    end)
  end

  it("chains filters left to right", function()
    assert.are.equal("A-B", render("{{ xs | join('-') | upper }}", { xs = { "a", "b" } }))
  end)

  it("accepts custom filters", function()
    local out = render("{{ price | czk }}", { price = 1234.5 }, {
      filters = { czk = function(v) return ("%.2f Kč"):format(v):gsub("%.", ",") end },
    })
    assert.are.equal("1234,50 Kč", out)
  end)
end)

describe("if / elif / else", function()
  local src = "{% if n > 10 %}big{% elif n > 5 %}medium{% elif n > 0 %}small{% else %}none{% endif %}"
  for n, want in pairs({ [20] = "big", [7] = "medium", [1] = "small", [0] = "none", [-3] = "none" }) do
    it("n = " .. n, function()
      assert.are.equal(want, render(src, { n = n }))
    end)
  end

  it("uses Jinja truthiness", function()
    local t = "{% if v %}T{% else %}F{% endif %}"
    assert.are.equal("F", render(t, { v = "" }))
    assert.are.equal("F", render(t, { v = 0 }))
    assert.are.equal("F", render(t, { v = {} }))
    assert.are.equal("F", render(t, {}))
    assert.are.equal("T", render(t, { v = "0" }))
    assert.are.equal("T", render(t, { v = { 1 } }))
  end)

  it("nests", function()
    local t = "{% if a %}{% if b %}ab{% else %}a{% endif %}{% endif %}"
    assert.are.equal("ab", render(t, { a = true, b = true }))
    assert.are.equal("a", render(t, { a = true }))
    assert.are.equal("", render(t, { b = true }))
  end)
end)

describe("for loops", function()
  it("iterates over arrays in order", function()
    assert.are.equal("a,b,c,", render("{% for x in xs %}{{ x }},{% endfor %}", { xs = { "a", "b", "c" } }))
  end)

  it("gives index and value with two variables", function()
    assert.are.equal("1=a 2=b ", render("{% for i, x in xs %}{{ i }}={{ x }} {% endfor %}", { xs = { "a", "b" } }))
  end)

  it("iterates over tables with sorted keys", function()
    local data = { t = { zeta = 1, alpha = 2, mid = 3 } }
    assert.are.equal("alpha=2 mid=3 zeta=1 ", render("{% for k, v in t %}{{ k }}={{ v }} {% endfor %}", data))
    assert.are.equal("alpha mid zeta ", render("{% for k in t %}{{ k }} {% endfor %}", data))
  end)

  it("treats tables with holes as maps", function()
    assert.are.equal("1:a 3:c ", render("{% for k, v in t %}{{ k }}:{{ v }} {% endfor %}", { t = { [1] = "a", [3] = "c" } }))
  end)

  it("iterates over UTF-8 characters of a string", function()
    assert.are.equal("[ž][l][u]", render("{% for c in s %}[{{ c }}]{% endfor %}", { s = "žlu" }))
  end)

  it("provides the loop variable", function()
    local out = render("{% for x in xs %}{{ loop.index }}/{{ loop.index0 }}/{{ loop.revindex }}/{{ loop.length }}"
      .. "{% if loop.first %}F{% endif %}{% if loop.last %}L{% endif %} {% endfor %}", { xs = { "a", "b", "c" } })
    assert.are.equal("1/0/3/3F 2/1/2/3 3/2/1/3L ", out)
  end)

  it("renders the else branch for empty or missing sequences", function()
    local t = "{% for x in xs %}{{ x }}{% else %}empty{% endfor %}"
    assert.are.equal("empty", render(t, { xs = {} }))
    assert.are.equal("empty", render(t, {}))
    assert.are.equal("1", render(t, { xs = { 1 } }))
  end)

  it("keeps loop variables inside the loop and restores outer ones", function()
    local out = render("{{ x }}|{% for x in xs %}{{ x }}{% endfor %}|{{ x }}", { x = "outer", xs = { 1, 2 } })
    assert.are.equal("outer|12|outer", out)
  end)

  it("nests loops with their own loop variable", function()
    local out = render("{% for row in rows %}{% for c in row %}{{ loop.index }}{{ c }}{% endfor %};{% endfor %}",
      { rows = { { "a", "b" }, { "c" } } })
    assert.are.equal("1a2b;1c;", out)
  end)

  it("works with batch for grids", function()
    local src = "{% for row in xs | batch(2) %}{{ row | join }}|{% endfor %}"
    assert.are.equal("12|34|5|", render(src, { xs = { 1, 2, 3, 4, 5 } }))
  end)
end)

describe("set", function()
  it("assigns variables without changing the caller's data", function()
    local data = { name = "Ada" }
    assert.are.equal("ADA", render("{% set name = name | upper %}{{ name }}", data))
    assert.are.equal("Ada", data.name)
  end)

  it("is scoped to the loop body", function()
    assert.are.equal("1;2;|0", render("{% set n = 0 %}{% for x in xs %}{% set n = x %}{{ n }};{% endfor %}|{{ n }}",
      { xs = { 1, 2 } }))
  end)
end)

describe("whitespace", function()
  it("removes lines that contain only a block tag", function()
    local src = "<ul>\n  {% for x in xs %}\n  <li>{{ x }}</li>\n  {% endfor %}\n</ul>\n"
    assert.are.equal("<ul>\n  <li>a</li>\n  <li>b</li>\n</ul>\n", render(src, { xs = { "a", "b" } }))
  end)

  it("handles consecutive standalone tags", function()
    local src = "{% if a %}\n  {% if b %}\nyes\n  {% endif %}\n{% endif %}\n"
    assert.are.equal("yes\n", render(src, { a = true, b = true }))
  end)

  it("keeps inline tags and the text around them", function()
    assert.are.equal("a b c\n", render("a {% if t %}b{% endif %} c\n", { t = true }))
  end)

  it("removes comments", function()
    assert.are.equal("ab\n", render("a{# hidden {{ x }} #}b\n{# own line #}\n"))
  end)

  it("strips whitespace with - markers", function()
    assert.are.equal("[x]", render("[  {{- v -}}  ]", { v = "x" }))
    assert.are.equal("1,2,", render("{% for x in xs -%}\n   {{ x }},\n{%- endfor %}", { xs = { 1, 2 } }))
  end)

  it("outputs raw blocks verbatim", function()
    assert.are.equal("{{ not a var }} {% if %}", render("{% raw %}{{ not a var }} {% if %}{% endraw %}"))
  end)

  it("keeps CRLF line endings", function()
    assert.are.equal("a\r\nb\r\n", render("a\r\n{% if t %}\r\nb\r\n{% endif %}\r\n", { t = true }))
  end)
end)
