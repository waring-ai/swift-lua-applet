-- A release dashboard: builds nested under their release trains in one table. Columns sort (the caption reads the
-- order back with ui.sort) and can be hidden or moved, several rows can be picked for the toolbar to act on, a
-- right-click on rows offers the same actions, and a double-click or Return opens a build in the side pane.

local trains = {
  { id = "t44", name = "4.4 Glacier", ships = "Feb 18", builds = {
    { id = "b931", version = "4.4.0", number = 931, channel = "Nightly", tests = 87.5, size = 152.4,
      author = "Mira", commit = "e41c0a7", note = "Rewrite sync engine" },
    { id = "b927", version = "4.4.0", number = 927, channel = "Nightly", tests = 93.1, size = 151.9,
      author = "Tomas", commit = "9bd22f1", note = "Widgets for the lock screen" },
  } },
  { id = "t43", name = "4.3 Fjord", ships = "Jan 14", builds = {
    { id = "b884", version = "4.3.0", number = 884, channel = "Beta", tests = 98.9, size = 148.2,
      author = "Ines", commit = "a1f9c3e", note = "Fix crash when offline" },
    { id = "b879", version = "4.3.0", number = 879, channel = "Beta", tests = 96.4, size = 148.0,
      author = "Mira", commit = "77e0b52", note = "Faster cold start" },
    { id = "b861", version = "4.3.0", number = 861, channel = "Nightly", tests = 99.2, size = 147.6,
      author = "Okafor", commit = "c03d9e8", note = "Localise settings" },
  } },
  { id = "t42", name = "4.2 Ember", ships = "Shipped Dec 2", builds = {
    { id = "b812", version = "4.2.1", number = 812, channel = "Stable", tests = 99.7, size = 144.8,
      author = "Ines", commit = "5f2a1bd", note = "Hotfix for receipts" },
    { id = "b790", version = "4.2.0", number = 790, channel = "Stable", tests = 99.1, size = 144.5,
      author = "Tomas", commit = "d8810ce", note = "Release candidate 2", held = true },
  } },
}
local steps = { Nightly = "Beta", Beta = "Stable" }
local rank = { Nightly = 1, Beta = 2, Stable = 3 }
local labels = { name = "Build", channel = "Channel", health = "Health", tests = "Tests", size = "Size", author = "Owner" }
local opened = nil
local log = { "Dashboard opened" }

