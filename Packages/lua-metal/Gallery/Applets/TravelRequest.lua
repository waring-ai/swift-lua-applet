-- A travel request form: a grouped form with labelled rows, a search field that narrows a list of cities, date
-- and time pickers, a colour tag, a hidden booking PIN, a bounded number field for the budget, toggles and pickers
-- in their different styles, and a control group that saves a draft, submits, or offers more in a menu. The panel
-- on the right checks the request against the travel policy as it is filled in.

local cities = {
  { name = "Amsterdam", country = "Netherlands", km = 210, hotel = 165 },
  { name = "Barcelona", country = "Spain", km = 1080, hotel = 140 },
  { name = "Berlin", country = "Germany", km = 650, hotel = 125 },
  { name = "Copenhagen", country = "Denmark", km = 770, hotel = 180 },
  { name = "Dublin", country = "Ireland", km = 780, hotel = 175 },
  { name = "Lisbon", country = "Portugal", km = 1710, hotel = 120 },
  { name = "Milan", country = "Italy", km = 700, hotel = 150 },
  { name = "Oslo", country = "Norway", km = 1100, hotel = 190 },
  { name = "Prague", country = "Czechia", km = 720, hotel = 105 },
  { name = "Vienna", country = "Austria", km = 920, hotel = 130 },
  { name = "Warsaw", country = "Poland", km = 1160, hotel = 95 },
  { name = "Zurich", country = "Switzerland", km = 490, hotel = 210 },
}
local classes = { Economy = 1, Premium = 1.6, Business = 2.8 }
local defaults = {
  traveller = "", department = "Engineering", pin = "", tag = "", tag_color = "#2F80ED",
  depart = "2027-01-18", ["return"] = "2027-01-21", depart_time = "08:30:00",
  transport = "Train", class = "Economy", hotel = true, insurance = false, urgent = false, budget = 1500,
}

local destination = nil
local draft = nil
local submitted = {}
local next_number = 1041

-- A control's value, or its starting value before the first render has drawn it.
local function get(id)
  local value = ui.get(id)
  if value == nil then return defaults[id] end
  return value
end

local function city_named(name)
  for _, city in ipairs(cities) do
    if city.name == name then return city end
  end
end

