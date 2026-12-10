-- A console with a pinned header above split panes: menus, a popover form, a sortable table with badges and row
-- buttons that ask before they remove, a context menu, a gauge, and a log that follows new lines. A timer stands
-- in for a device reporting in.

local devices = {
  { id = "d1", name = "Hallway sensor", room = "Ground floor", mode = "Live", charge = 0.82 },
  { id = "d2", name = "Garage battery", room = "Garage", mode = "Simulated", charge = 0.14 },
  { id = "d3", name = "Attic fan", room = "Attic", mode = "Fault", charge = 0.55 },
}
local log = { "Console started" }
local paused = false

local function note(text)
  log[#log + 1] = text
  if #log > 200 then table.remove(log, 1) end
end

function on_load()
  timer.every(2, function()
    if paused then return end
    local device = devices[(#log % #devices) + 1]
    device.charge = math.max(0, device.charge - 0.01)
    note(device.name .. " reported " .. math.floor(device.charge * 100) .. "%")
  end)
end

local function remove(key)
  for index, device in ipairs(devices) do
    if device.id == key then
      table.remove(devices, index)
      note("Removed " .. device.name)
      break
    end
  end
end

-- The table's rows: the devices with their charge as a whole percentage, so the column sorts as a number.
local function rows()
  local list = {}
  for index, device in ipairs(devices) do
    list[index] = { id = device.id, name = device.name, room = device.room, mode = device.mode,
      level = math.floor(device.charge * 100) }
  end
  return list
end

local function header()
  return ui.hstack{ spacing = 8, padding = 8, control_size = "small", background = "field",
    ui.image{ "circle.fill", size = 9, color = paused and "warn" or "ok" },
    ui.badge{ paused and "Paused" or "Live", color = paused and "warn" or "ok" },
    ui.button{ paused and "Resume" or "Pause", on_tap = function() paused = not paused end },
    ui.popover{ "Add device", id = "add", symbol = "plus", popover_width = 260,
      ui.get("add") and ui.textfield{ "Name", id = "new_name", placeholder = "Device name" },
      ui.get("add") and ui.button{ "Add", style = "prominent", on_tap = function()
        local name = ui.get("new_name")
        if name ~= nil and name ~= "" then
          devices[#devices + 1] = { id = "d" .. (#devices + 1), name = name, room = "Unassigned", mode = "Simulated", charge = 1 }
          note("Added " .. name)
        end
        ui.set("new_name", nil)
        ui.set("add", false)
      end },
    },
    ui.menu{ "More", symbol = "ellipsis.circle",
      ui.button{ "Clear log", on_tap = function() log = {} end },
      ui.divider{},
      ui.menu{ "Charge all",
        ui.button{ "To half", on_tap = function() for _, d in ipairs(devices) do d.charge = 0.5 end end },
        ui.button{ "To full", on_tap = function() for _, d in ipairs(devices) do d.charge = 1 end end },
      },
    },
    ui.spacer{},
    ui.text{ #devices .. " devices", font = "caption" },
  }
end

local function detail()
  local picked = ui.get("devices")
  for _, device in ipairs(devices) do
    if device.id == picked then
      local level = math.floor(device.charge * 100)
      return ui.vstack{ padding = 12, spacing = 8,
        context_menu = {
          ui.button{ "Charge to full", symbol = "bolt", on_tap = function() device.charge = 1 end },
          ui.divider{},
          ui.button{ "Remove", style = "destructive", confirm = "Remove " .. device.name .. "?",
            on_tap = function() remove(device.id) end },
        },
        ui.text{ device.name, font = "headline" },
        ui.gauge{ "Charge", value = level, max = 100, current_value_label = level .. "%", style = "circular",
          color = device.charge < 0.2 and "warn" or "ok" },
        ui.text{ level .. "% charged", font = "caption" },
      }
    end
  end
  return ui.text{ "Pick a device", padding = 12 }
end

function render()
  return ui.vstack{ scroll = false, spacing = 0,
    header(),
    ui.divider{},
    ui.tabs{ id = "view", max_height = "fill",
      ui.tab{ "Devices", scroll = false,
        ui.hsplit{
          ui.vsplit{ min_width = 320, ideal_width = 420,
            ui.table{ id = "devices", data = rows(), key = "id", selectable = true, min_height = 140,
              sortable = true, sort = "name",
              ui.column{ "Device", field = "name", subtitle = "room" },
              ui.column{ "Mode", field = "mode", style = "badge", width = 90,
                colors = { Live = "ok", Simulated = "accent", Fault = "bad" } },
              ui.column{ "Charge", field = "level", width = 60 },
              ui.column{ "", symbol = "xmark.circle", width = 28, help = "Remove", confirm = "Remove this device?",
                on_tap = remove },
            },
            ui.scroll{ anchor = "bottom", min_height = 100, padding = 8,
              ui.lines{ data = log, mono = true, size = 11, selectable = true, empty = "No messages" },
            },
          },
          ui.vstack{ min_width = 200, detail() },
        },
      },
      ui.tab{ "About", padding = 16,
        ui.text{ "The header stays put while the panes below scroll on their own." },
      },
    },
  }
end