local function note(text)
  log[#log + 1] = text
  if #log > 100 then table.remove(log, 1) end
end

local function count(n, word) return n .. " " .. word .. (n == 1 and "" or "s") end

local function health(tests)
  if tests >= 98 then return "Green" elseif tests >= 90 then return "Flaky" end
  return "Red"
end

local function label(build) return build.version .. " (" .. build.number .. ")" end

-- The builds behind a list of keys: a train's key stands for all of its builds, each build counted once.
local function resolve(keys)
  local list, seen = {}, {}
  for _, key in ipairs(keys or {}) do
    for _, train in ipairs(trains) do
      for _, build in ipairs(train.builds) do
        if (key == train.id or key == build.id) and not seen[build.id] then
          seen[build.id] = true
          list[#list + 1] = build
        end
      end
    end
  end
  return list
end

local function find(key)
  return resolve({ key })[1], key
end

local function promote(keys)
  local moved, blocked = 0, 0
  for _, build in ipairs(resolve(keys)) do
    local next = steps[build.channel]
    if build.held or health(build.tests) == "Red" or not next then
      blocked = blocked + 1
    else
      build.channel = next
      moved = moved + 1
      note("Promoted " .. label(build) .. " to " .. next)
    end
  end
  if blocked > 0 then note(count(blocked, "build") .. " held, failing or already stable: left where they were") end
end

local function allHeld(builds)
  if #builds == 0 then return false end
  for _, build in ipairs(builds) do
    if not build.held then return false end
  end
  return true
end

local function toggleHold(keys)
  local builds = resolve(keys)
  local hold = not allHeld(builds)
  for _, build in ipairs(builds) do
    build.held = hold
    note((hold and "Held " or "Released ") .. label(build))
  end
end

local function rerun(keys)
  for _, build in ipairs(resolve(keys)) do
    build.tests = math.min(100, math.floor((build.tests + math.random() * 6) * 10 + 0.5) / 10)
    note("Reran tests on " .. label(build) .. ": " .. build.tests .. "% passed")
  end
end

local function discard(keys)
  local gone = {}
  for _, build in ipairs(resolve(keys)) do gone[build.id] = true end
  for _, train in ipairs(trains) do
    for index = #train.builds, 1, -1 do
      local build = train.builds[index]
      if gone[build.id] then
        table.remove(train.builds, index)
        note("Discarded " .. label(build))
      end
    end
  end
  if opened and not find(opened) then opened = nil end
  ui.set("builds", {})
end

local function open(keys)
  local key = type(keys) == "table" and keys[1] or keys
  local build = key and find(key)
  if build then
    opened = build.id
  else
    for _, train in ipairs(trains) do
      if train.id == key then note(train.name .. " is a train: open one of its builds") end
    end
  end
end

-- The table's rows: one per train, its builds nested under it in the "builds" field.
local function rows()
  local list = {}
  for _, train in ipairs(trains) do
    local children, total, furthest, worst = {}, 0, nil, "Green"
    for _, build in ipairs(train.builds) do
      local state = health(build.tests)
      children[#children + 1] = { id = build.id, name = label(build), detail = build.note,
        channel = build.held and "Held" or build.channel, health = state, tests = build.tests,
        size = build.size, author = build.author, commit = build.commit }
      total = total + build.tests
      if not build.held and (not furthest or rank[build.channel] > rank[furthest]) then furthest = build.channel end
      if state == "Red" or (state == "Flaky" and worst == "Green") then worst = state end
    end
    list[#list + 1] = { id = train.id, name = train.name,
      detail = train.ships .. " · " .. count(#train.builds, "build"), channel = furthest or "Held",
      health = #children > 0 and worst or nil,
      tests = #children > 0 and math.floor(total / #children * 10 + 0.5) / 10 or nil,
      author = "Release", builds = children }
  end
  return list
end

local function toolbar(picked)
  local builds = resolve(picked)
  local none = #builds == 0
  return ui.hstack{ spacing = 8, padding = 8, control_size = "small", background = "field",
    ui.image{ "tram.fill", color = "accent" },
    ui.text{ "Release trains", font = "headline" },
    ui.spacer{},
    ui.button{ "Promote", symbol = "arrow.up.circle", id = "promote", style = "prominent", disabled = none,
      shortcut = "cmd+return",
      help = "Move the picked builds one channel closer to Stable (Command-Return)", on_tap = function() promote(picked) end },
    ui.button{ allHeld(builds) and "Release" or "Hold", symbol = "pause.circle", id = "hold", disabled = none,
      shortcut = "cmd+shift+h", help = "Hold or release the picked builds (Command-Shift-H)",
      on_tap = function() toggleHold(picked) end },
    ui.button{ "Rerun tests", symbol = "arrow.clockwise", id = "rerun", disabled = none, shortcut = "cmd+r",
      help = "Run the test suite again (Command-R)", on_tap = function() rerun(picked) end },
    ui.button{ "Discard", symbol = "trash", id = "discard", style = "destructive", disabled = none, shortcut = "cmd+delete",
      confirm = { title = "Discard " .. count(#builds, "build") .. "?", message = "Testers lose access to them.",
        action = "Discard" },
      on_tap = function() discard(picked) end },
    ui.button{ "Deselect", id = "deselect", disabled = #picked == 0, shortcut = "escape", on_tap = function() ui.set("builds", {}) end },
  }
end

local function caption(picked)
  local sort = ui.sort("builds")
  local order = sort and ("Sorted by " .. (labels[sort.field] or sort.field) .. (sort.ascending and ", ascending"
    or ", descending")) or "Unsorted"
  local total = 0
  for _, train in ipairs(trains) do total = total + #train.builds end
  return ui.text{ order .. " · " .. #picked .. " picked · " .. count(total, "build") .. " in " .. count(#trains, "train"),
    id = "caption", font = "caption", color = "ink2", padding_x = 8, padding_y = 4 }
end

local function detail()
  local build = opened and find(opened)
  if not build then
    return ui.vstack{ padding = 16, spacing = 6,
      ui.image{ "shippingbox", size = 28, color = "ink3" },
      ui.text{ "Double-click a build, or pick one and press Return, to see it here.", color = "ink2" },
    }
  end
  local state = health(build.tests)
  local tint = ({ Green = "ok", Flaky = "warn", Red = "bad" })[state]
  return ui.vstack{ padding = 16, spacing = 10, align = "leading",
    ui.hstack{ spacing = 6,
      ui.text{ label(build), font = "title", weight = "semibold" },
      ui.badge{ build.held and "Held" or build.channel, color = build.held and "warn" or "accent" },
    },
    ui.text{ build.note, color = "ink2" },
    ui.gauge{ "Tests passing", value = build.tests, max = 100, current_value_label = build.tests .. "%",
      style = "circular", color = tint },
    ui.form{
      ui.labeled{ "Health", value = state },
      ui.labeled{ "Owner", value = build.author },
      ui.labeled{ "Commit", value = build.commit },
      ui.labeled{ "Size", value = build.size .. " MB" },
    },
    ui.hstack{ spacing = 6, control_size = "small",
      ui.button{ "Promote", id = "detail_promote", disabled = build.held or not steps[build.channel],
        on_tap = function() promote({ build.id }) end },
      ui.button{ build.held and "Release" or "Hold", id = "detail_hold", on_tap = function() toggleHold({ build.id }) end },
      ui.button{ "Close", id = "detail_close", style = "plain", on_tap = function() opened = nil end },
    },
  }
end

function render()
  local picked = ui.get("builds") or {}
  return ui.vstack{ scroll = false, spacing = 0,
    toolbar(picked),
    ui.divider{},
    ui.hsplit{ max_height = "fill",
      ui.vsplit{ min_width = 460, ideal_width = 620,
        ui.vstack{ spacing = 0, min_height = 220,
          ui.table{ id = "builds", data = rows(), key = "id", children = "builds", selectable = "multiple",
            sortable = true, sort = "name", sort_order = "descending", customizable = true, max_height = "fill",
            empty = "No trains scheduled", on_open = open,
            row_menu = {
              ui.button{ "Open", id = "row_open", symbol = "sidebar.right", on_tap = open },
              ui.button{ "Promote", id = "row_promote", symbol = "arrow.up.circle", on_tap = promote },
              ui.button{ "Hold or release", id = "row_hold", symbol = "pause.circle", on_tap = toggleHold },
              ui.button{ "Rerun tests", id = "row_rerun", symbol = "arrow.clockwise", on_tap = rerun },
              ui.divider{},
              ui.button{ "Discard", id = "row_discard", symbol = "trash", style = "destructive", on_tap = discard,
                confirm = { title = "Discard these builds?", message = "Testers lose access to them.", action = "Discard" } },
            },
            ui.column{ "Build", field = "name", subtitle = "detail" },
            ui.column{ "Channel", field = "channel", style = "badge", width = 80,
              colors = { Nightly = "ink3", Beta = "accent", Stable = "ok", Held = "warn" } },
            ui.column{ "Health", field = "health", width = 64, colors = { Green = "ok", Flaky = "warn", Red = "bad" } },
            ui.column{ "Tests", field = "tests", width = 56 },
            ui.column{ "Size", field = "size", width = 56 },
            ui.column{ "Owner", field = "author", width = 70 },
            ui.column{ "Commit", field = "commit", width = 70, mono = true, color = "ink2", sortable = false },
          },
          caption(picked),
        },
        ui.scroll{ anchor = "bottom", min_height = 80, padding = 8,
          ui.lines{ data = log, mono = true, size = 11, selectable = true },
        },
      },
      ui.vstack{ min_width = 220, ideal_width = 260, detail() },
    },
  }
end
