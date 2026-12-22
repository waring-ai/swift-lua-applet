/// Records a drawing during the protected render call. Copy mutable arguments when a command is
/// issued so a loop can reuse the same style and point tables without changing earlier marks.
nonisolated enum AppletCanvas2DPrelude {
    static let source = #"""
        local function recordCanvas2D(node, draw)
          local function fail(message)
            error("ui.canvas2d '" .. node.id .. "': " .. message, 0)
          end
          if type(draw) ~= "function" then fail("draw must be a function") end
          local function dimension(key, fallback)
            local n = node.props[key]
            if n == nil then return fallback end
            if type(n) ~= "number" or not (n >= 1 and n <= 65536) then fail(key .. " must be 1 to 65536") end
            return n
          end
          local width = dimension("view_width", dimension("width", 320))
          local height = dimension("view_height", dimension("height", 240))
          node.props.view_width, node.props.view_height = width, height

          local commands, canvas, count, textBytes = {}, {}, 0, 0
          local function spend(n)
            count = count + n
            if count > 4096 then fail("at most 4096 commands including path segments") end
          end
          local function number(value)
            if type(value) ~= "number" or not (value >= -1000000 and value <= 1000000) then
              fail("coordinates must be finite numbers from -1000000 to 1000000")
            end
            return value
          end
          local function list(value, limit, name, optionalField)
            if type(value) ~= "table" then fail(name .. " must be a list") end
            local length, seen = rawlen(value), 0
            if length == 0 or length > limit then fail(name .. " must have 1 to " .. limit .. " entries") end
            for key in next, value do
              if key ~= optionalField then
                if math.type(key) ~= "integer" or key < 1 or key > length then fail(name .. " must be a list") end
                seen = seen + 1
              end
            end
            if seen ~= length then fail(name .. " must be a dense list") end
            return length
          end
          local lengths = { move = 3, line = 3, quad = 5, curve = 7, close = 1 }
          local function path(segments)
            local result = {}
            local length = list(segments, 4096, "path")
            spend(length)
            for i = 1, length do
              local part = rawget(segments, i)
              local size = list(part, 7, "path segment")
              local op = rawget(part, 1)
              if lengths[op] ~= size then fail("invalid path segment " .. i) end
              local copy = { op }
              for j = 2, size do copy[j] = number(rawget(part, j)) end
              result[i] = copy
            end
            return result
          end
          local function name(value)
            if type(value) ~= "string" or #value > 32 then fail("expected a short style name") end
            return value
          end
          local directions = { vertical = true, horizontal = true, diagonal = true, radial = true }
          local function style(command, options)
            if type(options) ~= "table" then fail(command.op .. " takes a style table") end
            local text = command.op == "text"
            for key, value in next, options do
              if key == "opacity" or (text and key == "size") or (not text and key == "line_width")
                  or (command.op == "rect" and key == "corner_radius") then
                command[key] = number(value)
              elseif (text and (key == "color" or key == "anchor")) or (not text and key == "stroke") then
                command[key] = name(value)
              elseif not text and command.op ~= "line" and key == "fill" then
                if type(value) == "string" then value = {value} end
                local colors = {}
                local n = list(value, 8, "fill", "direction")
                for i = 1, n do colors[i] = name(rawget(value, i)) end
                local direction = rawget(value, "direction")
                if direction ~= nil and not directions[direction] then fail("unknown gradient direction") end
                command.fill = table.concat(colors, " ")
                command.direction = direction
              else
                fail("unknown " .. command.op .. " style '" .. tostring(key) .. "'")
              end
            end
          end
          local arity = { rect = 4, ellipse = 4, circle = 3, line = 4, text = 3, path = 1,
            save = 0, restore = 0, translate = 2, rotate = 1, scale = 2 }
          for op, n in next, arity do
            canvas[op] = function(self, ...)
              if self ~= canvas or not commands then fail("use canvas:" .. op .. "(...) inside draw") end
              spend(1)
              local args, length = {...}, select("#", ...)
              if op == "scale" and length == 1 then args[2], length = args[1], 2 end
              local command = { op = op }
              if length == n + 1 and (n >= 3 or op == "path") then
                style(command, args[length])
              elseif length ~= n then
                fail("wrong number of arguments to " .. op)
              end
              for i = 1, n do
                if op == "path" then
                  command[i] = path(args[i])
                elseif op == "text" and i == 1 then
                  if type(args[i]) ~= "string" then fail("text needs a string first") end
                  textBytes = textBytes + #args[i]
                  if textBytes > 65536 then fail("at most 65536 bytes of text") end
                  command[i] = args[i]
                else
                  command[i] = number(args[i])
                end
              end
              commands[#commands + 1] = command
            end
          end
          draw(canvas, width, height)
          node.drawing, commands = commands, nil
        end
        """#
}