local function matches(query)
  query = (query or ""):lower()
  local found = {}
  for _, city in ipairs(cities) do
    if query == "" or city.name:lower():find(query, 1, true) or city.country:lower():find(query, 1, true) then
      found[#found + 1] = city
    end
  end
  return found
end

-- Days since 1970 for an ISO date, so two picked dates give a number of nights.
local function day_number(iso)
  local y, m, d = tostring(iso):match("^(%d+)-(%d+)-(%d+)")
  if not y then return 0 end
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  if m <= 2 then y = y - 1 end
  local era = y // 400
  local yoe = y - era * 400
  local doy = (153 * ((m + 9) % 12) + 2) // 5 + d - 1
  return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end

local function short_date(iso)
  local months = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
  local _, m, d = tostring(iso):match("^(%d+)-(%d+)-(%d+)")
  if not m then return "?" end
  return tonumber(d) .. " " .. months[tonumber(m)]
end

-- The request as it stands, with an estimate and what the policy says about it.
local function request()
  local r = {}
  for id in pairs(defaults) do r[id] = get(id) end
  if ui.element("budget") then r.budget = ui.get("budget") end -- nil once drawn means the field is empty
  r.destination = city_named(destination)
  r.nights = day_number(r["return"]) - day_number(r.depart)
  local fare = 0
  if r.destination then
    local km = r.destination.km * 2
    if r.transport == "Train" then fare = km * 0.14
    elseif r.transport == "Flight" then fare = (90 + km * 0.09) * classes[r.class]
    else fare = km * 0.32 end
  end
  r.fare = math.floor(fare + 0.5)
  r.lodging = (r.hotel and r.destination) and r.destination.hotel * math.max(r.nights, 0) or 0
  r.cover = r.insurance and 25 or 0
  r.total = r.fare + r.lodging + r.cover
  r.problems, r.warnings = {}, {}
  if r.traveller == "" then r.problems[#r.problems + 1] = "Name the traveller" end
  if not r.destination then r.problems[#r.problems + 1] = "Pick a destination" end
  if r.nights < 0 then r.problems[#r.problems + 1] = "Return is before departure" end
  if not tostring(r.pin):match("^%d%d%d%d$") then r.problems[#r.problems + 1] = "Booking PIN is 4 digits" end
  if r.budget == nil then r.problems[#r.problems + 1] = "Enter a budget"
  elseif r.total > r.budget then r.warnings[#r.warnings + 1] = "Estimate is over budget" end
  if r.transport == "Flight" and r.destination and r.destination.km < 500 then
    r.warnings[#r.warnings + 1] = "Policy prefers rail under 500 km"
  end
  if r.transport == "Flight" and r.class == "Business" and not r.urgent then
    r.warnings[#r.warnings + 1] = "Business class needs an urgent trip"
  end
  if r.nights > 0 and not r.hotel then r.warnings[#r.warnings + 1] = "Overnight trip without a hotel" end
  return r
end

local function apply(values)
  for id, value in pairs(values) do
    if id == "destination" then destination = value else ui.set(id, value) end
  end
end

local function save_draft()
  local r = request()
  draft = { destination = destination }
  for id in pairs(defaults) do draft[id] = r[id] end
  ui.alert{ title = "Draft saved", message = "Restore it from More whenever you come back to it." }
end

local function clear_form()
  for id in pairs(defaults) do ui.set(id, nil) end
  ui.set("city_search", nil)
  destination = nil
  ui.focus("traveller")
end

local function submit()
  local r = request()
  if #r.problems > 0 then
    ui.alert{ title = "Not ready to submit", message = table.concat(r.problems, "\n") }
    return
  end
  table.insert(submitted, 1, { number = "TR-" .. next_number, who = r.traveller, city = r.destination.name,
    when = short_date(r.depart), total = r.total, color = r.tag_color, tag = r.tag })
  next_number = next_number + 1
  ui.alert{ title = "Request submitted", message = submitted[1].number .. " is waiting for approval." }
  clear_form()
end

local function city_row(city)
  local picked = city.name == destination
  return ui.hstack{ id = "city_" .. city.name, spacing = 8, padding_x = 8, padding_y = 4, corner_radius = 6,
    background = picked and "accent" or nil,
    on_tap = function() destination = city.name end,
    ui.image{ picked and "checkmark.circle.fill" or "mappin.circle", color = picked and "panel" or "ink3" },
    ui.text{ city.name, weight = "medium", color = picked and "panel" or nil },
    ui.text{ city.country, font = "caption", color = picked and "panel" or "ink3" },
    ui.spacer{},
    ui.text{ city.km .. " km", font = "caption", mono = true, color = picked and "panel" or "ink3" },
  }
end

local function form(r)
  local found = matches(ui.get("city_search"))
  local rows = {}
  for i = 1, math.min(#found, 5) do rows[i] = city_row(found[i]) end
  return ui.form{ style = "grouped", max_width = "fill", max_height = "fill",
    ui.section{ "Traveller",
      ui.labeled{ "Name", ui.textfield{ id = "traveller", placeholder = "Full name", autofocus = true } },
      ui.labeled{ "Department", ui.picker{ id = "department", value = defaults.department,
        options = { "Engineering", "Sales", "Research", "Operations" } } },
      ui.labeled{ "Booking PIN", ui.textfield{ id = "pin", secure = true, placeholder = "4 digits" } },
      ui.labeled{ "Tag", ui.textfield{ id = "tag", placeholder = "Project code" },
        ui.colorpicker{ id = "tag_color", value = defaults.tag_color, help = "Colour of the tag on the board" } },
    },
    ui.section{ "Destination", footer = #found > 5 and ("Showing 5 of " .. #found .. " cities") or nil,
      ui.textfield{ id = "city_search", style = "search", placeholder = "Search cities or countries",
        on_submit = function(text) local first = matches(text)[1]; if first then destination = first.name end end },
      #rows > 0 and ui.vstack{ spacing = 2, table.unpack(rows) } or ui.text{ "No city matches", color = "ink3" },
    },
    ui.section{ "Dates",
      ui.labeled{ "Depart", ui.datepicker{ id = "depart", value = defaults.depart, min = "2026-12-01" } },
      ui.labeled{ "Return", ui.datepicker{ id = "return", value = defaults["return"], min = r.depart } },
      ui.labeled{ "Departure time", ui.datepicker{ id = "depart_time", components = "time", style = "field",
        value = defaults.depart_time } },
    },
    ui.section{ "Getting there",
      ui.picker{ "Transport", id = "transport", style = "radio", value = defaults.transport,
        options = { "Train", "Flight", "Car" } },
      ui.picker{ "Class", id = "class", style = "inline", value = defaults.class,
        options = { "Economy", "Premium", "Business" }, disabled = r.transport ~= "Flight" },
    },
    ui.section{ "Extras", footer = "Insurance is a flat 25 per trip.",
      ui.toggle{ "Book a hotel", id = "hotel", style = "switch", value = defaults.hotel },
      ui.toggle{ "Travel insurance", id = "insurance", style = "checkbox", value = defaults.insurance },
      ui.labeled{ "Priority", ui.toggle{ "Urgent", id = "urgent", style = "button", value = defaults.urgent } },
      ui.labeled{ "Budget", ui.textfield{ id = "budget", format = "number", min = 0, max = 20000,
        value = defaults.budget } },
    },
  }
end

local function line(label, value)
  return ui.hstack{ spacing = 6, ui.text{ label, font = "caption", color = "ink3", width = 70 },
    ui.text{ value, truncate = "tail" } }
end

local function summary(r)
  local used = (r.budget and r.budget > 0) and r.total / r.budget or 0
  local travel = r.transport .. (r.transport == "Flight" and (", " .. r.class) or "")
  local issues = {}
  for _, text in ipairs(r.problems) do issues[#issues + 1] = ui.text{ text, symbol = "xmark.octagon", color = "bad" } end
  for _, text in ipairs(r.warnings) do issues[#issues + 1] = ui.text{ text, symbol = "exclamationmark.triangle", color = "warn" } end
  if #issues == 0 then issues[1] = ui.text{ "Within policy", symbol = "checkmark.seal", color = "ok" } end
  local history = {}
  for i, item in ipairs(submitted) do
    history[i] = ui.hstack{ spacing = 6,
      ui.shape{ "circle", color = item.color, width = 8, height = 8 },
      ui.text{ item.number, mono = true, font = "caption" },
      ui.text{ item.who .. " to " .. item.city .. ", " .. item.when, font = "caption", truncate = "tail" },
    }
  end
  return ui.scroll{ width = 300, max_height = "fill",
    ui.vstack{ padding = 16, spacing = 12, animation = "default",
      ui.groupbox{ "Summary", spacing = 6,
        ui.hstack{ spacing = 6,
          ui.shape{ "rounded", color = r.tag_color, width = 12, height = 12, corner_radius = 3 },
          ui.text{ r.tag ~= "" and r.tag or "Untagged", weight = "semibold" },
          ui.spacer{},
          r.urgent and ui.badge{ "Urgent", color = "bad" },
        },
        line("Traveller", r.traveller ~= "" and (r.traveller .. ", " .. r.department) or "-"),
        line("To", r.destination and (r.destination.name .. ", " .. r.destination.country) or "-"),
        line("Dates", short_date(r.depart) .. " to " .. short_date(r["return"]) .. " (" .. math.max(r.nights, 0)
          .. (r.nights == 1 and " night)" or " nights)")),
        line("Leaves", tostring(r.depart_time):sub(1, 5) .. " by " .. travel),
        line("PIN", #tostring(r.pin) > 0 and string.rep("•", #tostring(r.pin)) or "not set"),
      },
      ui.groupbox{ "Estimate", spacing = 6,
        line("Fare", tostring(r.fare)),
        line("Hotel", r.hotel and tostring(r.lodging) or "none"),
        line("Insurance", r.insurance and tostring(r.cover) or "none"),
        ui.divider{},
        line("Total", r.total .. " of " .. (r.budget and tostring(r.budget) or "?")),
        ui.gauge{ "Budget used", value = math.min(used, 1), current_value_label = math.floor(used * 100) .. "%",
          color = used > 1 and "bad" or (used > 0.85 and "warn" or "ok") },
      },
      ui.groupbox{ "Policy check", spacing = 4, table.unpack(issues) },
      #history > 0 and ui.groupbox{ "Submitted", spacing = 4, table.unpack(history) },
    },
  }
end

function render()
  local r = request()
  return ui.vstack{ scroll = false, spacing = 0,
    ui.hstack{ spacing = 10, padding = 10, background = "field",
      ui.image{ "airplane.departure", color = "accent" },
      ui.text{ "Travel request", font = "headline" },
      ui.spacer{},
      ui.controlgroup{ "Request", id = "actions",
        ui.button{ "Save draft", id = "save", symbol = "tray.and.arrow.down", on_tap = save_draft },
        ui.button{ "Submit", id = "submit", symbol = "paperplane", disabled = #r.problems > 0,
          confirm = { title = "Submit this request?", message = "Your manager is asked to approve " ..
            r.total .. " for this trip.", action = "Submit" }, on_tap = submit },
        ui.menu{ "More", id = "more",
          ui.button{ "Restore draft", id = "restore", disabled = draft == nil, on_tap = function() apply(draft) end },
          ui.button{ "Fill in a sample trip", id = "sample", on_tap = function()
            apply{ traveller = "Inès Duval", pin = "4821", tag = "ORB-7", tag_color = "#E2574C", destination = "Milan",
              transport = "Flight", class = "Premium", insurance = true, budget = 900 }
          end },
          ui.divider{},
          ui.button{ "Clear form", id = "clear", style = "destructive", confirm = "Clear every field?",
            on_tap = clear_form },
        },
      },
    },
    ui.divider{},
    ui.hstack{ spacing = 0, align = "top", max_height = "fill",
      form(r),
      ui.divider{},
      summary(r),
    },
  }
end
