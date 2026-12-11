-- A service status wall: a header whose gradient follows the worst status, cards on a material surface with status
-- dots, coloured symbols, latency gauges and a history strip, Markdown descriptions, and an incident log where
-- resolved items are struck through. A timer stands in for health checks: statuses drift, degraded services pulse,
-- and a radio symbol animates while a check runs.

local LABEL = { ok = "Operational", degraded = "Degraded", outage = "Outage", checking = "Checking",
  maintenance = "Maintenance" }
local COLOR = { ok = "ok", degraded = "warn", outage = "bad", checking = "accent", maintenance = "ink3" }
local STAGE = {
  investigating = { symbol = "magnifyingglass", color = "bad" },
  identified = { symbol = "scope", color = "warn" },
  monitoring = { symbol = "eye", color = "accent" },
  resolved = { symbol = "checkmark.circle", color = "ok" },
}
local SWEEP = 8 -- ticks between automatic sweeps
local TICK = 2  -- seconds per tick

local services = {
  { id = "api", name = "Public API", region = "us-east-1 / edge-gateway-primary", base = 80, health = 0.95,
    uptime = 99.98, about = "Serves the **REST** and `GraphQL` endpoints every client talks to." },
  { id = "auth", name = "Authentication and single sign-on", region = "eu-west-2 / identity-federation-cluster-b",
    base = 110, health = 0.9, uptime = 99.95,
    about = "Issues sessions and tokens. *Every* other service depends on it, so an outage here cascades." },
  { id = "pay", name = "Payments", region = "us-west-2 / ledger-writer-active-active-replica-03", base = 140,
    health = 0.55, uptime = 99.71,
    about = "Authorises cards and writes the ledger. Latency above `300 ms` times out checkout." },
  { id = "search", name = "Search indexing", region = "eu-central-1 / indexer-pool", base = 60, health = 0.85,
    uptime = 99.93, about = "Keeps the catalogue index **fresh**; results may lag a few minutes when degraded." },
  { id = "media", name = "Media transcoding pipeline for uploaded video", region = "ap-south-1 / transcode-gpu-fleet",
    base = 220, health = 0.8, uptime = 99.9, status = "maintenance",
    about = "Converts uploads to streaming formats. ~~Legacy encoder~~ replaced during tonight's window." },
  { id = "mail", name = "Notifications", region = "us-east-2 / push-and-email-fanout", base = 95, health = 0.3,
    uptime = 99.42, about = "Sends push and email. Messages queue, so nothing is *lost* during an outage." },
}

local clock = 14 * 60 + 2 -- minutes since midnight on the made-up day
local tick, paused, selected, show_resolved = 0, false, "pay", false

