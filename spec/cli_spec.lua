-- Runs bin/render.lua as a separate process.

local LUA = os.getenv("LUA") or "lua"

local function run(args)
  local p = assert(io.popen(LUA .. " bin/render.lua " .. args .. " 2>&1"))
  local out = p:read("a")
  local _, _, code = p:close()
  return out, code
end

describe("bin/render.lua", function()
  it("renders the example page", function()
    local out, code = run("examples/page.html examples/data.lua")
    assert.are.equal(0, code)
    assert.matches("<title>LAMPA &amp; SPOL. – Obchod</title>", out, 1, true)
    assert.matches('<a href="/produkty" class="active">Produkty</a>', out, 1, true)
    assert.matches('<li class="odd">1. Žárovka E27 – 89.00 Kč</li>', out, 1, true)
    assert.matches('<li class="even">2. Stolní lampa – 1299.50 Kč (LED, stmívatelná)</li>', out, 1, true)
    assert.matches('<li class="odd">3. Lustr &lt;Deluxe&gt; – 4990.00 Kč</li>', out, 1, true)
    assert.matches("<dt>barva</dt><dd>černá</dd>", out, 1, true)
    assert.matches("Celkem 3 produkty za 6379 Kč.", out, 1, true)
    assert.matches("&lt;script&gt;alert(&#39;xss&#39;)&lt;/script&gt;", out, 1, true)
    assert.is_nil(out:find("<script>", 1, true))
  end)

  it("prints the generated Lua code with --lua", function()
    local out, code = run("examples/page.html --lua")
    assert.are.equal(0, code)
    assert.matches('_blocks["content"] = function', out, 1, true)
  end)

  it("fails with the template line on errors", function()
    local out, code = run("spec/fixtures/broken.html")
    assert.are.equal(1, code)
    assert.matches("error: broken.html:3: unknown filter 'shout'", out, 1, true)
  end)

  it("fails in strict mode on undefined variables", function()
    local out, code = run("spec/fixtures/hello.txt --strict")
    assert.are.equal(1, code)
    assert.matches("hello.txt:1: undefined variable 'name'", out, 1, true)
    out, code = run("spec/fixtures/hello.txt")
    assert.are.equal(0, code)
    assert.are.equal("Hello, !\n", out)
  end)

  it("rejects data files that do not return a table", function()
    local out, code = run("spec/fixtures/hello.txt spec/fixtures/not_a_table.lua")
    assert.are.equal(1, code)
    assert.matches("must return a table", out, 1, true)
  end)

  it("prints usage for wrong arguments", function()
    local out, code = run("")
    assert.are.equal(2, code)
    assert.matches("usage:", out, 1, true)
  end)
end)
