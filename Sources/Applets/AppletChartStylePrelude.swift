/// Validates collection-valued style options before they cross the Lua bridge.
nonisolated enum AppletChartStylePrelude {
    static let source = #"""
        local function chartStyleOption(node, key, value)
          local function fail(message)
            error(key .. " on '" .. node.id .. "' " .. message, 0)
          end
          local function sequence(items, limit, accepts)
            if type(items) ~= "table" or rawlen(items) > limit then fail("must be a bounded list") end
            local length = rawlen(items)
            local copy, count = {}, 0
            for index, item in next, items do
              if math.type(index) ~= "integer" or index < 1 or index > length or not accepts(item) then
                fail("contains an invalid list entry")
              end
              copy[index], count = item, count + 1
            end
            if count ~= length then fail("must be a dense list") end
            return copy
          end
          local function nonnegative(number)
            return chartFunctionNumber(number) and number >= 0
          end
          local function dash(items)
            if type(items) == "boolean" then return items and {5, 4} or {} end
            return sequence(items, 32, function(number) return nonnegative(number) and number > 0 end)
          end
          if key == "dash" then return dash(value) end
          if key == "size_range" then
            local range = sequence(value, 2, nonnegative)
            if #range ~= 2 or range[1] > range[2] then fail("must contain two increasing nonnegative areas") end
            return range
          end
          if type(value) ~= "table" then fail("must be a table keyed by series name") end
          local mapping = {}
          local shapes = {
            circle = true, square = true, triangle = true, diamond = true, pentagon = true,
            plus = true, cross = true, asterisk = true,
          }
          for name, entry in next, value do
            if type(name) ~= "string" then fail("must be keyed by series name") end
            if key == "symbols" then
              if type(entry) ~= "string" or not shapes[entry] then fail("contains an unknown symbol") end
              mapping[name] = entry
            elseif key == "symbol_sizes" then
              if not nonnegative(entry) then fail("contains an invalid symbol area") end
              mapping[name] = entry
            else
              if chartFunctionNumber(entry) then entry = {width = entry} end
              if type(entry) ~= "table" then fail("contains an invalid stroke") end
              local stroke = {}
              for field, setting in next, entry do
                if field == "width" and nonnegative(setting) then
                  stroke.width = setting
                elseif field == "dash" then
                  stroke.dash = dash(setting)
                else
                  fail("contains an invalid stroke field")
                end
              end
              mapping[name] = stroke
            end
          end
          return mapping
        end
        """#
}
