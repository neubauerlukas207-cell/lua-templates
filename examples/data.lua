-- Data pro examples/page.html: lua bin/render.lua examples/page.html examples/data.lua
return {
  shop = "Lampa & spol.",
  active = "/produkty",
  user = { name = "Ada", admin = false },
  menu = {
    { title = "Domů", url = "/" },
    { title = "Produkty", url = "/produkty" },
    { title = "Kontakt", url = "/kontakt" },
  },
  products = {
    { name = "Stolní lampa", price = 1299.5, tags = { "LED", "stmívatelná" } },
    { name = "Žárovka E27", price = 89, tags = {} },
    { name = "Lustr <Deluxe>", price = 4990 },
  },
  params = { barva = "černá", zaruka = "2 roky", dodani = "do 3 dnů" },
  note = "<script>alert('xss')</script>",
}
