local function tab(name, chart)
  return ui.tab{ name, padding = 16, chart }
end

local measurements = {
  {day = 1, mean = 12, low = 9, high = 15},
  {day = 2, mean = 15, low = 11, high = 18},
  {day = 3, mean = 13, low = 10, high = 16},
  {day = 4, mean = 18, low = 15, high = 21},
}

local distribution = ui.number_bins(
  {1, 2, 2, 3, 5, 6, 8, 8, 8, 10, 12, 13, 14, 17, 18},
  {thresholds = {0, 3, 6, 10, 15, 20}}
)
for _, bin in ipairs(distribution) do
  bin.base = 0
  -- With unequal bin widths the area of each bar represents its count.
  bin.density = bin.count / (bin.upper - bin.lower)
  bin.detail = string.format("%d to %d: %d observations", bin.lower, bin.upper, bin.count)
end

local stations = {
  {name="North", hours=2, output=24, capacity=70, symbol="circle"},
  {name="West", hours=2, output=60, capacity=150, symbol="diamond"},
  {name="East", hours=5, output=85, capacity=220, symbol="circle"},
}

local workload = {
  {day="Mon", shift="AM", load=22}, {day="Tue", shift="AM", load=60},
  {day="Mon", shift="PM", load=70}, {day="Tue", shift="PM", load=95},
}

local readings = {}
for day = 1, 21 do
  readings[day] = {date = string.format("2025-03-%02d", day), value = 10 + math.sin(day / 2) * 4}
end

local inspection
local ringHover
local windowDays = 7
local committedDays = windowDays
local selectedHeight
local ringScale, committedRingScale = 1, 1
local viewport
local pickedRegion
local planeRows = {
  {name = "Storage", left = 5, right = 7, bottom = 2, top = 6, z = 4},
  {name = "Processing", left = 8, right = 10, bottom = 4, top = 8, z = 6},
}
local dayWidth, mondayCenter, probeDay

local function zoomRings(p)
  ringScale = math.max(0.45, math.min(1.25, committedRingScale * p.scale))
end

local function heatmap()
  return ui.vstack{spacing = 4, align = "leading",
    ui.chart{ x_label = "Day", y_label = "Shift",
      plot_queries = {{id = "monday", x = "Mon", pixel_x = 40}},
      on_plot_geometry = function(layout)
        local day = layout.results.monday
        dayWidth = day.x_start and day.x_end and day.x_end - day.x_start
        mondayCenter = day.pixel_x and layout.origin_x + day.pixel_x
        probeDay = day.x
      end,
      ui.rectangle{ data = workload, x = "day", y = "shift", color_by = "load" },
    },
    mondayCenter and ui.hstack{spacing = 0,
      ui.spacer{min = 0, width = math.max(0, mondayCenter - 8)},
      ui.text{"▲", width = 16, align = "center"},
    },
    dayWidth and ui.text{string.format("Monday spans %.0f pt. At 40 pt from the plot’s left edge: %s.",
      dayWidth, probeDay or "outside the categories")},
  }
end

local function zoomHistory(p)
  windowDays = math.max(1, math.min(21, committedDays / p.scale))
  ui.set("history_start", p.x - windowDays * 86400 / 2)
end
local function finishZoom(p)
  zoomHistory(p)
  committedDays = windowDays
end

local function inspectOrbit(position)
  inspection = position
end

