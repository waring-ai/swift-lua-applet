local settings = fs.read_json("settings.json") or { resolution = 128 }

function render()                       -- required; runs after load, after every handler, and when files change
  local runs = fs.read_csv("results/runs.csv") or {
    {resolution=32, error=0.18}, {resolution=64, error=0.11},
    {resolution=128, error=0.06}, {resolution=256, error=0.03},
  }
  return ui.vstack{ padding = 16, spacing = 12, align = "leading",
    ui.text{ #runs .. " runs", font = "headline" },
    ui.chart{ height = 220, x_label = "Resolution", y_label = "Error",
      ui.line{ data = runs, x = "resolution", y = "error", symbol = true },
    },
    ui.hstack{ spacing = 8,
      ui.stepper{ "Resolution", id = "resolution", min = 32, max = 1024, step = 32, value = settings.resolution },
      ui.button{ "Save", id = "save", style = "prominent", on_tap = save },
    },
  }
end

function save()
  settings.resolution = ui.get("resolution")
  fs.write_json("settings.json", settings)   -- the project's scripts read this file
end
