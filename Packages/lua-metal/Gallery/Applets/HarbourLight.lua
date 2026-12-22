-- Move the sun along a semicircle. All geometry uses the same 640 by 360 drawing space.
local hour = 17
local function mix(a, b, t)
  local function channel(i)
    local x, y = tonumber(a:sub(i, i+1), 16), tonumber(b:sub(i, i+1), 16)
    return math.floor(x + (y - x) * t + 0.5)
  end
  return string.format("#%02X%02X%02X", channel(2), channel(4), channel(6))
end

local function boat(c, x, y)
  c:save()
  c:translate(x, y)
  c:rotate(-6)
  c:line(0, -72, 0, 0, {stroke = "#182C46", line_width = 2})
  c:path({{"move", -4, -68}, {"quad", -14, -33, -38, -9}, {"line", -4, -9}, {"close"}},
    {fill = "#FFF4D8"})
  c:path({{"move", 4, -53}, {"line", 27, -9}, {"line", 4, -9}, {"close"}}, {fill = "#F9734F"})
  c:path({{"move", -44, -4}, {"line", 39, -4}, {"line", 25, 7}, {"line", -31, 7}, {"close"}},
    {fill = "#142943"})
  c:restore()
end

local function draw(c, w, h)
  local angle = math.pi * (hour - 6) / 12
  local daylight = math.sin(angle)
  local x, y = w / 2 - 192 * math.cos(angle), 190 - 128 * daylight
  local sky = mix("#40356D", "#2B80B3", daylight)
  local haze = mix("#FF9770", "#F8EDD0", daylight)
  local water = mix("#21294F", "#156489", daylight)
  c:rect(0, 0, w, 222, {fill = {sky, haze}})
  c:circle(x, y, 55, {fill = "#FFDC89", opacity = 0.18})
  c:circle(x, y, 37, {fill = "#FFDC89", opacity = 0.32})
  c:circle(x, y, 26, {fill = "#FFF4BE"})
  c:path({{"move", 0, 127}, {"curve", 85, 100, 152, 225, 251, 197},
          {"quad", 352, 156, 424, 174}, {"quad", 525, 189, w, 107},
          {"line", w, 222}, {"line", 0, 222}, {"close"}}, {fill = mix(haze, sky, 0.68)})
  c:path({{"move", 0, 145}, {"quad", 63, 135, 174, 222}, {"line", 0, 222}, {"close"},
          {"move", 396, 222}, {"curve", 496, 209, 525, 141, w, 159},
          {"line", w, 222}, {"close"}}, {fill = water})
  c:rect(0, 222, w, h - 222, {fill = {mix(haze, water, 0.33), water}})
  for i = 1, 25 do
    local offset = 12 * math.sin(i * 3.7)
    local span = (32 - i) * (1 + 0.5 * math.sin(i * 9))
    c:rect(x + offset - span, 220 + i * 5, span * 2, 2,
      {fill = "#FFF3BD", opacity = (0.8 - i * 0.025) * math.min(1, daylight * 6), corner_radius = 1})
  end
  boat(c, 402, 281)
  c:text("WEST HARBOUR", 24, 28, {color = "#FFFFFF", size = 14, anchor = "leading"})
  c:text(string.format("%02d:%02d", math.floor(hour), (hour % 1) * 60), w - 24, 28,
    {color = "#FFFFFF", size = 16, anchor = "trailing"})
end

function render()
  return ui.vstack{ padding = 16, spacing = 12,
    ui.canvas2d{ "Sailboat at West Harbour", view_width = 640, height = 360, draw = draw },
    ui.hstack{ ui.text{"Sunrise"}, ui.slider{ id = "time", min = 6, max = 18, step = 0.25,
      value = hour, on_change = function(value) hour = value end }, ui.text{"Sunset"} },
  }
end
