-- Great Pyramid of Giza, assembled block by block with rover.cad.
-- Run via Tools → Run Lua Script… or the Script panel.
--
-- Each course is a perimeter ring of blocks (like the real thing); the
-- course count controls both the number of layers and the block size.
-- The real pyramid: ~230 m sides, ~146 m tall, ~210 courses, ~2.3 million
-- blocks — the defaults here are gentler.

local TONES = { 32, 34, 40 }   -- weathered limestone ACI colors
local GOLD = 50                -- capstone
local JOINT = 0.04             -- mortar joint as a fraction of a block;
                               -- also keeps stacked faces from coinciding
                               -- (which shows up as z-fighting artifacts)
local cad = rover.cad

local c = rover.prompt.point("Center of the pyramid base") or { x = 0, y = 0 }
local side = rover.prompt.distance("Base side length", { default = "50" }) or 50
local n = math.floor(rover.prompt.number("Course count (real: ~210)", { default = "20" }) or 20)
if n < 2 then
  rover.ui.message("Needs at least 2 courses.")
  return
end

local height = side * 146.6 / 230.3      -- original proportions (~51.8° slope)
local bh = height / n                    -- course pitch
local bl = side / n                      -- block pitch
local bw = bl * (1 - JOINT)              -- block footprint (joint on each side)
local bo = bl * JOINT / 2                -- inset so the block stays centered
local bhh = bh * (1 - JOINT)             -- block height (joint above it)
local count = 0

local function block(at, tone)
  cad.box{ size = {bw, bw, bhh}, at = {at[1] + bo, at[2] + bo, at[3]}, color = tone }
end

rover.doc.transaction(function()
  for course = 0, n - 1 do
    local nb = n - course                  -- blocks per side this course
    local s = nb * bl                      -- course side length
    local z = course * bh
    local tone = TONES[course % #TONES + 1]
    if nb == 1 then
      block({c.x - bl / 2, c.y - bl / 2, z}, GOLD)
      count = count + 1
    else
      -- Each edge contributes nb-1 blocks so each corner is placed once.
      for k = 0, nb - 2 do
        local a = -s / 2 + k * bl
        block({c.x + a,           c.y - s / 2,      z}, tone)
        block({c.x + s / 2 - bl,  c.y + a,          z}, tone)
        block({c.x - a - bl,      c.y + s / 2 - bl, z}, tone)
        block({c.x - s / 2,       c.y - a - bl,     z}, tone)
        count = count + 4
      end
    end
  end
end, "GIZA")

rover.ui.message(("Pyramid built: %d blocks, %.0f courses, %.1f x %.1f x %.1f.")
  :format(count, n, side, side, height))
