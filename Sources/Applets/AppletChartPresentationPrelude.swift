/// Chart decorations cross the Lua boundary as bounded, plain presentation data.
nonisolated enum AppletChartPresentationPrelude {
    static let source = #"""
        local chartContentFields = {
          text = "string", symbol = "string", color = "string", background = "string",
          size = "number", weight = "string",
        }
        local chartPresentationFields = {
          plot_queries = { id = "string", x = "coordinate", y = "coordinate", pixel_x = "number", pixel_y = "number" },
          annotations = { x = "coordinate", y = "coordinate", z = "coordinate", label = "string",
                          content = "view_content", position = "string", spacing = "number" },
          overlays = { kind = "string", x = "coordinate", y = "coordinate", x_end = "coordinate",
                       y_end = "coordinate", color = "string", fill = "string", width = "number",
                       dash = "bool", opacity = "number", size = "number" },
          legend_entries = { label = "string", series = "string", color = "string", symbol = "string",
                             content = "node" },
          ticks = { value = "coordinate", label = "string", content = "content", color = "string",
                    tick = "bool", grid = "bool" },
        }

        local function chartPresentationFieldsFor(key)
          if key == "x_ticks" or key == "y_ticks" or key == "y2_ticks" or key == "z_ticks" then return chartPresentationFields.ticks end
          if key ~= "ticks" then return chartPresentationFields[key] end
        end

        local function projectChartProperties(value, fields, context, normalizeContent)
          local result = {}
          for field, expected in pairs(fields) do
            local item = rawget(value, field)
            local actual = type(item)
            if actual ~= "nil" then
              if (expected == "view_content" or expected == "node") and actual == "table"
                  and rawget(item, "_kind") ~= nil then
                result.content_node = normalizeContent(item)
              elseif (expected == "content" or expected == "view_content") and actual == "table" then
                result[field] = projectChartProperties(item, chartContentFields, context .. " content")
              elseif actual == expected or (expected == "bool" and actual == "boolean")
                  or ((expected == "content" or expected == "view_content") and actual == "string")
                  or (expected == "coordinate" and (actual == "number" or actual == "string")) then
                result[field] = item
              else
                error(context .. " has an invalid " .. field, 0)
              end
            end
          end
          return result
        end

        local function chartPresentationList(key, value, id, normalizeContent)
          local context = key .. " on '" .. id .. "'"
          if type(value) ~= "table" then error(context .. " must be a list", 0) end
          local count = rawlen(value)
          if count > 200 then error(context .. " can hold at most 200 values", 0) end
          local fields = chartPresentationFieldsFor(key)
          local list = {}
          for index = 1, count do
            local item = rawget(value, index)
            if type(item) == "table" then
              list[index] = projectChartProperties(item, fields, context .. " entry " .. index, function(content)
                return normalizeContent(content, index)
              end)
            elseif fields == chartPresentationFields.ticks and (type(item) == "number" or type(item) == "string") then
              list[index] = item
            else
              error(context .. " has an invalid entry at " .. index, 0)
            end
          end
          return list
        end
        """#
}
