-- A support inbox for triaging tickets: right-click a card to assign, snooze or close it, with a question before
-- anything is closed and an alert when a ticket is still blocked. The toolbar and the Ticket menu have keyboard
-- shortcuts, Command-F puts the keyboard in the search field, and the reply popover opens with its editor focused.

local me = "Dana"
local agents = { "Dana", "Marco", "Priya" }
local snoozes = { { label = "1 hour", until_text = "in 1 hour" }, { label = "Tomorrow", until_text = "tomorrow 9:00" },
  { label = "Next week", until_text = "Monday 9:00" } }

local tickets = {
  { id = "4102", subject = "Charged twice for the annual plan", customer = "Ines Duarte", priority = "Urgent",
    status = "open", age = "12m", blocker = "Refund R-881 is still waiting on billing.",
    thread = { { from = "Ines Duarte", text = "My card shows two charges of $240 from this morning." } } },
  { id = "4099", subject = "Export to CSV drops the last row", customer = "Halvard Lien", priority = "High",
    status = "open", age = "1h", assignee = "Marco",
    thread = { { from = "Halvard Lien", text = "Every export is one row short. 41 rows on screen, 40 in the file." } } },
  { id = "4097", subject = "How do I add a second admin?", customer = "Ade Okafor", priority = "Low",
    status = "open", age = "2h", resolved = true,
    thread = { { from = "Ade Okafor", text = "Our office manager needs admin rights too." },
      { from = "Priya", text = "Settings > Team > Invite, then pick the Admin role." },
      { from = "Ade Okafor", text = "Found it, thanks!" } } },
  { id = "4093", subject = "Dark mode resets after every update", customer = "Mei Tanaka", priority = "Normal",
    status = "open", age = "5h", assignee = "Priya", resolved = true,
    thread = { { from = "Mei Tanaka", text = "I keep having to turn dark mode back on." },
      { from = "Priya", text = "Fixed in 3.4.1, out today." } } },
  { id = "4088", subject = "SSO login loops back to the start page", customer = "Northwind Ltd", priority = "Urgent",
    status = "open", age = "1d", assignee = "Marco", blocker = "Linked bug ENG-412 is not fixed yet.",
    thread = { { from = "Northwind Ltd", text = "None of our staff can sign in through Okta since Tuesday." } } },
  { id = "4080", subject = "Invoice needs our VAT number", customer = "Bram Visser", priority = "Normal",
    status = "snoozed", age = "2d", assignee = "Dana", snoozed_until = "tomorrow 9:00",
    thread = { { from = "Bram Visser", text = "Could the March invoice show NL8530.12.345.B01?" } } },
}
local selected = "4102"
local activity = "Inbox loaded"

local priority_colors = { Urgent = "bad", High = "warn", Normal = "accent", Low = "ink3" }

local function find(id)
  for _, t in ipairs(tickets) do if t.id == id then return t end end
end

