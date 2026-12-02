rockspec_format = "3.0"
package = "lua-templates"
version = "dev-1"
source = {
  url = "git+https://github.com/neubauerlukas207-cell/lua-templates.git",
}
description = {
  summary = "Jinja-like template engine in pure Lua 5.4",
  detailed = [[
    Variables with HTML escaping, filters, if/elif/else, for loops over arrays
    and tables, include and template inheritance (extends/block/super).
    Templates compile to cached Lua functions; errors report the template line.
  ]],
  homepage = "https://github.com/neubauerlukas207-cell/lua-templates",
  license = "MIT",
}
dependencies = {
  "lua >= 5.4",
}
test_dependencies = {
  "busted",
}
build = {
  type = "builtin",
  modules = {
    ["tmpl"] = "src/tmpl/init.lua",
    ["tmpl.errors"] = "src/tmpl/errors.lua",
    ["tmpl.lexer"] = "src/tmpl/lexer.lua",
    ["tmpl.parser"] = "src/tmpl/parser.lua",
    ["tmpl.compiler"] = "src/tmpl/compiler.lua",
    ["tmpl.runtime"] = "src/tmpl/runtime.lua",
    ["tmpl.filters"] = "src/tmpl/filters.lua",
    ["tmpl.tests"] = "src/tmpl/tests.lua",
  },
}
test = {
  type = "busted",
}
