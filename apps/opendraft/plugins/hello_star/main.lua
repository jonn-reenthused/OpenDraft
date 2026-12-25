-- hello_star: a sample OpenDraft plugin.
-- Commands run as coroutines: rover.prompt.* waits for user input.

rover.command.register("STAR", function()
  local c = rover.prompt.point("Specify center of star")
  if not c then return end
  local r = rover.prompt.distance("Specify outer radius", { base = c })
  if not r or r <= 0 then return end
  local n = math.floor(rover.prompt.number("Enter number of points", { default = "5" }) or 5)
  if n < 3 then
    rover.ui.message("A star needs at least 3 points.")
    return
  end
  local pts = {}
  for i = 0, 2 * n - 1 do
    local radius = (i % 2 == 0) and r or r * 0.382
    local a = math.pi / 2 + i * math.pi / n
    pts[#pts + 1] = { c.x + radius * math.cos(a), c.y + radius * math.sin(a) }
  end
  local h = rover.doc.add_polyline(pts, true)
  rover.ui.message(("Created %d-point star (handle %s)"):format(n, h))
end, { description = "Draws a star-shaped closed polyline", group = "Samples" })

rover.command.register("DWGSTATS", function()
  local counts, total = {}, 0
  for _, e in ipairs(rover.doc.entities()) do
    counts[e.type] = (counts[e.type] or 0) + 1
    total = total + 1
  end
  rover.ui.message(("%d objects on %d layers"):format(total, #rover.layers.list()))
  for t, n in pairs(counts) do
    rover.ui.message(("  %-12s %d"):format(t, n))
  end
end, { description = "Counts objects by type", group = "Samples" })