-- The tickets in the chosen view whose subject or customer matches the search.
local function visible()
  local view = ui.get("view") or "open"
  local query = string.lower(ui.get("search") or "")
  local list = {}
  for _, t in ipairs(tickets) do
    local text = string.lower(t.subject .. " " .. t.customer .. " #" .. t.id)
    if t.status == view and (query == "" or string.find(text, query, 1, true)) then list[#list + 1] = t end
  end
  return list
end

local function count(status)
  local n = 0
  for _, t in ipairs(tickets) do if t.status == status then n = n + 1 end end
  return n
end

local function closable_resolved()
  local list = {}
  for _, t in ipairs(tickets) do
    if t.status == "open" and t.resolved and not t.blocker then list[#list + 1] = t end
  end
  return list
end

-- After the view or the search changes, show the first ticket that is left unless the picked one still shows.
local function pick_first()
  local list = visible()
  for _, t in ipairs(list) do if t.id == selected then return end end
  selected = list[1] and list[1].id or selected
end

local function step(by)
  local list = visible()
  if #list == 0 then return end
  local at = 0
  for i, t in ipairs(list) do if t.id == selected then at = i end end
  at = math.max(1, math.min(#list, at + by))
  selected = list[at].id
  ui.scroll_to("card_" .. selected)
end

-- Actions on one ticket, shared by the cards' context menus and the toolbar's Ticket menu.
local function assign(t, who)
  t.assignee = who
  activity = who and ("#" .. t.id .. " assigned to " .. who) or ("#" .. t.id .. " unassigned")
end

local function snooze(t, choice)
  t.status, t.snoozed_until = "snoozed", choice.until_text
  activity = "#" .. t.id .. " snoozed until " .. choice.until_text
end

local function wake(t)
  t.status, t.snoozed_until = "open", nil
  activity = "#" .. t.id .. " is back in the inbox"
end

local function close(t)
  if t.blocker then
    ui.alert{ title = "#" .. t.id .. " can't be closed yet", message = t.blocker }
    return
  end
  t.status = "closed"
  activity = "Closed #" .. t.id
end

local function close_confirm(t)
  if t.blocker then return nil end -- a blocked ticket explains itself with an alert instead of asking
  return { title = "Close #" .. t.id .. "?", message = t.customer .. " gets a satisfaction survey.",
    action = "Close Ticket" }
end

local function open_reply()
  ui.set("reply", true)
  ui.focus("reply_text")
end

local function send_reply()
  local t = find(selected)
  local text = ui.get("reply_text") or ""
  if t == nil then return end
  if string.match(text, "^%s*$") then
    ui.focus("reply_text") -- nothing written yet: keep the keyboard in the editor
    return
  end
  t.thread[#t.thread + 1] = { from = me .. " (you)", text = text }
  t.assignee = t.assignee or me
  activity = "Replied to " .. t.customer
  ui.set("reply_text", "")
  ui.set("reply", false)
end

local function ticket_menu(t)
  local assign_items = {}
  for _, who in ipairs(agents) do
    assign_items[#assign_items + 1] = ui.button{ who, id = "assign_" .. t.id .. "_" .. who,
      symbol = t.assignee == who and "checkmark" or nil, on_tap = function() assign(t, who) end }
  end
  assign_items[#assign_items + 1] = ui.divider{}
  assign_items[#assign_items + 1] = ui.button{ "Unassign", on_tap = function() assign(t, nil) end }

  local snooze_items = {}
  for i, choice in ipairs(snoozes) do
    snooze_items[i] = ui.button{ choice.label, id = "snooze_" .. t.id .. "_" .. i,
      on_tap = function() snooze(t, choice) end }
  end

  return {
    t.status ~= "closed" and ui.button{ "Reply", symbol = "arrowshape.turn.up.left",
      on_tap = function() selected = t.id open_reply() end },
    ui.menu{ "Assign", symbol = "person.crop.circle", table.unpack(assign_items) },
    t.status == "open" and ui.menu{ "Snooze", symbol = "moon.zzz", table.unpack(snooze_items) },
    t.status == "snoozed" and ui.button{ "Wake Now", symbol = "sun.max", on_tap = function() wake(t) end },
    ui.divider{},
    t.status ~= "closed" and ui.button{ "Close", id = "close_" .. t.id, symbol = "checkmark.circle",
      style = "destructive", confirm = close_confirm(t), on_tap = function() close(t) end },
    t.status == "closed" and ui.button{ "Reopen", on_tap = function() wake(t) end },
  }
end

local function card(t)
  local picked = t.id == selected
  return ui.vstack{ id = "card_" .. t.id, spacing = 4, padding = 10, corner_radius = 8, border = "line",
    background = picked and "field" or nil, transition = "opacity",
    on_tap = function() selected = t.id end,
    context_menu = ticket_menu(t),
    ui.hstack{ spacing = 6,
      ui.badge{ t.priority, color = priority_colors[t.priority] },
      ui.text{ "#" .. t.id, font = "caption", mono = true, color = "ink2" },
      t.blocker and ui.image{ "lock.fill", size = 10, color = "warn", help = t.blocker },
      ui.spacer{},
      ui.text{ t.assignee or "Unassigned", font = "caption", color = t.assignee and "ink2" or "warn" },
    },
    ui.text{ t.subject, weight = picked and "semibold" or "regular", truncate = "tail" },
    ui.text{ t.customer .. " · " .. (t.snoozed_until and ("until " .. t.snoozed_until) or t.age), font = "caption",
      color = "ink3" },
  }
end

local function toolbar()
  local t = find(selected)
  local resolved = closable_resolved()
  local active = t ~= nil and t.status ~= "closed"
  return ui.hstack{ spacing = 8, padding = 8, control_size = "small", background = "field",
    ui.textfield{ "Search", id = "search", style = "search", placeholder = "Search tickets", width = 200,
      on_change = pick_first, on_submit = pick_first },
    ui.button{ "Find", id = "find", symbol = "magnifyingglass", shortcut = "cmd+f", help = "Search (Command-F)",
      on_tap = function() ui.focus("search") end },
    ui.picker{ "View", id = "view", style = "segmented", value = "open", on_change = pick_first, options = {
      { value = "open", label = "Open " .. count("open") },
      { value = "snoozed", label = "Snoozed " .. count("snoozed") },
      { value = "closed", label = "Closed " .. count("closed") } } },
    ui.spacer{},
    ui.button{ "Previous", symbol = "chevron.up", shortcut = "cmd+[", on_tap = function() step(-1) end },
    ui.button{ "Next", symbol = "chevron.down", shortcut = "cmd+]", on_tap = function() step(1) end },
    ui.button{ "Reply", id = "reply_button", symbol = "arrowshape.turn.up.left", shortcut = "cmd+r",
      disabled = not active, on_tap = open_reply },
    ui.menu{ "Ticket", symbol = "tray", disabled = not active,
      ui.button{ "Assign to Me", id = "assign_me", shortcut = "cmd+e",
        on_tap = function() if active then assign(t, me) end end },
      ui.button{ "Snooze Until Tomorrow", id = "snooze_selected", shortcut = "cmd+shift+s",
        on_tap = function() if active then snooze(t, snoozes[2]) end end },
      ui.divider{},
      ui.button{ "Close Ticket", id = "close_selected", style = "destructive", shortcut = "cmd+shift+k",
        confirm = active and close_confirm(t) or nil, on_tap = function() if active then close(t) end end },
    },
    ui.button{ "Close Resolved", id = "close_resolved", style = "destructive", disabled = #resolved == 0,
      confirm = { title = "Close " .. #resolved .. " resolved tickets?",
        message = "Each customer has confirmed the fix and gets a satisfaction survey.",
        action = "Close " .. #resolved },
      on_tap = function()
        for _, r in ipairs(resolved) do r.status = "closed" end
        activity = "Closed " .. #resolved .. " resolved tickets"
      end },
  }
end

local function detail()
  local t = find(selected)
  if t == nil then return ui.text{ "Pick a ticket", color = "ink3", padding = 16 } end
  local open = ui.get("reply")
  local messages = {}
  for i, m in ipairs(t.thread) do
    messages[i] = ui.vstack{ spacing = 2, padding = 10, corner_radius = 8,
      background = m.from == t.customer and "field" or "panel", border = "line",
      ui.text{ m.from, font = "caption", weight = "semibold", color = m.from == t.customer and "ink2" or "accent" },
      ui.text{ m.text, selectable = true },
    }
  end
  return ui.vstack{ spacing = 10, padding = 16, animation = "default",
    ui.hstack{ spacing = 8,
      ui.text{ t.subject, font = "title", lines = 2 },
      ui.spacer{},
      ui.popover{ "Reply", id = "reply", symbol = "arrowshape.turn.up.left", popover_width = 340, edge = "bottom",
        disabled = t.status == "closed",
        open and ui.text{ "Reply to " .. t.customer, font = "headline" },
        open and ui.texteditor{ id = "reply_text", min_height = 100, autofocus = true },
        open and ui.hstack{
          ui.button{ "Cancel", shortcut = "escape", on_tap = function() ui.set("reply", false) end },
          ui.spacer{},
          ui.button{ "Send", id = "send", style = "prominent", shortcut = "cmd+return", on_tap = send_reply },
        },
      },
    },
    ui.hstack{ spacing = 6,
      ui.badge{ t.status, color = t.status == "open" and "ok" or (t.status == "snoozed" and "accent" or "ink3") },
      ui.text{ "#" .. t.id .. " · " .. t.customer .. " · " .. (t.assignee or "Unassigned"), font = "caption",
        color = "ink2" },
    },
    t.blocker and ui.text{ t.blocker, symbol = "lock.fill", color = "warn", font = "caption" },
    ui.divider{},
    table.unpack(messages),
  }
end

function render()
  local list = visible()
  local cards = {}
  for i, t in ipairs(list) do cards[i] = card(t) end
  return ui.vstack{ scroll = false, spacing = 0,
    toolbar(),
    ui.divider{},
    ui.hsplit{ max_height = "fill",
      ui.scroll{ id = "cards", min_width = 280, ideal_width = 340, padding = 8,
        ui.vstack{ spacing = 6, animation = "default",
          #list == 0 and ui.text{ "Nothing here", color = "ink3", padding = 16 },
          table.unpack(cards),
        },
      },
      ui.scroll{ min_width = 320, detail() },
    },
    ui.divider{},
    ui.text{ activity, font = "caption", color = "ink2", padding_x = 10, padding_y = 4, symbol = "clock" },
  }
end
