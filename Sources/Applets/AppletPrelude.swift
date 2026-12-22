import Foundation

/// The Lua that runs before an applet's own script: the `ui`, `fs` and `json` tables it builds with,
/// the optional run functions registered by its host,
/// and the entry points the runtime calls. It lives in Lua so that handler functions never have
/// to cross into Swift: the tree handed back holds only plain values.
nonisolated enum AppletPrelude {
    static let source = AppletChartFunctionPrelude.source + "\n"
        + AppletCanvas2DPrelude.source + "\n"
        + AppletChartStylePrelude.source + "\n"
        + AppletChartPresentationPrelude.source + "\n" + #"""
        local host = __host
        __host = nil

        local frames = {}
        local handlers = {}
        local elements = {}
        -- The fields each table can sort by, by table id, as the table sorts them in AppletTableSort.
        local sortFields = {}

        local kinds = {
          "vstack", "hstack", "zstack", "scroll", "grid", "flow", "section", "spacer", "divider", "hsplit", "vsplit",
          "tabs", "sidebar", "tab", "disclosure", "table", "column",
          "text", "image", "progress", "badge", "canvas", "canvas2d",
          "lines",
          "button", "textfield", "texteditor", "toggle", "picker", "slider", "stepper", "menu", "popover",
          "datepicker", "colorpicker", "controlgroup",
          "chart", "bar", "line", "area", "point", "rule", "sector", "rectangle", "surface",
          "gauge", "shape", "form", "labeled", "groupbox",
        }
        local marks = { bar = true, line = true, area = true, point = true, rule = true, sector = true, rectangle = true, surface = true }
        -- Elements that hold one kind of child only, and the children that belong nowhere else.
        local holds = { tabs = "tab", sidebar = "tab", table = "column" }
        local homes = { tab = "ui.tabs{ ... } or ui.sidebar{ ... }", column = "ui.table{ ... }" }
        -- A menu lists actions: buttons, the dividers between them, and menus within it.
        local menuItems = { button = true, divider = true, menu = true }
        -- What on_tap makes clickable besides the buttons and button columns that are clickable already; the
        -- kinds AppletNode.Kind.takesTapGesture names.
        local tapTargets = {
          vstack = true, hstack = true, zstack = true, grid = true, flow = true, section = true, text = true, image = true,
          badge = true, progress = true, lines = true, gauge = true, shape = true, groupbox = true,
          button = true, column = true, canvas2d = true,
        }
        -- A control group joins buttons and menus into one control.
        local groupItems = { button = true, menu = true }
        local events = { on_tap = "tap", on_change = "change", on_submit = "submit", on_hover = "hover" }

        ui = {}
        for _, kind in ipairs(kinds) do
          ui[kind] = function(spec)
            if type(spec) ~= "table" then spec = { spec } end
            rawset(spec, "_kind", kind)
            return spec
          end
        end

        ui.rect = ui.rectangle

        ui.number_bins = host.number_bins
        ui.date_bins = host.date_bins

        function ui.get(id)
          return host.get(tostring(id))
        end

        function ui.set(id, value)
          host.set(tostring(id), value)
        end

        -- Scrolls the nearest scroll view around element id once the handler has finished and the applet has rendered.
        function ui.scroll_to(id, anchor)
          if id == nil then error("ui.scroll_to needs the id of an element", 2) end
          host.scroll_to(tostring(id), anchor)
        end

        -- Raised by a handler and shown over the applet; the host refuses them outside handlers.
        function ui.alert(spec)
          if type(spec) == "string" then spec = { title = spec } end
          if type(spec) ~= "table" then error("ui.alert takes { title = ..., message = ... } or a title", 2) end
          local title, message = rawget(spec, "title") or rawget(spec, 1), rawget(spec, "message")
          if type(title) ~= "string" or title == "" then error("ui.alert needs title = the text to show", 2) end
          if message ~= nil and type(message) ~= "string" then error("message for ui.alert must be text", 2) end
          host.alert(title, message)
        end

        function ui.focus(id)
          if id == nil then error("ui.focus needs the id of a textfield or texteditor", 2) end
          host.focus(tostring(id))
        end

        -- A table's sort is kept by the host under a name no script id can take, as { field, ascending }; before the
        -- person picks one it is the table's own `sort` setting.
        -- Only a sort on a field a column of the table sorts by counts, since the table shows no other.
        function ui.sort(id)
          id = tostring(id)
          local fields, element = sortFields[id], elements[id]
          if fields == nil or element == nil then return nil end
          local field, ascending
          local sort = host.get("_sort:" .. id)
          if type(sort) == "table" then
            field, ascending = sort[1], sort[2] ~= false
          else
            field, ascending = element.sort, element.sort_order ~= "descending"
          end
          if type(field) ~= "string" or not fields[field] then return nil end
          return { field = field, ascending = ascending }
        end

        function ui.element(id)
          local element = elements[tostring(id)]
          if element == nil then return nil end
          local copy = {}
          for key, value in next, element do copy[key] = value end
          copy.value = host.get(copy.id)
          return copy
        end

        -- Reject table shapes the JSON bridge cannot round-trip before passing the value to Swift.
        local function validate_state(value, depth)
          if type(value) == "string" and not utf8.len(value) then error("State strings must be UTF-8", 0) end
          if type(value) ~= "table" then return end
          if depth >= 80 then error("State value is cyclic or nested too deeply", 0) end
          local length, items, fields = rawlen(value), 0, 0
          for key, child in next, value do
            if type(key) == "string" and utf8.len(key) then
              fields = fields + 1
            elseif math.type(key) == "integer" and key >= 1 and key <= length then
              items = items + 1
            else
              error("State tables need text keys or consecutive integer keys starting at 1", 0)
            end
            validate_state(child, depth + 1)
          end
          if items ~= length or (items > 0 and fields > 0) then error("State tables must be objects or lists", 0) end
        end

        local function state_key(key)
          if type(key) ~= "string" or key == "" or not utf8.len(key) then
            error("A State key must be a nonempty UTF-8 string", 0)
          end
          return key
        end
        State = setmetatable({}, {
          __index = function(_, key) return host.state_read(state_key(key)) end,
          __newindex = function(_, key, value)
            validate_state(value, 0)
            host.state_write(state_key(key), value)
          end,
          __metatable = false,
        })

        fs = {
          read = host.read, read_json = host.read_json, read_csv = host.read_csv,
          exists = host.exists, list = host.list,
          write = host.write, write_json = host.write_json,
        }
        json = { decode = host.json_decode, encode = host.json_encode }

        -- Modules are Lua files of the project's files, compiled by the host. Each runs once per interpreter, and
        -- what it returned (true when nothing) is handed to every later require of the same name.
        local load_module = host.load_module
        local loaded, loading = {}, {}
        function require(name)
          if type(name) ~= "string" then error("require needs a module name, such as require(\"lib.stats\")", 2) end
          local value = loaded[name]
          if value ~= nil then return value end
          if loading[name] then error("module '" .. name .. "' requires itself through the modules it requires", 2) end
          -- Raised again from here, so the error names the line that called require rather than this one.
          local found, chunk = pcall(load_module, name)
          if not found then error(chunk, 2) end
          loading[name] = true
          local ok, result = pcall(chunk, name)
          loading[name] = nil
          if not ok then error(result, 0) end
          if result == nil then result = true end
          loaded[name] = result
          return result
        end

        -- What each run should call when it ends, and as it prints, by the run's id. Kept in Lua, so the functions
        -- never cross into Swift.
        local run_done, run_output = {}, {}

        local function start_run(start, name, what, options)
          local timeout, done, output, lane
          if type(options) == "function" then
            done = options
          elseif type(options) == "table" then
            timeout, done = rawget(options, "timeout"), rawget(options, "on_done")
            output, lane = rawget(options, "on_output"), rawget(options, "lane")
          elseif options ~= nil then
            error(name .. " takes { timeout = seconds, lane = name, on_output = function(text, run) ... end, "
              .. "on_done = function(run) ... end } after what it runs", 0)
          end
          if done ~= nil and type(done) ~= "function" then error("on_done for " .. name .. " must be a function", 0) end
          if output ~= nil and type(output) ~= "function" then error("on_output for " .. name .. " must be a function", 0) end
          local id = start(what, timeout, lane)
          run_done[id], run_output[id] = done, output
          return id
        end

        -- What each timer calls, by the timer's id. The host keeps only the ids and how often they fire.
        local ticks = {}
        timer = {
          every = function(seconds, fn)
            if type(fn) ~= "function" then error("timer.every takes a number of seconds and a function", 2) end
            local id = host.timer_start(seconds)
            ticks[id] = fn
            return id
          end,
          cancel = function(id)
            if ticks[id] == nil then return false end
            ticks[id] = nil
            host.timer_cancel(id)
            return true
          end,
        }

        local functions = host.functions()
        local modules = {}
        for i, fn in ipairs(functions) do
          local t = modules[fn.module]
          if not t then
            if _ENV[fn.module] ~= nil or fn.module == "runs" then error("reserved module: " .. fn.module) end
            t = {}
            modules[fn.module] = t
            _ENV[fn.module] = t
          end
          if t[fn.name] then error("duplicate run function: " .. fn.module .. "." .. fn.name) end
          local start, name = host["start_" .. i], fn.module .. "." .. fn.name
          t[fn.name] = function(value, options) return start_run(start, name, value, options) end
        end
        if #functions > 0 then
          runs = {
            get = host.run_get, list = host.run_list, busy = host.run_busy, cancel = host.run_cancel,
            last = function() return host.run_list()[1] end,
          }
        end

        function print(...)
          local parts = table.pack(...)
          for index = 1, parts.n do parts[index] = tostring(parts[index]) end
          host.log(table.concat(parts, "\t", 1, parts.n))
        end

        local function plain(value, what, id)
          local kind = type(value)
          if kind == "string" or kind == "number" then return value end
          if kind == "boolean" then return tostring(value) end
          error(what .. " on '" .. id .. "' must hold text or numbers, not a " .. kind, 0)
        end

        -- Extracts only the columns the mark uses. Missing required coordinates leave a gap
        -- in the data, while optional row attributes can fall back to the mark's settings.
        local function plot(node, data, parentDimension)
          local id, props, sector = node.id, node.props, node.kind == "sector"
          if type(data) ~= "table" then
            error("ui." .. node.kind .. " '" .. id .. "' needs data = a list of rows, each a table keyed by column name", 0)
          end
          local columns = {
            x = sector and (props.series or "series") or (props.x or "x"),
            y = sector and (props.angle or "angle") or (props.y or "y"),
            z = parentDimension == 3 and (props.z or "z") or props.z,
            series = not sector and props.series or nil,
            x_start = props.x_start, x_end = props.x_end,
            y_start = props.y_start, y_end = props.y_end,
            z_start = props.z_start, z_end = props.z_end,
            color = props.color_by, size = props.size_by,
            shape = props.shape_by, inner_radius = props.inner_radius_by, outer_radius = props.outer_radius_by,
            tooltip = props.tooltip, key = props.key,
            accessibility_label = props.accessibility_label_by,
            accessibility_value = props.accessibility_value_by,
          }
          for channel, column in pairs(columns) do
            if type(column) ~= "string" then
              error(channel .. " on '" .. id .. "' must name a column of its data", 0)
            end
          end
          for _, axis in ipairs({"x", "y", "z"}) do
            if (columns[axis .. "_start"] == nil) ~= (columns[axis .. "_end"] == nil) then
              error("ui." .. node.kind .. " '" .. id .. "' needs both " .. axis .. "_start and " .. axis .. "_end", 0)
            end
          end
          local rows = {}
          for index = 1, #data do
            local row = rawget(data, index)
            if type(row) ~= "table" then
              error("row " .. index .. " of the data on '" .. id .. "' must be a table keyed by column name", 0)
            end
            local values = {}
            for channel, column in pairs(columns) do
              local value = rawget(row, column)
              if value ~= nil then
                if channel == "key" and type(value) == "boolean" then
                  values[channel] = value
                elseif channel == "series" then
                  values[channel] = tostring(value)
                else
                  values[channel] = plain(value, "column '" .. column .. "'", id)
                end
              end
            end
            if columns.series and values.series == nil then values.series = "(none)" end
            local hasBounds = true
            for _, axis in ipairs({"x", "y", "z"}) do
              local start, finish = axis .. "_start", axis .. "_end"
              if columns[start] then
                hasBounds = hasBounds and values[start] ~= nil and values[finish] ~= nil
                values[axis] = values[axis] or values[start]
              end
            end
            if node.kind == "rule" and parentDimension ~= 3 and not columns.x_start and not columns.y_start then
              if (props.x and not props.y) or (values.x and not values.y) then
                values.rule_axis, values.y = "x", 0
              elseif (props.y and not props.x) or (values.y and not values.x) then
                values.rule_axis, values.x = "y", 0
              end
            end
            if hasBounds and values.x and values.y then rows[#rows + 1] = values end
          end
          if node.kind == "rule" then node.props.rule_data = true end
          node.points = rows
        end

        -- Copies the cells a table shows out of its rows, column by column. A missing value is
        -- kept as false so that every column stays a full list.
        local function tabulate(node, data, state)
          local id, key, nested = node.id, node.props.key, node.props.children
          if type(data) ~= "table" then
            error("ui.table '" .. id .. "' needs data = a list of rows, each a table keyed by column name", 0)
          end
          if #node.children == 0 then error("ui.table '" .. id .. "' needs a ui.column{ ... } for each column it shows", 0) end
          if key ~= nil and type(key) ~= "string" then error("key on '" .. id .. "' must name a field of its rows", 0) end
          if nested ~= nil and type(nested) ~= "string" then
            error("children on '" .. id .. "' must name the field of its rows that holds their child rows", 0)
          end
          local fields, subtitles, sortable = {}, {}, {}
          for position, column in ipairs(node.children) do
            local field = column.props.field
            if field == nil then field = column.props.label end
            local wanted = column.props.sortable
            if type(wanted) ~= "boolean" then wanted = node.props.sortable == true end
            local isButton = false
            if column.props.field == nil and column.props.symbol ~= nil then
              for _, event in ipairs(column.handlers) do isButton = isButton or event == "tap" end
            end
            -- The table sorts only by the columns it shows, so ui.sort must not name a hidden one.
            local shown = column.props.hidden ~= true
            if wanted and shown and not isButton and type(field) == "string" and field ~= "" then sortable[field] = true end
            -- A column of buttons shows no field of its own.
            if field == nil and column.props.symbol ~= nil then field = false end
            if field ~= false and type(field) ~= "string" then
              error("ui.column '" .. column.id .. "' needs field = the name of the row field it shows", 0)
            end
            local subtitle = column.props.subtitle
            if subtitle ~= nil and type(subtitle) ~= "string" then
              error("subtitle on '" .. column.id .. "' must name a field of its table's rows", 0)
            end
            fields[position], subtitles[position], column.cells = field, subtitle, {}
            if subtitle ~= nil then column.subtitles = {} end
          end
          local tooMany = "ui.table '" .. id .. "' has more than 1000 rows; show a page of them or aggregate the data first"
          if #data > 1000 then error(tooMany, 0) end
          -- Nested rows follow their parent, depth first, and each notes its parent's position (0 for none). They
          -- count toward the limits like any other row, which also ends rows that hold themselves.
          local keys, parents, count = {}, nested and {} or nil, 0
          local function add(row, parent, where)
            if type(row) ~= "table" then
              error("row " .. where .. " of the data on '" .. id .. "' must be a table keyed by field name", 0)
            end
            count = count + 1
            if count > 1000 then error(tooMany, 0) end
            local index = count
            for position, field in ipairs(fields) do
              local column = node.children[position]
              local value = nil
              if field then value = rawget(row, field) end
              column.cells[index] = value ~= nil and plain(value, "field '" .. tostring(field) .. "'", id)
              local subtitle = subtitles[position]
              if subtitle ~= nil then
                local second = rawget(row, subtitle)
                column.subtitles[index] = second ~= nil and plain(second, "field '" .. subtitle .. "'", id)
              end
            end
            if key == nil then
              keys[index] = index
            else
              local value = rawget(row, key)
              keys[index] = value ~= nil and plain(value, "field '" .. key .. "'", id)
            end
            if parents ~= nil then
              parents[index] = parent
              local children = rawget(row, nested)
              if children ~= nil and children ~= false then
                if type(children) ~= "table" then
                  error("field '" .. nested .. "' of row " .. where .. " on '" .. id .. "' must be a list of rows", 0)
                end
                for position = 1, #children do add(rawget(children, position), index, where .. "." .. position) end
              end
            end
          end
          for position = 1, #data do add(rawget(data, position), 0, tostring(position)) end
          state.cells = state.cells + count * #fields
          if state.cells > 20000 then error("the interface shows more than 20000 table cells", 0) end
          node.keys, node.parents = keys, parents
          state.sorts[id] = sortable
        end

        -- A log or any long run of text: the lines of a list, or of text split at its line breaks. Lines are counted
        -- with table cells rather than as elements, so a log can be far longer than the element limit; a list longer
        -- than the cap keeps its last lines, which is the end a log is read from.
        local maxLines = 10000
        local function lineup(node, data, state)
          local id = node.id
          if #node.children > 0 then error("ui.lines '" .. id .. "' takes its lines as data = { ... }, not as children", 0) end
          local list = {}
          if type(data) == "string" then
            if data ~= "" then
              if data:sub(-1) ~= "\n" then data = data .. "\n" end
              for line in data:gmatch("(.-)\r?\n") do list[#list + 1] = line end
            end
          elseif type(data) == "table" then
            for index = 1, #data do list[index] = tostring(plain(rawget(data, index), "line " .. index, id)) end
          elseif data ~= nil then
            error("ui.lines '" .. id .. "' needs data = a list of lines or text, not a " .. type(data), 0)
          end
          local first = math.max(1, #list - maxLines + 1)
          node.lines = table.move(list, first, #list, 1, {})
          state.cells = state.cells + #node.lines
          if state.cells > 20000 then error("the interface shows more than 20000 table cells and lines", 0) end
        end

        local function chartSelectionFields(value, id)
          local fields = {}
          for _, name in ipairs({"lower", "upper", "mark", "row", "x", "y", "z", "x_lower", "x_upper", "y_lower", "y_upper"}) do
            local part = rawget(value, name)
            if part ~= nil and type(part) ~= "number" and type(part) ~= "string" then
              error("chart selection '" .. name .. "' on '" .. id .. "' must be a number or text", 0)
            end
            fields[name] = part
          end
          return fields
        end

        local function chartSelection(value, mode, dimension, id)
          local usesKeyList = mode == "points" or (mode == "brush" and dimension == 3)
          if not usesKeyList then return chartSelectionFields(value, id) end
          local list = {}
          for index = 1, #value do
            local key = rawget(value, index)
            local kind = type(key)
            if kind == "table" then
              key = chartSelectionFields(key, id)
            elseif kind ~= "number" and kind ~= "string" and kind ~= "boolean" then
              error("chart points selection must contain keys or point identity tables", 0)
            end
            list[index] = key
          end
          return list
        end

        -- A gradient or a symbol's palette: colour names kept as one space-separated setting, so it stays a plain
        -- value the view can read like any other.
        local function colorList(key, value, id)
          local names = {}
          for position = 1, #value do
            local name = rawget(value, position)
            if type(name) ~= "string" then error(key .. " on '" .. id .. "' must be a list of colour names", 0) end
            names[position] = name
          end
          if #names == 0 or #names > 8 then error(key .. " on '" .. id .. "' must list 1 to 8 colours", 0) end
          return table.concat(names, " ")
        end

        -- `confirm` on a button, a menu item or a column of row buttons: a question, or one with a message and the
        -- label of the button that goes ahead. Kept as plain settings, so ui.element shows them.
        local function confirmation(node, value, kind, id)
          if kind ~= "button" and kind ~= "column" then
            error("confirm on '" .. id .. "' works on ui.button and menu items, not ui." .. kind, 0)
          end
          if type(value) == "string" then
            node.props.confirm = value
            return
          end
          local title = type(value) == "table" and rawget(value, "title") or nil
          if type(title) ~= "string" or title == "" then
            error("confirm on '" .. id .. "' must be a question or { title = ..., message = ..., action = ... }", 0)
          end
          node.props.confirm = title
          for _, field in ipairs({ "message", "action" }) do
            local text = rawget(value, field)
            if text ~= nil and type(text) ~= "string" then
              error("confirm " .. field .. " on '" .. id .. "' must be text", 0)
            end
            node.props["confirm_" .. field] = text
          end
        end

        local function normalize(spec, path, state, parent, parentDimension)
          if type(spec) ~= "table" or rawget(spec, "_kind") == nil then
            error("render() must return elements made with ui.*, but found a " .. type(spec) .. " value", 0)
          end
          state.count = state.count + 1
          if state.count > 2000 then error("the interface has more than 2000 elements", 0) end
          local kind = rawget(spec, "_kind")
          if marks[kind] and parent ~= "chart" then
            error("ui." .. kind .. " draws inside a chart: put it directly in ui.chart{ ... }", 0)
          elseif parent == "chart" and not marks[kind] then
            error("ui.chart holds only marks (ui.bar, ui.line, ui.area, ui.point, ui.rule, ui.sector, ui.rectangle, ui.surface), not ui." .. kind, 0)
          elseif homes[kind] and holds[parent] ~= kind then
            error("ui." .. kind .. " belongs directly in " .. homes[kind], 0)
          elseif holds[parent] and holds[parent] ~= kind then
            error("ui." .. parent .. " holds only ui." .. holds[parent] .. "{ ... } elements, not ui." .. kind, 0)
          elseif parent == "menu" and not menuItems[kind] then
            error("ui.menu holds only ui.button, ui.divider and ui.menu, not ui." .. kind, 0)
          elseif parent == "controlgroup" and not groupItems[kind] then
            error("ui.controlgroup holds only ui.button and ui.menu, not ui." .. kind, 0)
          elseif parent == "context_menu" and not menuItems[kind] then
            error("context_menu holds only ui.button, ui.divider and ui.menu, not ui." .. kind, 0)
          end
          -- Columns, menu items, a control group's items and a form's sections are drawn by what holds them, without
          -- the pointer handling and context menu an element drawn on its own has.
          local drawnByHolder = kind == "column" or parent == "menu" or parent == "context_menu"
            or parent == "controlgroup" or (parent == "form" and kind == "section")
          local data, fn, rowMenu
          local id = rawget(spec, "id")
          if id == nil then
            id = "_" .. path
          else
            id = tostring(id)
            if #id == 0 or #id > 64 or id:sub(1, 1) == "_" then
              error("element id '" .. id .. "' must be 1 to 64 characters and must not start with an underscore", 0)
            end
          end
          if state.elements[id] ~= nil then error("two elements share the id '" .. id .. "'", 0) end
          local node = { kind = kind, id = id, props = {}, handlers = {}, children = {} }
          local element = { kind = kind, id = id }
          state.elements[id] = element
          local last = 0
          for key, value in next, spec do
            if math.type(key) == "integer" then
              if key > last then last = key end
            elseif type(key) == "string" and key ~= "_kind" and key ~= "id" then
              if (key == "on_hover" or key == "context_menu") and drawnByHolder then
                local holder = parent == "context_menu" and "a context_menu" or "its ui." .. parent
                error(key .. " on '" .. id .. "' does not apply: ui." .. kind .. " is drawn by " .. holder, 0)
              elseif key == "on_tap" and (not tapTargets[kind] or (parent == "form" and kind == "section")) then
                error("on_tap on '" .. id .. "' does not apply to ui." .. kind .. " here; put it on a ui.button, "
                  .. "or on a stack, grid, flow, section, text, image, badge or similar element around it", 0)
              elseif key == "shortcut" and state.inMenuOnElement then
                error("shortcut on '" .. id .. "' does nothing in a context_menu or row_menu, which only reads keys "
                  .. "while it is open; put the shortcut on a ui.button", 0)
              end
              local event = events[key]
              if kind == "chart" then
                if key == "on_plot_hover" then event = "plot_hover" end
                if key == "on_plot_geometry" then event = "plot_geometry" end
                if key == "on_plot_zoom_changed" then event = "plot_zoom_changed" end
                if key == "on_plot_zoom" then event = "plot_zoom" end
                if key == "on_plot_tap" then event = "plot_tap" end
                if key == "on_plot_drag" then event = "plot_drag" end
                if key == "on_plot_drag_changed" then event = "plot_drag_changed" end
              end
              if kind == "table" and key == "on_open" then event = "open" end
              if event ~= nil then
                if type(value) ~= "function" then error(key .. " on '" .. id .. "' must be a function", 0) end
                local entry = state.handlers[id] or {}
                entry[event] = value
                state.handlers[id] = entry
                node.handlers[#node.handlers + 1] = event
              elseif kind == "canvas2d" and key == "draw" then
                fn = value
              elseif kind == "canvas" and key == "on_frame" then
                if type(value) ~= "function" then error("on_frame must be a function", 0) end
                state.frames[id] = value
                node.handlers[#node.handlers + 1] = "frame"
              elseif kind == "canvas" and key == "texture" then
                state.textures[id] = value
                node.props.texture = id
              elseif key == "context_menu" then
                if marks[kind] then error("context_menu on '" .. id .. "' does not apply to a chart mark", 0) end
                if type(value) ~= "table" or rawget(value, "_kind") ~= nil then
                  error("context_menu on '" .. id .. "' must be a list such as { ui.button{ ... }, ui.divider{} }", 0)
                end
                local count = 0
                for position in next, value do
                  if math.type(position) == "integer" and position > count then count = position end
                end
                node.context_menu = {}
                local outer = state.inMenuOnElement
                state.inMenuOnElement = true
                for position = 1, count do
                  local item = rawget(value, position)
                  if item then
                    local index = #node.context_menu
                    local itemPath = path .. ".context_menu." .. index
                    node.context_menu[index + 1] = normalize(item, itemPath, state, "context_menu")
                  end
                end
                state.inMenuOnElement = outer
              elseif key == "confirm" then
                confirmation(node, value, kind, id)
              elseif key == "options" then
                if type(value) ~= "table" then error("options on '" .. id .. "' must be a list", 0) end
                node.options = value
              elseif key == "function_plot" and marks[kind] then
                error("function_plot on '" .. id .. "' is reserved; pass fn to create a function plot", 0)
              elseif key == "fn" and marks[kind] then
                fn = value
              elseif (key == "dash" and marks[kind] and type(value) == "table")
                  or (kind == "chart" and (key == "strokes" or key == "symbols" or key == "symbol_sizes" or key == "size_range")) then
                node.chart_style = node.chart_style or {}
                node.chart_style[key] = chartStyleOption(node, key, value)
              elseif key == "data" and (marks[kind] or kind == "table" or kind == "lines") then
                data = value
              elseif kind == "table" and key == "row_menu" then
                if type(value) ~= "table" or rawget(value, "_kind") ~= nil then
                  error("row_menu on '" .. id .. "' must be a list such as { ui.button{ ... }, ui.divider{} }", 0)
                end
                rowMenu = value
              elseif kind == "table" and key == "value" and type(value) == "table" then
                -- A table that takes several rows starts with the keys of the ones picked.
                local picked = {}
                for position = 1, #value do picked[position] = plain(rawget(value, position), "value", id) end
                node.selection_value = picked
              elseif key == "columns" and kind == "grid" and type(value) == "table" then
                local widths = {}
                for position = 1, #value do widths[position] = tostring(value[position]) end
                node.props.columns = table.concat(widths, " ")
              elseif key == "colors" and kind == "column" then
                if type(value) ~= "table" then error("colors on '" .. id .. "' must map cell values to colour names", 0) end
                node.tints = {}
                for cellValue, color in next, value do node.tints[tostring(cellValue)] = tostring(color) end
              elseif key == "colors" and kind == "chart" then
                if type(value) ~= "table" then error("colors on '" .. id .. "' must be a list of colour names", 0) end
                node.colors, node.tints = {}, {}
                for position = 1, #value do node.colors[position] = tostring(value[position]) end
                for name, color in next, value do
                  if type(name) == "string" then node.tints[name] = tostring(color) end
                end
              elseif type(value) == "table"
                  and (key == "background" or key == "gradient" or (key == "colors" and kind == "image")) then
                node.props[key] = colorList(key, value, id)
                element[key] = node.props[key]
                local direction = rawget(value, "direction")
                if direction ~= nil then node.props.gradient_direction = tostring(direction) end
              elseif kind == "chart" and key == "value" and type(value) == "table" then
                node.selection_value = chartSelection(value, rawget(spec, "selection"), rawget(spec, "dimension"), id)
              elseif kind == "chart" and chartPresentationFieldsFor(key)
                  and (type(value) == "table" or (key ~= "x_ticks" and key ~= "y_ticks" and key ~= "y2_ticks" and key ~= "z_ticks")) then
                node[key] = chartPresentationList(key, value, id, function(content, entryIndex)
                  return normalize(content, path .. "." .. key .. "." .. entryIndex, state)
                end)
              elseif kind == "chart" and (key == "x_grid" or key == "y_grid" or key == "y2_grid" or key == "z_grid") and type(value) == "table" then
                if #value > 200 then error(key .. " on '" .. id .. "' can hold at most 200 values", 0) end
                local list = {}
                for position = 1, #value do
                  local tick = rawget(value, position)
                  if type(tick) ~= "number" and type(tick) ~= "string" then
                    error(key .. " on '" .. id .. "' must contain only text or numbers", 0)
                  end
                  list[position] = tick
                end
                node[key] = list
              elseif type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
                node.props[key] = value
                element[key] = value
              else
                error("'" .. key .. "' on '" .. id .. "' must be text, a number or true/false", 0)
              end
            end
          end
          if kind == "canvas2d" then
            recordCanvas2D(node, fn)
          elseif fn ~= nil then
            data = sampleChartFunction(node, data, fn)
          end
          local index = 0
          for position = 1, last do
            local child = rawget(spec, position)
            if type(child) == "table" then
              if kind == "canvas2d" then
                error("ui.canvas2d '" .. id .. "' takes no children", 0)
              elseif marks[kind] then
                error("ui." .. kind .. " '" .. id .. "' takes its rows as data = rows, not as a child", 0)
              elseif kind == "column" then
                error("ui.column '" .. id .. "' shows one field of its table's rows and takes no children", 0)
              end
              node.children[#node.children + 1] = normalize(child, path .. "." .. index, state, kind, node.props.dimension)
              index = index + 1
            elseif child == nil or child == false then
              -- A skipped child keeps its place, so an element that comes and goes leaves the ids of those after it
              -- alone and they keep their state and their transitions.
              index = index + 1
            elseif node.props.label == nil then
              node.props.label = tostring(child)
              element.label = node.props.label
            end
          end
          if marks[kind] and (kind ~= "rule" or data ~= nil) then plot(node, data, parentDimension) end
          if kind == "table" then
            if rowMenu and node.context_menu and #node.context_menu > 0 then
              error("ui.table '" .. id .. "' takes row_menu or context_menu, not both; row_menu knows the rows", 0)
            end
            tabulate(node, data, state)
            -- Row actions follow the columns, so that each column stays where its cells are.
            local count = 0
            for position in next, rowMenu or {} do
              if math.type(position) == "integer" and position > count then count = position end
            end
            local outer = state.inMenuOnElement
            state.inMenuOnElement = true
            for position = 1, count do
              local item = rawget(rowMenu, position)
              if item ~= nil and item ~= false then
                if type(item) ~= "table" or not menuItems[rawget(item, "_kind")] then
                  error("row_menu on '" .. id .. "' holds only ui.button, ui.divider and ui.menu", 0)
                end
                node.children[#node.children + 1] = normalize(item, path .. ".m" .. position, state, "menu")
              end
            end
            state.inMenuOnElement = outer
          end
          if kind == "lines" then lineup(node, data, state) end
          return node
        end

        function __applet_render()
          local render = rawget(_G, "render")
          if type(render) ~= "function" then error("the script must define a global function render()", 0) end
          local state = { count = 0, cells = 0, elements = {}, handlers = {}, textures = {}, frames = {}, sorts = {} }
          local tree = normalize(render(), "0", state)
          frames = state.frames
          __applet_textures = state.textures
          handlers, elements, sortFields = state.handlers, state.elements, state.sorts
          return tree
        end

        function __applet_frame(id, elapsed, width, height, input)
          local draw = frames[id]
          if draw == nil then error("live canvas no longer exists", 0) end
          draw({elapsed = elapsed, width = width, height = height, input = input})
        end

        function __applet_load()
          local load = rawget(_G, "on_load")
          if load == nil then return end
          if type(load) ~= "function" then error("on_load must be a function", 0) end
          load()
        end

        function __applet_run_finished(id)
          local done = run_done[id]
          run_done[id], run_output[id] = nil, nil
          if done ~= nil then done(host.run_get(id)) end
        end

        function __applet_run_output(id, text)
          local output = run_output[id]
          if output ~= nil then output(text, host.run_get(id)) end
        end

        function __applet_tick(id)
          local fn = ticks[id]
          if fn ~= nil then fn() end
        end

        function __applet_dispatch(id, event, value)
          local entry = handlers[id]
          local handler = entry and entry[event]
          if handler == nil then return false end
          handler(value)
          return true
        end
        """#
}