local function now() return string.format("%02d:%02d", clock // 60 % 24, clock % 60) end

local incidents = {
  { id = 1, service = "auth", title = "SSO redirect loop for some tenants", stage = "resolved", opened = "11:40" },
  { id = 2, service = "pay", title = "Elevated card authorisation latency", stage = "identified", opened = "13:51" },
  { id = 3, service = "mail", title = "Push notifications delayed", stage = "investigating", opened = "13:58" },
}

local function open_incident(id)
  for _, incident in ipairs(incidents) do
    if incident.service == id and incident.stage ~= "resolved" then return incident end
  end
end

local function service(id)
  for _, s in ipairs(services) do if s.id == id then return s end end
end

local function remember(s, status)
  s.history[#s.history + 1] = status
  if #s.history > 16 then table.remove(s.history, 1) end
end

-- Each service starts with a short made-up history, and a status from its health unless it is in maintenance.
for _, s in ipairs(services) do
  s.history = {}
  for i = 1, 12 do
    remember(s, s.status == "maintenance" and (i > 9 and "maintenance" or "ok")
      or (s.health < 0.4 and i > 10 and "outage") or (s.health < 0.7 and i > 7 and "degraded") or "ok")
  end
  s.status = s.status or s.history[#s.history]
  s.latency = math.floor(s.base * (2.6 - 2 * s.health))
end

-- A finished check: the status follows health, the uptime moves, and incidents open or move to monitoring.
local function settle(s)
  local status = s.health > 0.7 and "ok" or (s.health > 0.4 and "degraded" or "outage")
  s.status = status
  s.uptime = math.max(99, math.min(100, s.uptime + ({ ok = 0.004, degraded = -0.01, outage = -0.03 })[status]))
  remember(s, status)
  local open = open_incident(s.id)
  if status ~= "ok" and not open then
    incidents[#incidents + 1] = { id = #incidents + 1, service = s.id, stage = "investigating", opened = now(),
      title = s.name .. (status == "outage" and " unavailable" or " responding slowly") }
  elseif status == "ok" and open and open.stage ~= "monitoring" then
    open.stage = "monitoring"
  end
end

local function check(s)
  if s.status == "maintenance" then remember(s, "maintenance") return end
  if s.status ~= "checking" then s.status, s.done = "checking", tick + 1 end
end

local function worst()
  local rank, found = { ok = 1, degraded = 2, outage = 3 }, "ok"
  for _, s in ipairs(services) do
    local last = s.status == "checking" and s.history[#s.history] or s.status
    if rank[last] and rank[last] > rank[found] then found = last end
  end
  return found
end

function on_load()
  timer.every(TICK, function()
    if paused then return end
    tick, clock = tick + 1, clock + 1
    for _, s in ipairs(services) do
      if s.status ~= "maintenance" then
        s.health = math.max(0.15, math.min(1, s.health + (math.random() - 0.45) * 0.16))
        s.latency = math.floor(s.base * (2.6 - 2 * s.health) + math.random(0, 15))
      end
      if s.status == "checking" and tick >= s.done then settle(s) end
    end
    if tick % SWEEP == 0 then for _, s in ipairs(services) do check(s) end end
  end)
end

local function status_symbol(s)
  if s.status == "checking" then
    return ui.image{ "antenna.radiowaves.left.and.right", size = 16, rendering = "hierarchical", color = "accent",
      effect = "variable_color", help = "Checking" }
  elseif s.status == "maintenance" then
    return ui.image{ "wrench.and.screwdriver.fill", size = 16, rendering = "hierarchical", color = "ink3" }
  elseif s.status == "degraded" then
    return ui.image{ "exclamationmark.triangle.fill", size = 16, rendering = "palette", colors = { "#1F1705", "warn" },
      effect = "pulse", help = "Degraded" }
  elseif s.status == "outage" then
    return ui.image{ "xmark.octagon.fill", size = 16, rendering = "multicolor", help = "Outage" }
  end
  return ui.image{ "checkmark.circle.fill", size = 16, rendering = "palette", colors = { "#FFFFFF", "ok" } }
end

-- One bar per sweep, oldest on the left.
local function history(s)
  local bars = { spacing = 2 }
  for i, status in ipairs(s.history) do
    bars[i] = ui.shape{ "rounded", corner_radius = 2, width = 7, height = 16, color = COLOR[status],
      help = LABEL[status] }
  end
  return ui.hstack(bars)
end

local function card(s)
  local picked = s.id == selected
  local level = s.latency > 300 and "bad" or (s.latency > 180 and "warn" or "ok")
  return ui.vstack{ id = "card_" .. s.id, spacing = 8, padding = 12, corner_radius = 10, background = "thin_material",
    border = picked and "accent" or "line", border_width = picked and 2 or 1, max_width = "fill",
    on_tap = function() selected = s.id end,
    ui.hstack{ spacing = 8,
      ui.shape{ "circle", color = COLOR[s.status], width = 10, height = 10 },
      ui.text{ s.name, font = "headline", truncate = "tail", max_width = "fill", help = s.name },
      status_symbol(s),
    },
    ui.text{ s.region, font = "caption", mono = true, color = "ink3", truncate = "middle", help = s.region },
    s.status == "maintenance"
      and ui.text{ "Scheduled maintenance until 16:00", italic = true, font = "caption", color = "ink2" }
      or ui.gauge{ "Latency", value = math.min(s.latency, 500), min = 0, max = 500, style = "linear", color = level,
        current_value_label = s.latency .. " ms", min_label = "0", max_label = "500" },
    ui.hstack{ spacing = 8, history(s), ui.spacer{},
      ui.text{ LABEL[s.status], font = "caption", weight = "medium", color = COLOR[s.status] } },
  }
end

local function detail()
  local s = service(selected) or services[1]
  local budget = math.max(0, math.min(1, (s.uptime - 99.5) / 0.5))
  local maintenance = s.status == "maintenance"
  return ui.vstack{ width = 260, spacing = 12, padding = 16, corner_radius = 12, background = "material", shadow = 4,
    ui.hstack{ spacing = 10,
      ui.image{ "server.rack", size = 28, rendering = "palette", colors = { COLOR[s.status], "ink2", "ink3" } },
      ui.text{ s.name, font = "title", weight = "semibold", lines = 2, truncate = "tail" },
    },
    ui.text{ s.about, markdown = true, color = "ink2" },
    ui.hstack{ spacing = 16,
      ui.gauge{ "Budget", value = budget, style = "circular", current_value_label = math.floor(budget * 100) .. "%",
        color = budget < 0.25 and "bad" or (budget < 0.6 and "warn" or "ok"), help = "Error budget against 99.5%" },
      ui.vstack{ align = "leading", spacing = 4,
        ui.text{ string.format("%.2f%% uptime", s.uptime), symbol = "chart.line.uptrend.xyaxis", font = "caption" },
        ui.text{ s.latency .. " ms median", symbol = "timer", font = "caption" },
        ui.text{ LABEL[s.status], symbol = "circle.fill", font = "caption", color = COLOR[s.status] },
      },
    },
    ui.hstack{ spacing = 8, control_size = "small",
      ui.button{ "Check now", id = "check_one", symbol = "arrow.clockwise", disabled = maintenance or paused,
        on_tap = function() check(s) end },
      ui.button{ maintenance and "End maintenance" or "Maintenance", id = "maintenance", symbol = "wrench",
        on_tap = function()
          if maintenance then s.status, s.done = "checking", tick + 1 else s.status = "maintenance" end
        end },
    },
  }
end

local function incident_row(incident)
  local resolved = incident.stage == "resolved"
  local stage = STAGE[incident.stage]
  return ui.hstack{ spacing = 8,
    ui.text{ incident.opened, mono = true, font = "caption", color = "ink3" },
    ui.text{ incident.title, symbol = stage.symbol, max_width = "fill", truncate = "tail",
      italic = incident.stage == "investigating", strikethrough = resolved, color = resolved and "ink3" or "ink" },
    ui.badge{ incident.stage, color = stage.color },
    not resolved and ui.button{ "Resolve", id = "resolve_" .. incident.id, control_size = "small",
      on_tap = function() incident.stage = "resolved" end },
  }
end

local function incident_log()
  local rows, hidden = { spacing = 6, padding = 12, corner_radius = 10, background = "ultra_thin_material",
    border = "line" }, 0
  for i = #incidents, 1, -1 do
    local incident = incidents[i]
    if show_resolved or incident.stage ~= "resolved" then rows[#rows + 1] = incident_row(incident)
    else hidden = hidden + 1 end
  end
  table.insert(rows, 1, ui.hstack{
    ui.text{ "Incidents", font = "headline" }, ui.spacer{},
    ui.text{ show_resolved and "Hide resolved" or ("Show resolved (" .. hidden .. ")"), id = "toggle_resolved",
      underline = true, color = "accent", font = "caption", on_tap = function() show_resolved = not show_resolved end },
  })
  if #rows == 1 then rows[2] = ui.text{ "No open incidents", italic = true, color = "ink3" } end
  return ui.vstack(rows)
end

local function header()
  local state = worst()
  local fills = {
    ok = { "#14532D", "#0B1F14", direction = "diagonal" },
    degraded = { "#6B4E00", "#1F1705", direction = "diagonal" },
    outage = { "#7F1D1D", "#1F0A0A", direction = "diagonal" },
  }
  local seal = { ok = "checkmark.seal.fill", degraded = "exclamationmark.triangle.fill", outage = "xmark.octagon.fill" }
  local up, total, open, uptime, checking = 0, #services, 0, 0, false
  for _, s in ipairs(services) do
    if s.status == "ok" then up = up + 1 end
    if s.status == "checking" then checking = true end
    uptime = uptime + s.uptime / total
  end
  for _, incident in ipairs(incidents) do if incident.stage ~= "resolved" then open = open + 1 end end
  local left = (SWEEP - tick % SWEEP) * TICK
  return ui.hstack{ spacing = 16, padding = 16, corner_radius = 12, background = fills[state], shadow = 6,
    ui.image{ seal[state], size = 40, rendering = "multicolor" },
    ui.vstack{ align = "leading", spacing = 6, max_width = "fill",
      ui.text{ "Northwind Cloud status", font = "title", weight = "bold", color = "#FFFFFF" },
      ui.text{ string.format("**%d of %d** operational · %d open incident%s · updated `%s`", up, total, open,
        open == 1 and "" or "s", now()), markdown = true, color = "#D8E0E8" },
      ui.hstack{ spacing = 8,
        ui.progress{ paused and "Checks paused" or ("Next sweep in " .. left .. " s"), max_width = 260,
          value = paused and 0 or 1 - left / (SWEEP * TICK), style = "linear", color = "#FFFFFF" },
        checking and ui.progress{ style = "circular", control_size = "small", help = "Checks running" },
      },
    },
    ui.gauge{ "Uptime", value = uptime, min = 99, max = 100, style = "circular", color = "#FFFFFF",
      current_value_label = string.format("%.2f", uptime), min_label = "99", max_label = "100" },
  }
end

local function legend()
  -- Fills the rest of the toolbar and wraps onto a second line when the window is narrow.
  local items = { spacing = 12, line_spacing = 4, align = "trailing", max_width = "fill" }
  for _, key in ipairs({ "ok", "degraded", "outage", "checking", "maintenance" }) do
    items[#items + 1] = ui.hstack{ spacing = 4, ui.shape{ "circle", color = COLOR[key], width = 8, height = 8 },
      ui.text{ LABEL[key], font = "caption", color = "ink2" } }
  end
  return ui.flow(items)
end

function render()
  -- As many columns of cards as the width beside the detail panel holds.
  local cards = { min_column_width = 240, spacing = 12, max_width = "fill" }
  for i, s in ipairs(services) do cards[i] = card(s) end
  return ui.vstack{ padding = 16, spacing = 14,
    header(),
    ui.hstack{ spacing = 8, control_size = "small",
      ui.button{ "Check all", id = "check_all", symbol = "arrow.triangle.2.circlepath", style = "prominent",
        disabled = paused, on_tap = function() for _, s in ipairs(services) do check(s) end end },
      ui.button{ paused and "Resume" or "Pause", id = "pause", symbol = paused and "play.fill" or "pause.fill",
        on_tap = function() paused = not paused end },
      legend(),
    },
    ui.hstack{ spacing = 14, align = "top", ui.grid(cards), detail() },
    incident_log(),
    ui.text{ "Checks run from three regions every " .. SWEEP * TICK .. " seconds. Latency is the median of the last "
      .. "sweep and the strip under each card shows one bar per sweep, oldest first. All data here is made up.",
      font = "caption", color = "ink3", text_align = "center", max_width = "fill", align = "center" },
  }
end
