import Foundation

/// The Lua that runs before an applet's own script: the `ui`, `fs` and `json` tables it builds with,
/// the optional run functions registered by its host,
/// and the entry points the runtime calls. It lives in Lua so that handler functions never have
/// to cross into Swift: the tree handed back holds only plain values.
nonisolated enum AppletPrelude {
    static let source = #"""
        local host = __host
        __host = nil

        local frames = {}
        local handlers = {}
        local elements = {}

        local kinds = {
          "vstack", "hstack", "zstack", "scroll", "grid", "section", "spacer", "divider",
          "tabs", "sidebar", "tab", "disclosure", "table", "column",
          "text", "image", "progress", "badge", "canvas",
          "button", "textfield", "texteditor", "toggle", "picker", "slider", "stepper",
          "chart", "bar", "line", "area", "point", "rule", "sector",
        }
        local marks = { bar = true, line = true, area = true, point = true, rule = true, sector = true }
        -- Elements that hold one kind of child only, and the children that belong nowhere else.
        local holds = { tabs = "tab", sidebar = "tab", table = "column" }
        local homes = { tab = "ui.tabs{ ... } or ui.sidebar{ ... }", column = "ui.table{ ... }" }
        local events = { on_tap = "tap", on_change = "change", on_submit = "submit" }

        ui = {}
        for _, kind in ipairs(kinds) do
          ui[kind] = function(spec)
            if type(spec) ~= "table" then spec = { spec } end
            rawset(spec, "_kind", kind)
            return spec
          end
        end

        function ui.get(id)
          return host.get(tostring(id))
        end

        function ui.set(id, value)
          host.set(tostring(id), value)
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

        -- What each run should call when it ends, by the run's id. Kept in Lua, so the function never crosses into
        -- Swift.
        local run_done = {}

        local function start_run(start, name, what, options)
          local timeout, done
          if type(options) == "function" then
            done = options
          elseif type(options) == "table" then
            timeout, done = rawget(options, "timeout"), rawget(options, "on_done")
          elseif options ~= nil then
            error(name .. " takes { timeout = seconds, on_done = function(run) ... end } after what it runs", 0)
          end
          if done ~= nil and type(done) ~= "function" then error("on_done for " .. name .. " must be a function", 0) end
          local id = start(what, timeout)
          run_done[id] = done
          return id
        end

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

        -- Copies the two or three columns a mark plots out of its rows, so the rows themselves
        -- never leave Lua. Rows with no value in either column are left out.
        local function plot(node, data, state)
          local id, props, sector = node.id, node.props, node.kind == "sector"
          if type(data) ~= "table" then
            error("ui." .. node.kind .. " '" .. id .. "' needs data = a list of rows, such as the rows fs.read_csv returns", 0)
          end
          local xkey = sector and (props.series or "series") or (props.x or "x")
          local ykey = sector and (props.angle or "angle") or (props.y or "y")
          local skey = not sector and props.series or nil
          if type(xkey) ~= "string" or type(ykey) ~= "string" or (skey ~= nil and type(skey) ~= "string") then
            error("x, y, angle and series on '" .. id .. "' must each name a column of its data", 0)
          end
          local xs, ys, names, count = {}, {}, skey and {} or nil, 0
          for index = 1, #data do
            local row = rawget(data, index)
            if type(row) ~= "table" then
              error("row " .. index .. " of the data on '" .. id .. "' must be a table keyed by column name", 0)
            end
            local x, y = rawget(row, xkey), rawget(row, ykey)
            if x ~= nil and y ~= nil then
              count = count + 1
              xs[count] = plain(x, "column '" .. xkey .. "'", id)
              ys[count] = plain(y, "column '" .. ykey .. "'", id)
              if names then
                local name = rawget(row, skey)
                names[count] = name == nil and "(none)" or tostring(name)
              end
            end
          end
          state.points = state.points + count
          if state.points > 5000 then
            error("the interface plots more than 5000 rows; aggregate the data before plotting it", 0)
          end
          node.xs, node.ys, node.names = xs, ys, names
        end

        -- Copies the cells a table shows out of its rows, column by column. A missing value is
        -- kept as false so that every column stays a full list.
        local function tabulate(node, data, state)
          local id, key = node.id, node.props.key
          if type(data) ~= "table" then
            error("ui.table '" .. id .. "' needs data = a list of rows, such as the rows fs.read_csv returns", 0)
          end
          if #node.children == 0 then error("ui.table '" .. id .. "' needs a ui.column{ ... } for each column it shows", 0) end
          if key ~= nil and type(key) ~= "string" then error("key on '" .. id .. "' must name a field of its rows", 0) end
          local fields = {}
          for position, column in ipairs(node.children) do
            local field = column.props.field
            if field == nil then field = column.props.label end
            if type(field) ~= "string" then
              error("ui.column '" .. column.id .. "' needs field = the name of the row field it shows", 0)
            end
            fields[position], column.cells = field, {}
          end
          local count = #data
          if count > 1000 then error("ui.table '" .. id .. "' has more than 1000 rows; show a page of them or aggregate the data first", 0) end
          state.cells = state.cells + count * #fields
          if state.cells > 20000 then error("the interface shows more than 20000 table cells", 0) end
          local keys = {}
          for index = 1, count do
            local row = rawget(data, index)
            if type(row) ~= "table" then
              error("row " .. index .. " of the data on '" .. id .. "' must be a table keyed by field name", 0)
            end
            for position, field in ipairs(fields) do
              local value = rawget(row, field)
              node.children[position].cells[index] = value ~= nil and plain(value, "field '" .. field .. "'", id)
            end
            if key == nil then
              keys[index] = index
            else
              local value = rawget(row, key)
              keys[index] = value ~= nil and plain(value, "field '" .. key .. "'", id)
            end
          end
          node.keys = keys
        end

        local function normalize(spec, path, state, parent)
          if type(spec) ~= "table" or rawget(spec, "_kind") == nil then
            error("render() must return elements made with ui.*, but found a " .. type(spec) .. " value", 0)
          end
          state.count = state.count + 1
          if state.count > 2000 then error("the interface has more than 2000 elements", 0) end
          local kind = rawget(spec, "_kind")
          if marks[kind] and parent ~= "chart" then
            error("ui." .. kind .. " draws inside a chart: put it directly in ui.chart{ ... }", 0)
          elseif parent == "chart" and not marks[kind] then
            error("ui.chart holds only marks (ui.bar, ui.line, ui.area, ui.point, ui.rule, ui.sector), not ui." .. kind, 0)
          elseif homes[kind] and holds[parent] ~= kind then
            error("ui." .. kind .. " belongs directly in " .. homes[kind], 0)
          elseif holds[parent] and holds[parent] ~= kind then
            error("ui." .. parent .. " holds only ui." .. holds[parent] .. "{ ... } elements, not ui." .. kind, 0)
          end
          local data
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
              local event = events[key]
              if event ~= nil then
                if type(value) ~= "function" then error(key .. " on '" .. id .. "' must be a function", 0) end
                local entry = state.handlers[id] or {}
                entry[event] = value
                state.handlers[id] = entry
                node.handlers[#node.handlers + 1] = event
              elseif kind == "canvas" and key == "on_frame" then
                if type(value) ~= "function" then error("on_frame must be a function", 0) end
                state.frames[id] = value
                node.handlers[#node.handlers + 1] = "frame"
              elseif kind == "canvas" and key == "texture" then
                state.textures[id] = value
                node.props.texture = id
              elseif key == "options" then
                if type(value) ~= "table" then error("options on '" .. id .. "' must be a list", 0) end
                node.options = value
              elseif key == "data" and ((marks[kind] and kind ~= "rule") or kind == "table") then
                data = value
              elseif key == "columns" and kind == "grid" and type(value) == "table" then
                local widths = {}
                for position = 1, #value do widths[position] = tostring(value[position]) end
                node.props.columns = table.concat(widths, " ")
              elseif key == "colors" and kind == "chart" then
                if type(value) ~= "table" then error("colors on '" .. id .. "' must be a list of colour names", 0) end
                node.colors, node.tints = {}, {}
                for position = 1, #value do node.colors[position] = tostring(value[position]) end
                for name, color in next, value do
                  if type(name) == "string" then node.tints[name] = tostring(color) end
                end
              elseif type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
                node.props[key] = value
                element[key] = value
              else
                error("'" .. key .. "' on '" .. id .. "' must be text, a number or true/false", 0)
              end
            end
          end
          local index = 0
          for position = 1, last do
            local child = rawget(spec, position)
            if type(child) == "table" then
              if marks[kind] then
                error("ui." .. kind .. " '" .. id .. "' takes its rows as data = rows, not as a child", 0)
              elseif kind == "column" then
                error("ui.column '" .. id .. "' shows one field of its table's rows and takes no children", 0)
              end
              node.children[#node.children + 1] = normalize(child, path .. "." .. index, state, kind)
              index = index + 1
            elseif child ~= nil and child ~= false and node.props.label == nil then
              node.props.label = tostring(child)
              element.label = node.props.label
            end
          end
          if marks[kind] and kind ~= "rule" then plot(node, data, state) end
          if kind == "table" then tabulate(node, data, state) end
          return node
        end

        function __applet_render()
          local render = rawget(_G, "render")
          if type(render) ~= "function" then error("the script must define a global function render()", 0) end
          local state = { count = 0, points = 0, cells = 0, elements = {}, handlers = {}, textures = {}, frames = {} }
          local tree = normalize(render(), "0", state)
          frames = state.frames
          __applet_textures = state.textures
          handlers, elements = state.handlers, state.elements
          return tree
        end

        function __applet_frame(id, elapsed, width, height, input)
          local draw = frames[id]
          if draw == nil then error("live canvas no longer exists", 0) end
          draw({elapsed = elapsed, width = width, height = height, input = input})
        end

        function __applet_run_finished(id)
          local done = run_done[id]
          run_done[id] = nil
          if done ~= nil then done(host.run_get(id)) end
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