function render()
  return ui.tabs{ id = "technique",
    tab("Uncertainty", ui.chart{ x_label = "Day", y_label = "Reading",
      symbols = { Mean = "diamond" }, symbol_sizes = { Mean = 85 },
      ui.area{ "Observed range", data = measurements, x = "day", y_start = "low", y_end = "high" },
      ui.line{ "Mean", curve = "cardinal", tension = 0.4, data = measurements, x = "day", y = "mean", symbol = true },
    }),
    tab("Histogram", ui.chart{ x_label = "Reading", y_label = "Observations per unit",
      ui.rectangle{ data = distribution, x_start = "lower", x_end = "upper",
        y_start = "base", y_end = "density", tooltip = "detail" },
    }),
    tab("Rings", ui.chart{
      on_plot_hover = function(p) ringHover = p and p.slice end,
      on_plot_zoom_changed = zoomRings,
      on_plot_zoom = function(p)
        zoomRings(p)
        committedRingScale = ringScale
      end,
      legend_entries = {{content = ui.text{string.format("%s · Pinch to resize (%.0f%%)",
        ringHover or "Hover over a ring", ringScale * 100)}}},
      ui.sector{ data = {{series="Used", angle=62}, {series="Free", angle=38}},
        inner_radius = 0.52 * ringScale, outer_radius = 0.8 * ringScale },
      ui.sector{ data = {{series="Local", angle=41}, {series="Remote", angle=59}},
        inner_radius = 0.22 * ringScale, outer_radius = 0.48 * ringScale },
    }),
    tab("Bubble", ui.chart{ id = "stations", size_range = {36, 240}, selection = "point", x_label = "Hours", y_label = "Output",
      ui.point{ data = stations, x = "hours", y = "output", size_by = "capacity", shape_by = "symbol",
        key = "name", tooltip = "name", accessibility_label_by = "name", accessibility_value_by = "output" },
    }),
    tab("Heatmap", heatmap()),
    tab("Functions", ui.chart{ vectorized = true, y_scale = "symlog", y_slope = 0.25, x_ticks = 1,
      strokes = { Cosine = {width = 2, dash = {6, 3, 2, 3}} }, x_label = "Radians", y_label = "Amplitude",
      ui.area{ "Sine band", x_min = -math.pi, x_max = math.pi,
        fn = function(x) return math.sin(x) - 0.15, math.sin(x) + 0.15 end },
      ui.line{ "Sine", fn = math.sin, x_min = -math.pi, x_max = math.pi },
      ui.line{ "Cosine", fn = math.cos, x_min = -math.pi, x_max = math.pi },
    }),
    tab("Two scales", ui.chart{
      x_label = "Day", y_label = "Output", y_min = 0, y_max = 20,
      y2_label = "Utilization", y2_scale = "sqrt", y2_format = "percent",
      x_label_orientation = "vertical", x_label_collision = "truncate",
      x_ticks = {1, 2, {value = 3, label = "Review", color = "accent"}, 4},
      annotations = {{x = 3, y = 13, content = ui.hstack{ui.image{"wrench"}, ui.text{"Maintenance"}}, position = "top"}},
      overlays = {{kind = "crosshair", x = 3, dash = true}},
      legend_entries = {{series = "Output"}, {series = "Utilization", label = "Utilization (%)"}},
      ui.bar{"Output", data = measurements, x = "day", y = "mean"},
      ui.line{"Utilization", curve = "catmull_rom", alpha = 0.8, dash = {5, 2}, y_axis = "secondary", data = {
        {x = 1, y = 0.6}, {x = 2, y = 0.9}, {x = 3, y = 0.5}, {x = 4, y = 0.85}}},
    }),
    tab("Orbit", ui.chart{id = "orbit", selection = "brush", x_label = "Horizontal", y_label = "Vertical",
      on_plot_tap = inspectOrbit, on_plot_drag_changed = inspectOrbit, on_plot_drag = inspectOrbit,
      overlays = inspection and {{kind = "crosshair", x = inspection.x, y = inspection.y}} or {},
      annotations = inspection and {{x = inspection.x, y = inspection.y,
        label = string.format("(%.2f, %.2f)", inspection.x, inspection.y), position = "bottom"}} or {},
      ui.line{"Orbit", t_min = 0, t_max = 2 * math.pi,
        fn = function(t) return math.cos(t), 0.7 * math.sin(t) end},
    }),
    tab("Date window", ui.chart{ id = "history", x_type = "date", scroll = "x", x_window = windowDays * 86400,
      on_plot_zoom_changed = zoomHistory, on_plot_zoom = finishZoom,
      on_plot_geometry = function(g)
        viewport = string.format("Visible plot: %.0f–%.0f pt of %.0f pt",
          g.visible_x, g.visible_x + g.visible_width, g.width)
      end,
      legend_entries = {{content = ui.text{viewport or "Scroll or pinch to explore the date window"}}},
      x_ticks = "day", x_tick_count = 2, x_label_collision = "greedy",
      x_scroll_id = "history_start", x_snap = "day", x_format = "MMM d", y_label = "Reading",
      ui.line{ data = readings, x = "date", y = "value" },
    }),
    tab("3D stations", ui.chart{id = "station_volume", dimension = 3, height = 300,
      selection = "brush", camera_pose = "front", camera_interactive = true,
      legend_entries = {{content = ui.text{"Drag to select stations. Option-drag to rotate."}}},
      x_label = "Hours", y_label = "Output", z_label = "Capacity",
      z_ticks = {{value = 70, label = "Small"}, {value = 150, label = "Medium"}, {value = 220, label = "Large"}},
      annotations = {{x = 5, y = 85, z = 220, label = "East", position = "leading"}},
      ui.point{data = stations, x = "hours", y = "output", z = "capacity", key = "name",
        size = 100, accessibility_label_by = "name", accessibility_value_by = "output"},
    }),
    tab("3D regions", ui.chart{ id = "regions", dimension = 3, height = 300, selection = "point",
      camera_pose = "front", camera_projection = "orthographic",
      x_min = 0, x_max = 11, y_min = 0, y_max = 10, z_min = 0, z_max = 10,
      on_change = function(hit)
        pickedRegion = nil
        if hit then
          pickedRegion = hit.mark == "zones" and planeRows[hit.row].name or "Transfer route"
        end
      end,
      legend_entries = {{content = ui.text{pickedRegion or "Click a zone or the transfer route"}}},
      ui.rule{"Transfer route", id = "route", x_start = 1, x_end = 4, y = 5, z = 5},
      ui.rectangle{"Zones", id = "zones", data = planeRows, x_start = "left", x_end = "right",
        y_start = "bottom", y_end = "top", z = "z"},
    }),
    tab("Surface", ui.chart{ id = "terrain", dimension = 3, height = 300, camera_pose_id = "surface_camera",
      selection = "point", on_change = function(hit) selectedHeight = hit and hit.y end,
      legend_entries = {{content = ui.text{selectedHeight and string.format("Height: %.3f", selectedHeight)
        or "Click the surface to inspect its height"}}},
      camera_projection = "perspective",
      x_label = "East", y_label = "Height", z_label = "North",
      ui.surface{ x_min = -3, x_max = 3, z_min = -3, z_max = 3, samples = 24,
        surface_style = "height", surface_low_color = "#253E78", surface_high_color = "#F5AE42",
        fn = function(x, z) return math.sin(x) * math.cos(z) end },
    }),
  }
end
