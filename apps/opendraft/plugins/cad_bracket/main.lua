-- cad_bracket: OpenSCAD-style solid modeling with rover.cad.
-- Every primitive adds a parametric feature; booleans consume their
-- operands into a feature recipe, so the result stays editable.

rover.command.register("LUABRACKET", function()
  local cad = rover.cad
  local w = rover.prompt.number("Bracket width", { default = "60" }) or 60
  local d = rover.prompt.number("Bracket depth", { default = "40" }) or 40
  local t = rover.prompt.number("Plate thickness", { default = "6" }) or 6
  local dia = rover.prompt.number("Hole diameter", { default = "6" }) or 6

  local plate = cad.box{ size = {w, d, t} }
  local inset = dia + 4
  for _, x in ipairs({inset, w - inset}) do
    for _, y in ipairs({inset, d - inset}) do
      local hole = cad.cylinder{ r = dia / 2, h = t + 4 }
      cad.move(hole, {x, y, -2})
      plate = cad.difference{ plate, hole }
    end
  end

  -- Upright rib along the back edge: extrude the triangle flat, then stand
  -- it up (rotate 90° about X) and drop it on the back edge.
  local rib = cad.extrude({{0, 0}, {w, 0}, {0, 14}}, { height = t })
  cad.rotate(rib, { angle = 90, axis = 'x' })
  cad.move(rib, {0, d, 0})
  plate = cad.union{ plate, rib }

  rover.ui.message(("Bracket %.0fx%.0fx%.0f created (volume %.0f)"):format(w, d, t, cad.mass(plate).volume))
end, { description = "Builds a drilled bracket solid", group = "Samples" })
