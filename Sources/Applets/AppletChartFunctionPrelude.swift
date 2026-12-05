/// Samples a chart callback within the protected Lua render call. Swift Charts receives only
/// plain numeric values, so its rendering closures can never access the Lua state.
nonisolated enum AppletChartFunctionPrelude {
    static let source = #"""
        local function chartFunctionNumber(value)
          return type(value) == "number" and value == value and math.abs(value) < math.huge
        end

        local function sampleChartFunction(node, data, fn)
          local kind, id, options = node.kind, node.id, node.props
          local surface = kind == "surface"
          local parametric = options.t_min ~= nil or options.t_max ~= nil
          local function fail(message)
            error("ui." .. kind .. " '" .. id .. "': " .. message, 0)
          end
          if kind ~= "line" and kind ~= "area" and not surface then fail("fn is only supported for line, area and surface") end
          if data ~= nil then fail("supply either data or fn") end
          if type(fn) ~= "function" then fail("fn must be a function") end
          local function domain(axis)
            local lo, hi = options[axis .. "_min"], options[axis .. "_max"]
            if not chartFunctionNumber(lo) or not chartFunctionNumber(hi) or hi <= lo
                or not chartFunctionNumber(hi - (lo + 0.0)) then
              fail(axis .. "_min and " .. axis .. "_max must describe an increasing finite range")
            end
            return lo + 0.0, hi + 0.0
          end
          if parametric and kind ~= "line" then fail("t_min and t_max require ui.line") end
          local inputAxis = parametric and "t" or "x"
          local xMin, xMax = domain(inputAxis)
          local zMin, zMax
          if surface then zMin, zMax = domain("z") end
          local samples = options.samples
          if samples == nil then samples = surface and 32 or 128 end
          if not chartFunctionNumber(samples) or samples % 1 ~= 0 or samples < 2 then
            fail("samples must be an integer of at least 2")
          end
          -- Each sample crosses the bridge as a table containing either two or three coordinates.
          local maxRows = math.floor(chartValueBudget / (surface and 4 or 3))
          if samples > (surface and math.sqrt(maxRows) or maxRows) then
            fail("samples exceed the Lua value-transfer budget")
          end
          local function coordinate(lo, hi, index)
            if index == samples - 1 then return hi end
            return lo + (hi - lo) * (index / (samples - 1))
          end
          if options.x or options.y or options.z or options.series or options.x_start or options.x_end
              or options.y_start or options.y_end or options.z_start or options.z_end then
            fail("fn supplies the coordinates and cannot be combined with mapped coordinate or series columns")
          end
          local rows, previousInput, band = {}
          for column = 0, samples - 1 do
            local input = coordinate(xMin, xMax, column)
            if previousInput and input <= previousInput then fail("the " .. inputAxis .. " range is too narrow for samples") end
            previousInput = input
            local previousZ
            for row = 0, surface and samples - 1 or 0 do
              local x, y, z, upper = input, nil, nil, nil
              if surface then
                z = coordinate(zMin, zMax, row)
                if previousZ and z <= previousZ then fail("the z range is too narrow for samples") end
                previousZ = z
                y = fn(x, z)
              elseif parametric then
                x, y = fn(input)
                if not chartFunctionNumber(x) or not chartFunctionNumber(y) then
                  fail("fn must return two finite numbers for a parametric line")
                end
              elseif kind == "area" then
                local result = table.pack(fn(x))
                local hasBounds = result.n >= 2
                if band == nil then
                  band = hasBounds
                  if band and samples > math.floor(chartValueBudget / 5) then
                    fail("samples exceed the Lua value-transfer budget")
                  end
                elseif band ~= hasBounds then
                  fail("fn must return the same number of bounds for every sample")
                end
                y, upper = result[1], result[2]
                if band and (not chartFunctionNumber(y) or not chartFunctionNumber(upper) or y > upper) then
                  fail("fn must return finite area bounds in lower-to-upper order")
                end
              else
                y = fn(x)
              end
              if not parametric and not chartFunctionNumber(y) then fail("fn must return a finite number") end
              rows[#rows + 1] = { x = x, y = y, z = z, y_start = band and y or nil, y_end = upper }
            end
          end
          options.function_plot = true
          if band then options.y_start, options.y_end = "y_start", "y_end" end
          return rows
        end
        """#
}
