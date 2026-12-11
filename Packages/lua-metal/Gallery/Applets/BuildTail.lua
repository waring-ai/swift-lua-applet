-- A CI log viewer for one build. A timer stands in for the runner: it streams each step's output into a log
-- that follows the newest line and grows past five thousand lines. Step cards sit in a lazy stack that animates
-- as their status changes; hovering a card highlights it and tapping it jumps the log to that step. A failure
-- banner slides in with a button that scrolls to the first error, and the build can be paused or run again.

local modules = { "Ledger", "Accounts", "Sync", "Reports", "Storage", "Currency" }
local nouns = { "Journal", "Balance", "Invoice", "Payee", "Budget", "Ticker", "Reconciler", "Snapshot", "Rate" }
local suffixes = { "", "Store", "View", "Parser", "Cache", "Formatter", "+Codable" }
local verbs = { "Rounds", "Settles", "Merges", "Rejects", "Imports", "Exports", "Splits", "Caches" }

local seed = 1
local function pick(list)
  seed = (seed * 1103515245 + 12345) % 2147483648
  return list[seed % #list + 1]
end
local function roll(n)
  seed = (seed * 1103515245 + 12345) % 2147483648
  return seed % n
end

local function source() return pick(modules) .. "/" .. pick(nouns) .. pick(suffixes) .. ".swift" end

-- Each step prints total lines, rate lines a second; line(step, n) makes its nth line.
local plan = {
  { id = "checkout", name = "Check out", total = 40, rate = 40, line = function(s, n)
    if n == s.total then return "HEAD is now at 9f3c2e1 Merge pull request #882 from fix/rounding" end
    return string.format("Receiving objects: %3d%% (%d/%d)", n * 100 // s.total, n * 37, s.total * 37) end },
  { id = "toolchain", name = "Set up toolchain", total = 120, rate = 60, line = function(s, n)
    return string.format("Downloading swift-6.2-RELEASE part %d/%d (%d KB)", n, s.total, 512 + roll(512)) end },
  { id = "cache", name = "Restore cache", total = 60, rate = 60, line = function(s, n)
    return string.format("Restored .build/checkouts/%s-kit from key spm-%08x", pick(nouns):lower(), roll(2147483647)) end },
  { id = "resolve", name = "Resolve packages", total = 180, rate = 90, line = function(s, n)
    if n % 2 == 1 then return "Fetching https://git.example.com/ledger/" .. pick(nouns):lower() .. "-kit.git" end
    return string.format("Computed version %d.%d.%d", 1 + roll(4), roll(12), roll(30)) end },
  { id = "compile", name = "Compile", total = 2400, rate = 200, line = function(s, n)
    if n % 97 == 0 then
      s.warnings = s.warnings + 1
      return "warning: " .. source() .. ":" .. (20 + roll(400)) .. ": 'round(_:)' is deprecated: use rounded(toPlaces:)"
    end
    return string.format("[%4d/%d] Compiling %s", n, s.total, source()) end },
  { id = "lint", name = "Lint", total = 300, rate = 150, line = function(s, n)
    return string.format("%s: %d rules passed", source(), 40 + roll(20)) end },
  { id = "tests", name = "Unit tests", total = 1800, rate = 150, line = function(s, n)
    local case = pick(modules) .. "Tests.test" .. pick(verbs) .. pick(nouns)
    if s.flaky and (n == 1137 or n == 1502) then
      local message = n == 1137 and "XCTAssertEqual failed: (\"10.05\") is not equal to (\"10.04\")"
        or "Asynchronous wait failed: exceeded timeout of 2 seconds"
      s.failures[#s.failures + 1] = { case = case, message = message, line = n }
      return string.format("error: Test Case '%s' failed (%.3f seconds): %s", case, roll(900) / 1000, message)
    end
    return string.format("Test Case '%s' passed (%.3f seconds)", case, roll(90) / 1000) end },
  { id = "ui_tests", name = "UI tests", total = 400, rate = 100, line = function(s, n)
    return string.format("UI Test '%s screen' passed on a simulated display (%.1f s)", pick(nouns), roll(40) / 10) end },
  { id = "package", name = "Package", total = 160, rate = 80, line = function(s, n)
    return "Adding .build/release/" .. pick(nouns) .. pick(suffixes) .. ".o to libLedger.a" end },
  { id = "upload", name = "Upload artifacts", total = 60, rate = 60, line = function(s, n)
    return string.format("Uploaded chunk %d/%d of ledger-core.zip", n, s.total) end },
}

local build = 4126
local steps, current, elapsed, paused, outcome
local selected, hovered = nil, nil

local function restart()
  build = build + 1
  seed = build * 7919
  steps, current, elapsed, paused, outcome = {}, 1, 0, false, nil
  selected = nil
  for i, p in ipairs(plan) do
    steps[i] = { id = p.id, name = p.name, total = p.total, rate = p.rate, make = p.line, status = "pending",
      lines = {}, warnings = 0, failures = {}, seconds = 0, flaky = build % 2 == 1 }
  end
end
restart()

local function finish(step)
  step.status = #step.failures > 0 and "failed" or "ok"
  if step.status == "failed" then
    outcome = "failed"
    for i = current + 1, #steps do steps[i].status = "skipped" end
    current = #steps + 1
  else
    current = current + 1
    if current > #steps then outcome = "passed" end
  end
end

local function tick()
  if paused or outcome then return end
  elapsed = elapsed + 1
  local step = steps[current]
  step.status = "running"
  step.seconds = step.seconds + 1
  for _ = 1, step.rate do
    local n = #step.lines + 1
    if n > step.total then break end
    step.lines[n] = step.make(step, n)
  end
  if #step.lines >= step.total then finish(step) end
end

function on_load()
  timer.every(1, tick)
end

local function select(step)
  selected = step.id
  if step.status ~= "pending" and step.status ~= "skipped" then ui.scroll_to("log_" .. step.id, "top") end
end

local function count(n)
  local text = tostring(n)
  while true do
    local spaced, k = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
    text = spaced
    if k == 0 then return text end
  end
end

local function totals()
  local lines, planned, failed = 0, 0, nil
  for _, step in ipairs(steps) do
    lines, planned = lines + #step.lines, planned + step.total
    if step.status == "failed" and not failed then failed = step end
  end
  return lines, planned, failed
end

local tint = { ok = "ok", failed = "bad", running = "accent", pending = "ink3", skipped = "ink3" }
local icons = { ok = "checkmark.circle.fill", failed = "xmark.octagon.fill", pending = "circle", skipped = "minus.circle" }

local function card(step)
  local chosen = selected == step.id
  local detail = ({ pending = "Waiting", skipped = "Skipped", running = "Running" })[step.status]
    or (count(#step.lines) .. " lines")
  return ui.hstack{ id = "step_" .. step.id, spacing = 8, padding = 8, corner_radius = 6,
    background = chosen and "field" or (hovered == step.id and "panel" or nil),
    border = chosen and "accent" or nil,
    opacity = (step.status == "pending" or step.status == "skipped") and 0.55 or 1,
    on_tap = function() select(step) end,
    on_hover = function(inside)
      if inside then hovered = step.id elseif hovered == step.id then hovered = nil end
    end,
    step.status == "running" and ui.progress{ style = "circular", control_size = "small" }
      or ui.image{ icons[step.status], color = tint[step.status], size = 15 },
    ui.vstack{ spacing = 2, align = "leading",
      ui.text{ step.name, weight = "medium" },
      ui.text{ detail, font = "caption", color = "ink2" },
    },
    ui.spacer{},
    step.warnings > 0 and ui.badge{ step.warnings .. " warnings", color = "warn" },
    #step.failures > 0 and ui.badge{ #step.failures .. " failed", color = "bad" },
    ui.text{ step.seconds > 0 and (step.seconds .. "s") or "", font = "caption", mono = true, width = 32,
      align = "trailing" },
  }
end

local function failure_box(step)
  local rows = { ui.text{ #step.failures .. " tests failed in " .. step.name, weight = "semibold", color = "bad" } }
  for _, failure in ipairs(step.failures) do
    rows[#rows + 1] = ui.text{ failure.case .. " (line " .. failure.line .. ")", mono = true, size = 11 }
    rows[#rows + 1] = ui.text{ failure.message, font = "caption", color = "ink2" }
  end
  return ui.vstack{ id = "err_" .. step.id, transition = "opacity", spacing = 4, padding = 10, align = "leading",
    background = "field", border = "bad", corner_radius = 6, table.unpack(rows) }
end

local function log_section(step)
  if step.status == "pending" or step.status == "skipped" then return false end
  return ui.vstack{ id = "log_" .. step.id, spacing = 4, align = "leading",
    ui.text{ "▸ " .. step.name, mono = true, weight = "semibold", color = tint[step.status] },
    ui.lines{ data = step.lines, mono = true, size = 11, wrap = false },
    step.status == "failed" and failure_box(step),
  }
end

local function banner(failed)
  if failed then
    return ui.hstack{ id = "banner_failed", transition = "slide", spacing = 8, padding = 10,
      background = "field", border = "bad",
      ui.image{ "exclamationmark.triangle.fill", color = "bad" },
      ui.text{ failed.name .. " failed: " .. #failed.failures .. " of " .. count(failed.total) .. " tests",
        weight = "semibold" },
      ui.spacer{},
      ui.button{ "Show step", on_tap = function()
        selected = failed.id
        ui.scroll_to("step_" .. failed.id, "center")
      end },
      ui.button{ "Show first error", style = "prominent", on_tap = function()
        selected = failed.id
        ui.scroll_to("err_" .. failed.id, "top")
      end },
    }
  end
  return outcome == "passed" and ui.hstack{ id = "banner_passed", transition = "slide", spacing = 8, padding = 10,
    background = "field", border = "ok",
    ui.image{ "checkmark.seal.fill", color = "ok" },
    ui.text{ "All " .. #steps .. " steps passed in " .. elapsed .. "s", weight = "semibold" },
  }
end

function render()
  local lines, planned, failed = totals()
  local state = outcome or (paused and "paused" or "running")
  local cards, sections = {}, {}
  for i, step in ipairs(steps) do
    cards[i] = card(step)
    sections[i] = log_section(step)
  end
  sections[#sections + 1] = ui.spacer{ id = "log_end", min = 1 }

  local status = "Hover a step for details"
  for _, step in ipairs(steps) do
    if step.id == hovered then
      status = step.name .. ": " .. count(#step.lines) .. " of " .. count(step.total) .. " lines, "
        .. step.warnings .. " warnings, " .. step.seconds .. "s"
    end
  end

  return ui.vstack{ scroll = false, spacing = 0,
    ui.hstack{ spacing = 10, padding = 10, background = "field", control_size = "small",
      ui.image{ "hammer.fill", color = "accent" },
      ui.text{ "ledger-core #" .. build, font = "headline" },
      ui.badge{ state, color = ({ failed = "bad", passed = "ok", paused = "warn" })[state] or "accent" },
      ui.progress{ value = lines / planned, width = 140, color = failed and "bad" or "accent" },
      ui.text{ elapsed .. "s", mono = true, font = "caption" },
      ui.spacer{},
      ui.toggle{ "Pause", id = "pause", style = "button", value = paused, disabled = outcome ~= nil,
        on_change = function(value) paused = value end },
      ui.button{ "Follow", symbol = "arrow.down.to.line", help = "Jump to the newest line",
        on_tap = function() ui.scroll_to("log_end", "bottom") end },
      ui.button{ "Run again", symbol = "arrow.clockwise", on_tap = restart, shortcut = "cmd+r" },
    },
    banner(failed),
    ui.divider{},
    ui.hsplit{ max_height = "fill",
      ui.scroll{ id = "steps", min_width = 240, ideal_width = 300, max_width = 380, padding = 8,
        ui.vstack{ lazy = true, spacing = 4, animation = "spring", table.unpack(cards) },
      },
      ui.scroll{ id = "log", anchor = "bottom", min_width = 360, padding = 10, table.unpack(sections) },
    },
    ui.divider{},
    ui.hstack{ padding_x = 10, padding_y = 6, spacing = 12,
      ui.text{ status, font = "caption", color = "ink2" },
      ui.spacer{},
      ui.text{ count(lines) .. " log lines", font = "caption", mono = true },
    },
  }
end
