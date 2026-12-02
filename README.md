# lua-templates

[![CI](https://github.com/neubauerlukas207-cell/lua-templates/actions/workflows/ci.yml/badge.svg)](https://github.com/neubauerlukas207-cell/lua-templates/actions/workflows/ci.yml)

Šablonovací engine ve stylu Jinja v **čisté Lua 5.4** bez závislostí. Umí proměnné s HTML escapováním, filtry, `if/elif/else`, cykly nad poli i tabulkami, `include` a dědičnost šablon (`extends` / `block` / `super()`). Šablona se **zkompiluje do Lua funkce**, uloží do cache a chyby hlásí s číslem řádku v šabloně.

```html
{% extends "base.html" %}

{% block title %}{{ shop | upper }} – {{ super() }}{% endblock %}

{% block content %}
  <ul>
  {% for p in products | sort("price") %}
    <li>{{ loop.index }}. {{ p.name }} – {{ "%.2f" | format(p.price) }} Kč</li>
  {% else %}
    <li>Žádné produkty.</li>
  {% endfor %}
  </ul>
{% endblock %}
```

```
$ lua bin/render.lua examples/page.html examples/data.lua
...
  <title>LAMPA &amp; SPOL. – Obchod</title>
...
  <ul>
    <li class="odd">1. Žárovka E27 – 89.00 Kč</li>
    <li class="even">2. Stolní lampa – 1299.50 Kč (LED, stmívatelná)</li>
    <li class="odd">3. Lustr &lt;Deluxe&gt; – 4990.00 Kč</li>
  </ul>
...
  <p>Poznámka: &lt;script&gt;alert(&#39;xss&#39;)&lt;/script&gt;</p>

$ lua bin/render.lua spec/fixtures/broken.html
error: broken.html:3: unknown filter 'shout'
```

## Jak to funguje

```
 zdroj šablony ──► Lexer ──► Parser ──► AST ──► Kompilátor ──► Lua kód ──► load() ──► funkce v cache
                    │          │                   │                                     │
            text / {{ }} /   výrazy (Pratt),    řádky Lua kódu ↔ řádky šablony      render(data)
            {% %} / {# #}    příkazy, bloky     (mapa pro chybová hlášení)               │
                                                                                         ▼
                                                     runtime: escapování, scope, filtry, dědičnost
```

| Část | Soubor | Co dělá |
|---|---|---|
| Lexer | `src/tmpl/lexer.lua` | rozdělí šablonu na text a tagy (i s `"}}"` uvnitř řetězce), čísluje řádky, řeší `{%- -%}` a samostatné řádky s tagem, `{% raw %}` |
| Parser | `src/tmpl/parser.lua` | výrazy s prioritou operátorů (`or` < `and` < `not` < porovnání/`in`/`is` < `~` < `+ -` < `* / %` < unární `-` < `.` `[]` `()` `\|filtr`), příkazy a bloky do AST |
| Kompilátor | `src/tmpl/compiler.lua` | AST → Lua zdroják: jedna funkce pro tělo šablony a jedna pro každý blok; ke každému řádku si pamatuje řádek šablony |
| Runtime | `src/tmpl/runtime.lua` | escapování a „safe“ řetězce, pravdivost jako v Jinja, scope přes metatabulky, cykly, `include`, řetěz bloků pro `super()` |
| Filtry, testy | `src/tmpl/filters.lua`, `tests.lua` | 32 filtrů, testy pro `is` |
| API | `src/tmpl/init.lua` | prostředí s loaderem a cache, lokalizace chyb, sandbox |

Ze šablony `{% for u in users %}<li>{{ u.name | upper }}</li>{% endfor %}` vznikne (`lua bin/render.lua sablona --lua`):

```lua
local function _root(ctx, _out, _chain)
  do
    local _l1, _l2, _n = _iter(_get(ctx, "users"), 1)
    if _n == 0 then
    else
      local ctx = _scope(ctx)
      for _i = 1, _n do
        ctx["u"] = _l1[_i]
        ctx.loop = _loop(_i, _n)
        _out[#_out + 1] = "<li>"
        _out[#_out + 1] = _esc(_F["upper"](_attr(_get(ctx, "u"), "name")))
        _out[#_out + 1] = "</li>"
      end
    end
  end
end
```

**Chybová hlášení.** Syntaktické chyby nese lexer a parser rovnou s řádkem. U běhových chyb (sčítání textu, volání ne-funkce, chyba ve vlastním filtru…) se v `xpcall` handleru projde zásobník, najde se nejhlubší rámec zkompilované šablony a jeho aktuální řádek Lua kódu se přes mapu převede na řádek šablony – funguje to i uvnitř `include`. Chybějící šablona se hlásí u tagu `include`/`extends`, který ji chtěl.

**Dědičnost.** Při renderu se projde řetěz `extends` od potomka k předkovi a pro každý blok se sestaví seznam funkcí od nejodvozenější. Vykreslí se kořen nejvyššího předka; `{% block %}` zavolá první funkci ze seznamu a `super()` tu o úroveň výš.

**Sandbox.** Zkompilovaný kód běží s prázdným prostředím (`load(..., {})`), šablona tedy vidí jen předaná data a globální funkce enginu, ne `os` ani `io`.

## Syntaxe

```
{{ výraz }}                          výstup, HTML escapovaný (vypnout: autoescape = false, nebo | safe)
{# komentář #}
{% if a %}…{% elif b %}…{% else %}…{% endif %}
{% for x in pole %}…{% else %}prázdné{% endfor %}       loop.index, index0, revindex, first, last, length
{% for k, v in tabulka %}…{% endfor %}                  tabulky v seřazeném pořadí klíčů, pole jako (index, hodnota)
{% set x = výraz %}
{% include "partials/nav.html" %}                        se stejnými proměnnými
{% extends "base.html" %}  {% block nazev %}…{{ super() }}…{% endblock %}
{% raw %}{{ tohle se nevyhodnotí }}{% endraw %}
{{- x -}}  {%- … -%}                                     ořez mezer
```

- **Výrazy:** `a.b`, `a["b"]`, `pole[1]` (indexy od 1 jako v Lua), volání funkcí z dat, `+ - * / %`, `~` (spojení řetězců), `== != < > <= >=`, `and or not` (vrací hodnotu jako v Jinja, vyhodnocují se zkráceně), `in`, `not in`, `is [not] test`, literály `[1, 2]`, `{klic: 1}`, `none`.
- **Pravdivost:** jako v Jinja – `nil`, `false`, `0`, `""` a prázdná tabulka jsou nepravda.
- **Filtry:** `upper lower capitalize title trim replace truncate wordcount striptags urlencode nl2br format escape/e safe string default/d length/count int float abs round join first last reverse sort map sum unique batch keys values`.
- **Testy:** `defined undefined none odd even divisibleby number string boolean table sequence empty`.
- **Mezery:** řádek, na kterém je jen blokový tag nebo komentář, z výstupu zmizí celý (jako „standalone“ tagy v Mustache), takže cykly a podmínky nenechávají prázdné řádky.

## Použití

```lua
package.path = "src/?.lua;src/?/init.lua;" .. package.path
local tmpl = require("tmpl")

print(tmpl.render("Ahoj {{ name | default('světe') }}!", { name = "Ado" }))

local env = tmpl.new({
  loader = tmpl.file_loader("templates"),   -- nebo tmpl.dict_loader({ ["a.html"] = "..." })
  strict = true,                            -- nedefinovaná proměnná = chyba
  filters = { czk = function(v) return ("%.2f Kč"):format(v) end },
})
print(env:render("page.html", { user = { name = "Ada" } }))   -- zkompiluje se jen poprvé
```

Příkazová řádka:

```bash
lua bin/render.lua sablona.html data.lua [--strict] [--no-escape] [--lua]
```

`data.lua` vrací tabulku (`return { user = { name = "Ada" } }`) a běží v omezeném prostředí bez `io` a `os.execute`. Šablony pro `include`/`extends` se hledají ve složce hlavní šablony.

Instalace jako modul: `luarocks make lua-templates-dev-1.rockspec`.

## Testy

```bash
luarocks install busted && luarocks install luacheck
busted          # testy
luacheck src bin spec
```

Testy (busted) pokrývají escapování všech pěti znaků, prioritu operátorů a zkrácené vyhodnocení, všechny filtry včetně UTF-8 (`length`, `reverse`, `truncate`), Jinja pravdivost, cykly přes pole, tabulky s dírami, řetězce i `loop`, rozsah proměnných, pravidla pro mezery (i CRLF), vícestupňovou dědičnost se `super()`, include se smyčkami a ochranu proti rekurzi, **přes 20 syntaktických chyb s přesným řádkem a zprávou**, běhové chyby uvnitř cyklů, include a vlastních filtrů, strict režim, cache (loader i kompilace proběhnou jen jednou), sandbox a CLI jako samostatný proces.

Že testy něco hlídají, jsem ověřil zanesenými chybami (např. vynechané escapování `'`, `super()` volající stejnou úroveň, posun mapy řádků o jeden) – pokaždé spadly.

CI (GitHub Actions, Lua 5.4.9 + LuaRocks 3.13) spouští luacheck, busted, instalaci přes `luarocks make` a smoke test CLI na ukázkové šabloně včetně kontroly chybového výstupu.

## Omezení a další kroky

`upper`/`lower` mění jen ASCII písmena (standardní knihovna Lua nezná Unicode), nejsou makra ani `{% with %}`, filtry nemají pojmenované argumenty a cache se při změně souboru sama nezneplatní (`env:clear_cache()`). Dalšími kroky by byla makra, automatické znovunačtení změněných souborů a předkompilace šablon do souborů `.lua`.
