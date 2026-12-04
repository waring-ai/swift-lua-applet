function render()
  local sales = fs.read_csv("results/sales.csv") or {
    {month="Jan", region="North", total=2300}, {month="Jan", region="South", total=1900},
    {month="Feb", region="North", total=2900}, {month="Feb", region="South", total=2400},
    {month="Mar", region="North", total=3500}, {month="Mar", region="South", total=2600},
  }
  local picked = ui.get("sales")          -- the month the person clicked, or nil
  return ui.vstack{ padding = 16, spacing = 12,
    ui.chart{ id = "sales", height = 240, y_label = "Revenue", selectable = true,
      ui.bar{ data = sales, x = "month", y = "total", series = "region" },
      ui.rule{ "Target", y = 5000, dash = true },
    },
    picked and ui.text{ "Orders in " .. picked, font = "headline" },
  }
end
