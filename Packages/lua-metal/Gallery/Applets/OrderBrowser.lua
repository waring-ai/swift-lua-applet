function render()
  local view = ui.get("view")                -- the tab showing; nil on the first render, when it is the first
  local orders = fs.read_csv("results/orders.csv") or {
    {id="101", customer="Aster", total=180, status="Shipped"},
    {id="102", customer="Birch", total=95, status="Cancelled"},
    {id="103", customer="Cedar", total=245, status="Pending"},
  }
  local visible = {}
  for _, order in ipairs(orders) do
    if order.status ~= "Cancelled" or ui.get("cancelled") then
      table.insert(visible, order)
    end
  end
  local picked = ui.get("orders")            -- the id of the row the person clicked, or nil
  return ui.tabs{ id = "view",
    ui.tab{ "Orders", symbol = "shippingbox", badge = #visible, padding = 16,
      ui.grid{ columns = "2fr 1fr", spacing = 12,
        ui.table{ id = "orders", data = visible, key = "id", selectable = true,
          ui.column{ "Customer", field = "customer" },
          ui.column{ "Total", field = "total", width = 80 },
          ui.column{ "Status", field = "status", width = 90 },
        },
        ui.vstack{ padding = 12, spacing = 6, background = "field", border = "line", corner_radius = 8,
          ui.text{ picked and ("Order " .. picked) or "Pick an order", font = "headline" },
        },
        ui.disclosure{ "Filters", id = "filters", span = 2,
          ui.toggle{ "Include cancelled", id = "cancelled" } },
      },
    },
    ui.tab{ "Customers", symbol = "person.2", padding = 16,
      view == "Customers" and ui.table{ data = orders, ui.column{ "Customer", field = "customer" } } }, -- build a tab's content only while it shows
  }
end
