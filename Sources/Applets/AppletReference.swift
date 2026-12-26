import Foundation

/// What an agent needs to write an applet: the elements, the handlers, the file functions, what the script can run,
/// the limits and complete examples. The host gives it to agents as the body of a skill.
public nonisolated enum AppletReference {
    /// Authoring reference for the built-in controls, file access and sandbox limits.
    public static let text = #"""
        # Lua applets

        An applet is a Lua 5.4 script that describes an interface using native controls. It opens on a Mac, and the app it
        runs in may also open it on the person's iPhone or iPad (see Small screens under Layout).

        ## Shape of a script

        ```lua
        local settings = fs.read_json("settings.json") or { resolution = 128 }

        function on_load()                      -- optional; runs once the script has loaded, as a handler
          State.opened = (State.opened or 0) + 1
        end

        function render()                       -- required; runs after load, after every handler, and when files change
          local runs = fs.read_csv("results/runs.csv") or {}
          return ui.vstack{ padding = 16, spacing = 12, align = "leading",
            ui.text{ #runs .. " runs", font = "headline" },
            ui.chart{ height = 220, x_label = "Resolution", y_label = "Error",
              ui.line{ data = runs, x = "resolution", y = "error", symbol = true },
            },
            ui.hstack{ spacing = 8,
              ui.stepper{ "Resolution", id = "resolution", min = 32, max = 1024, step = 32, value = settings.resolution },
              ui.button{ "Save", id = "save", style = "prominent", on_tap = save },
            },
          }
        end

        function save()
          settings.resolution = ui.get("resolution")
          fs.write_json("settings.json", settings)   -- the project's scripts read this file
        end
        ```

        - Top-level code runs once when the script loads. Variables keep their values until the script file changes or the
          project is closed. Use `State` for values that should survive a fresh interpreter.
        - Read a saved setting with `State.count` (initially `nil`). Assigning `State.count = (State.count or 0) + 1`
          in a handler saves it immediately. Top-level initialization may also assign. Set a key to `nil` to clear it.
          Each script path has its own local settings across reloads and app restarts. A renamed script starts fresh.
          Keys are nonempty UTF-8 strings. Values can be text, finite numbers, booleans, lists or tables with text keys
          (up to 1 MB per value). Reading a table returns a copy: assign the edited table back to save it.
        - `render()` must only read. `fs.write` and `fs.write_json` fail inside it.
        - Handlers run on the person's action; `render()` runs again after each one.
        - When a file in the project changes, the applet renders again by itself, so it follows results as scripts write
          them. When the script file changes, the applet starts over with the new script.

        ## Elements

        Build elements with `ui.<kind>{ ... }`. Children and the main text go in the list part; settings are named.
        `false` and `nil` children draw nothing but keep their place, so `cond and ui.text{...}` works and the
        positional ids of the children after it stay the same. Examples call helpers such as `load_orders()` where a
        script would fetch its data, however its host offers data.

        | Kind | Main text | Settings |
        |---|---|---|
        | `vstack`, `hstack`, `zstack` | | `spacing`, `align` (`leading`, `center`, `trailing`, `top`, `bottom`); `lazy` (vstack, hstack); `scroll = false` on the root |
        | `scroll` | | `axis` (`vertical`, `horizontal`), `anchor` (`bottom`, `trailing`), `lazy` |
        | `hsplit`, `vsplit` | | panes as children, divided by bars the person drags |
        | `grid` | | `columns` (a count, or widths such as `"200 1fr 2fr"`), `min_column_width`, `max_column_width`, `justify` (`leading`, `center`, `trailing`), `spacing`; a child takes `span` (a count or `"all"`) |
        | `flow` | | `spacing`, `line_spacing`, `align` (`leading`, `center`, `trailing`); children wrap onto new lines |
        | `section` | | `title`; `footer` inside a grouped `form` |
        | `tabs`, `sidebar` | | `ui.tab` children; `value`, `on_change`; `style` (`bar`, `segmented`) on tabs, `sidebar_width` on a sidebar |
        | `tab` | title | `symbol`, `badge`, `value`, `group`, `spacing`, `scroll = false` |
        | `disclosure` | title | `symbol`, `value` (true starts it open), `spacing`, `on_change` |
        | `table` | | `ui.column` children; `data`, `key`, `selectable` (`true`, `"multiple"`), `value`, `empty`, `on_change`, `sortable`, `sort`, `sort_order`, `on_open`, `row_menu`, `children`, `customizable` |
        | `column` | header | `field`, `width`, `align`, `mono`, `color`, `subtitle`, `style` (`badge`), `colors`, `symbol`, `on_tap`, `confirm`, `sortable` |
        | `spacer` | | `min` |
        | `divider` | | |
        | `text` | the text | `font` (`title`, `headline`, `body`, `caption`), `size`, `weight` (`regular`, `medium`, `semibold`, `bold`), `mono`, `selectable`, `lines`; `markdown`, `italic`, `strikethrough`, `underline`, `text_align`, `truncate`, `symbol` (see Text and display) |
        | `canvas2d` | accessibility label | `draw`, `view_width`, `view_height`, `width`, `height` (see 2D canvas) |
        | `canvas` | | `on_frame`, `interactive`, `texture` or `shader`, `vertices`, `value`, `animated`, `height` (see Native Metal module and Metal canvas) |
        | `image` | SF Symbol name | `size`, `color`, `rendering` (`monochrome`, `hierarchical`, `palette`, `multicolor`), `colors`, `effect` |
        | `progress` | label | `value` 0 to 1; omit for a spinner; `style` (`linear`, `circular`) |
        | `gauge` | label | `value`, `min`, `max`, `current_value_label`, `min_label`, `max_label`, `style` (`linear`, `circular`, `accessory`) |
        | `shape` | `circle`, `capsule`, `rectangle`, `rounded`, `ellipse` | `color` or `gradient`, `line_width` (outline only), `corner_radius`, `width`, `height` |
        | `form` | | `style` (`columns`, `grouped`); rows as children, `ui.section` children as its groups (`title`, `footer`) |
        | `labeled` | label | one or more children beside the label, or `value` (text) when it has none |
        | `groupbox` | title | `spacing`; children as a vstack |
        | `badge` | the text | `color` |
        | `lines` | | `data` (a list of lines, or text split at its line breaks), `mono`, `size`, `wrap`, `selectable`, `spacing`, `empty` |
        | `button` | title | `symbol`, `style` (`default`, `prominent`, `plain`, `destructive`), `on_tap`, `confirm`, `shortcut`; for a tile of an icon and a label, put `on_tap` on a stack instead |
        | `menu` | title | `symbol`, `style` (`default`, `plain`); `ui.button`, `ui.divider` and `ui.menu` children |
        | `popover` | button title | `symbol`, `style`, `value`, `edge` (`top`, `bottom`, `leading`, `trailing`), `popover_width`, `spacing`, `on_change`; content as children |
        | `textfield` | label | `placeholder`, `value`, `secure`, `style` (`rounded`, `plain`, `search`), `format` (`number`), `min`, `max`, `autofocus`, `on_change`, `on_submit` |
        | `texteditor` | | `value`, `min_height`, `autofocus`, `on_change` |
        | `toggle` | label | `value`, `style` (`switch`, `checkbox`, `button`), `on_change` |
        | `picker` | label | `options` (`{"a", "b"}` or `{{value = 1, label = "One"}}`), `value`, `style` (`menu`, `segmented`, `radio`, `inline`), `on_change` |
        | `slider` | label | `min`, `max`, `step`, `value`, `on_change` |
        | `stepper` | label | `min`, `max`, `step`, `value`, `on_change` |
        | `datepicker` | label | `components` (`date`, `time`, `datetime`), `style` (`compact`, `field`, `graphical`), `min`, `max`, `value`, `on_change` |
        | `colorpicker` | label | `value` (`#RRGGBB`), `supports_opacity`, `on_change` |
        | `controlgroup` | label | `ui.button` and `ui.menu` children, drawn joined |
        | `chart` | | marks as children; see Charts |

        Every element also takes:

        - `id`, `hidden`, `disabled`, `opacity`, `color` and `help` (a tooltip). `color` tints progress bars and
          other tinted controls too.
        - `control_size` (`mini`, `small`, `regular`, `large`) sizes the controls in the element and inside it, so
          one setting on a toolbar's stack sizes all its buttons.
        - Size: `width`, `height`, `min_width`, `min_height`, `ideal_width`, `ideal_height`, and `max_width`,
          `max_height` (a number or `"fill"`).
          With more room than it needs an element sits at the leading edge (a container at the top too);
          `align` (`center`, `trailing`, `top`, `bottom`) moves it.
        - Padding: `padding`, or per axis `padding_x`, `padding_y`, or per side `padding_top`, `padding_bottom`,
          `padding_leading`, `padding_trailing`. The narrower setting wins.
        - Surface: `background` (a colour, a gradient or a material; see Text and display), `border` (a colour),
          `border_width`, `corner_radius` (it clips what is inside too), and `shadow` (a blur radius; it needs a
          `background`). Padding is inside the surface, so a padded stack with a background and a border is a card.
        - Behaviour: `on_hover`, `animation`, `transition` (see Pointer, motion and scrolling) and `context_menu`
          (see Context menus, confirmations and keyboard). `on_tap` works on display elements as well as buttons.

        Colours are theme names (`ink`, `ink2`, `ink3`, `accent`, `ok`, `warn`, `bad`, `panel`, `field`, `line`) or
        `#RRGGBB`.

        ## Layout

        Stacks nest freely. For more structure there are grids with sized or adaptive columns, flows that wrap, tabs,
        a sidebar, groups that open and close, and tables. Grids and flows follow the width they are given, so a
        layout fits a narrow drawer and a wide window alike without the script knowing either.

        ```lua
        function render()
          local view = ui.get("view")                -- the tab showing; nil on the first render, when it is the first
          local orders = load_orders()               -- rows with the columns id, customer, total and status
          local picked = ui.get("orders")            -- the id of the row the person clicked, or nil
          return ui.tabs{ id = "view",
            ui.tab{ "Orders", symbol = "shippingbox", badge = #orders, padding = 16,
              ui.grid{ columns = "2fr 1fr", spacing = 12,
                ui.table{ id = "orders", data = orders, key = "id", selectable = true,
                  ui.column{ "Customer", field = "customer" },
                  ui.column{ "Total", field = "total", width = 80 },
                  ui.column{ "Status", field = "status", width = 90 },
                },
                ui.vstack{ padding = 12, spacing = 6, background = "field", border = "line", corner_radius = 8,
                  ui.text{ picked and ("Order " .. picked) or "Pick an order", font = "headline" },
                },
                ui.disclosure{ "Filters", id = "filters", span = 2,
                  ui.toggle{ "Include cancelled", id = "cancelled" } },
              },
            },
            ui.tab{ "Customers", symbol = "person.2", padding = 16,
              view == "Customers" and customers() }, -- build a tab's content only while it shows
          }
        end
        ```

        - **Grid.** `columns = 3` is three equal columns. `columns = "200 1fr 2fr"` (or `{ 200, "1fr", "2fr" }`) sizes
          each: a number is points, `fr` a share of the room left. Children fill rows left to right; `span = 2` on
          a child makes it cover two columns. A cell is as wide as its columns and as tall as the tallest cell in its
          row, so cards in a row line up; `max_width` and `max_height` hold one back. `justify = "center"` or
          `"trailing"` moves columns that leave room over, such as fixed widths in a wide window.
        - **Adaptive grid.** `min_column_width = 110` fits as many columns at least that wide as the grid's width
          holds, and changes the count as the window resizes; `columns = 4` with it is the most there are.
          `max_column_width = 130` stops columns growing past that, so tiles stay packed instead of spreading
          apart; with `justify = "center"` the room left goes either side. Columns no child fills keep their room,
          so tiles are one size from row to row. `span = "all"` covers every column, as a heading above a group
          of tiles does. Use it for things of one width: icon tiles, cards, a set of sections.
        - **Flow.** `ui.flow{ spacing = 6, line_spacing = 6, ... }` sets its children side by side at their own
          size and starts a new line when the next does not fit; `align` places each line. Use it for things of
          different widths: tags, pills, filter chips, category blocks. Beside other elements in an hstack, give the
          flow `max_width = "fill"` (with `align = "trailing"` to keep it at the end) rather than a `ui.spacer{}`
          before it: a spacer shares the room with the flow, which then wraps before it needs to.
          ```lua
          ui.grid{ min_column_width = 96, max_column_width = 120, justify = "center",
            ui.text{ "Recent", font = "headline", span = "all" },
            ui.vstack{ spacing = 4, padding = 8, on_tap = open_projects,
              ui.image{ "folder", size = 28 }, ui.text{ "Projects", font = "caption" } },
          }
          ui.flow{ spacing = 6, ui.badge{ "swift" }, ui.badge{ "lua", color = "accent" }, ui.badge{ "metal" } }
          ```
        - **Tabs and sidebar.** `ui.tabs` shows one `ui.tab` at a time under a tab bar; `ui.sidebar` lists the same
          tabs down the left (`sidebar_width`, default 180), and `group = "Name"` on neighbouring tabs puts that
          heading above them. `ui.get(id)` is the showing tab's `value`, or its title when it has none; set `value`
          on the container to choose the starting tab. A tab lays its children out as a vstack. Its content starts
          12 points below the bar, or 16 from the sidebar, unless the tab sets padding of its own. As the root
          element, or with a `height`, tabs and a sidebar stay in place while what they show scrolls.
        - **Pinned header.** The interface scrolls as a whole unless its root is a scroll view, tabs, a sidebar or a
          split. A root stack with `scroll = false` stays put instead: give the child that should take the rest of
          the height `max_height = "fill"`. Tabs with `max_height = "fill"` keep their bar in place, and a tab with
          `scroll = false` leaves scrolling to what it holds, such as a split.
        - **Splits.** `ui.hsplit` puts its children side by side and `ui.vsplit` one above another, with a bar
          between each that the person drags. A pane's `min_width`, `ideal_width` and `max_width` (or heights in a
          vsplit) bound it. A split needs a height: use it as the root, in a `scroll = false` tab, or give it one.
        - **Small screens.** On an iPhone the interface is about 390 points wide. A sidebar becomes a tab bar there and the
          panes of an hsplit go one above another. A table wider than its room scrolls sideways on iPhone and iPad. Prefer
          `ui.flow` and `ui.grid{ min_column_width = ... }` to an hstack of many controls or large fixed widths. A
          touch screen has no pointer: nothing may depend on `on_hover`, a `help` text or a keyboard shortcut.
        - **Disclosure.** `ui.disclosure{ "Title", ... }` hides its children until the person opens it. `ui.get(id)`
          is true while it is open.
        - **Menu.** `ui.menu{ "More", ui.button{ "Suspend", on_tap = suspend }, ui.divider{}, ... }` lists actions
          under a button. `style = "destructive"` on an item marks it.
        - **Popover.** `ui.popover{ "Add fault", id = "fault", ... }` is a button that opens its children in a panel
          beside it. `ui.get(id)` is true while it is open; `ui.set(id, false)` in a handler closes it, as after
          a form is submitted.
        - **Table.** `data` is a list of rows, each a table keyed by column name. Each `ui.column{ "Header", field = "name" }` shows
          one field (the header is the field when `field` is left out). Columns of numbers align right; `align`,
          a fixed `width`, `mono` and `color` change a column. With `selectable = true`, `ui.get(id)` is the picked
          row's value in the table's `key` field (its position from 1 when there is no `key`), or `nil`. A table shows
          12 rows and then scrolls; `height` changes that, and `empty = "No orders yet"` is what it says with no rows.
          A table takes 1,000 rows and an interface 20,000 cells.
        - **Table cells.** `subtitle = "field"` adds a smaller second line from another field. `style = "badge"`
          draws each value as a capsule. `colors = { Deployed = "ok", FAULT = "bad" }` colours a cell by its value.
          A column with a `symbol` and an `on_tap` is a button in each row; `on_tap(key)` gets the row's key.
        - **Table sorting.** `sortable = true` lets the person sort by clicking a column header; `sortable` on a column
          turns that column on or off (a button column never sorts). Numbers sort as numbers, text as Finder does,
          empty cells last, and picked rows stay picked. `sort = "field"` and `sort_order = "descending"` set the
          first order; they sort only by a column that sorts. `ui.sort(id)` is the order the table showed when the
          applet last rendered, `{ field = "size", ascending = true }`, or `nil` when it showed none or has not
          been drawn yet; a new sort renders again. A `hidden` column does not sort.
        - **Table picks.** `selectable = "multiple"` lets the person pick several rows: `ui.get(id)` and
          `on_change(keys)` get the list of their keys (`{}` for none). `value = { "a", "b" }` starts with those
          rows picked and `ui.set(id, { ... })` picks others, even before the table is drawn. A table with
          `selectable = true` takes one key: a list for it is an error.
        - **Row actions.** `on_open(key)` runs on a double-click or Return on a row. `row_menu = { ui.button{ "Remove",
          on_tap = function(key) ... end }, ui.divider{}, ... }` is what a right-click on a row offers; each item's
          `on_tap` gets the row's key. In a `selectable = "multiple"` table both get the list of keys instead.
        - **Nested rows.** `children = "items"` names the field that holds each row's own rows, shown under it with
          a disclosure triangle. Without a `key`, a row's key counts parents before their children. Nested rows count
          toward the 1,000 rows and 20,000 cells.
        - **Column layout.** `customizable = true` lets the person hide columns and drag them into another order from
          the header, on a Mac; the layout lasts while the applet is open.
        - Showing another tab, picking a row and opening a disclosure each render the applet again, after
          `on_change(value)` if there is one, so `render()` can read them with `ui.get` and build only what shows.

        ## Inputs

        ```lua
        ui.form{
          ui.labeled{ "Password", ui.textfield{ id = "password", secure = true } },
          ui.labeled{ "Retries", ui.textfield{ id = "retries", format = "number", min = 0, max = 10, value = 3 } },
          ui.labeled{ "Start", ui.datepicker{ id = "start", components = "datetime", min = "2026-01-01" } },
          ui.colorpicker{ "Tint", id = "tint", value = "#FF8000" },
          ui.toggle{ "Notify", id = "notify", style = "checkbox" },
          ui.picker{ "Mode", id = "mode", options = { "Fast", "Safe" }, style = "radio" },
        }
        ```

        - **Text field.** `secure = true` hides what is typed; `ui.get` still reads it. `style` is `rounded`
          (the default), `plain` or `search` (a magnifying glass and a clear button). With `format = "number"` the
          value is a Lua number, or `nil` while the field is empty; text that is no number goes back to the last
          number when the person presses Return or leaves the field, and `min` and `max` bound it.
        - **Toggle.** `style` is `switch`, `checkbox` or `button` (a button that stays pressed while on).
        - **Picker.** `style` is also `radio` (a column of radio buttons) or `inline` (every option showing).
        - **Date picker.** The value is ISO 8601 text in local time: `"2026-12-10"` for `components = "date"` (the
          default), `"14:30:00"` for `"time"` and `"2026-12-10T14:30:00"` for `"datetime"`. `value`, `min` and
          `max` take any of these shapes (seconds may be left out). Without a `value` it shows now and `ui.get` is
          `nil` until the person picks.
        - **Colour picker.** `ui.colorpicker{ "Tint", id = "tint", value = "#FF8000" }` opens the system colour panel.
          The value is upper-case `#RRGGBB`, or `#RRGGBBAA` with `supports_opacity = true`; black when no `value`.
          `on_change` hears it a moment after the person stops dragging.
        - **Control group.** `ui.controlgroup{ ui.button{ symbol = "chevron.left", on_tap = back },
          ui.button{ symbol = "chevron.right", on_tap = forward } }` joins its buttons and menus into one control.

        ## Text and display

        ```lua
        ui.form{ style = "grouped",
          ui.section{ "Server",
            ui.labeled{ "Host", ui.textfield{ id = "host", placeholder = "example.org" } },
            ui.labeled{ "Status", value = "Online" },
          },
          ui.section{ "Load", footer = "Updated every minute.",
            ui.gauge{ "CPU", value = cpu, max = 100, current_value_label = cpu .. "%", color = "warn" },
          },
        }
        ui.text{ "Run **finished** in `12 s`", markdown = true, symbol = "checkmark.circle" }
        ui.image{ "wifi", rendering = "hierarchical", effect = "variable_color", color = "accent" }
        ui.vstack{ padding = 12, corner_radius = 10, background = { "#1E3A5F", "#0B1320", direction = "diagonal" }, ... }
        ```

        - **Text.** `markdown = true` draws inline Markdown: `**bold**`, `*italic*`, `` `code` ``, `~~struck~~`. Links show
          but do not open. `italic`, `strikethrough` and `underline` style the whole text. `text_align` (`leading`,
          `center`, `trailing`) lines up wrapped lines; `truncate` (`head`, `middle`, `tail`) cuts with an ellipsis and
          keeps the text to one line unless `lines` says more. `symbol` puts an SF Symbol before the text.
        - **Symbols.** SF Symbols are the only images. `rendering = "palette"` paints the layers in `colors` (up to
          three); `hierarchical` shades one `color`; `multicolor` uses the symbol's own colours. `effect` (`pulse`,
          `bounce`, `variable_color`, `breathe`) repeats while the symbol shows.
        - **Gauge and progress.** A gauge shows `value` between `min` and `max` (0 and 1 by default) as a bar
          (`linear`), a ring (`circular`) or a ring with its labels inside (`accessory`). Progress keeps 0 to 1;
          `style = "circular"` draws a ring. Both take `color`.
        - **Forms.** `ui.form` lays out controls as a settings form: `columns` (the default) puts labels in a right-aligned
          column, `grouped` draws each `ui.section` as a rounded group. Wrap a control in `ui.labeled{ "Label", ... }`
          to give it a row label; text fields show none of their own. `ui.groupbox{ "Title", ... }` is a titled box.
        - **Shapes.** `ui.shape{ "circle", color = "ok", width = 10, height = 10 }` draws a filled shape; a side left
          unsized is 24 points. `line_width` draws only the outline; `rounded` takes `corner_radius` (default 8).
        - **Fills.** `background` (on any element) and `gradient` (on a shape, or any element as its background) take
          a colour, a list of colours for a gradient (top to bottom unless `direction` in the list, or
          `gradient_direction`, says `horizontal`, `diagonal` or `radial`; at most 8), or a material:
          `material`, `ultra_thin_material`, `thin_material`, `thick_material`, `ultra_thick_material`, `bar_material`.

        ## Pointer, motion and scrolling

        ```lua
        local open, hovered = nil, nil
        function render()
          local jobs = load_jobs()                   -- rows with the columns id and name
          local log_text = deploy_log()              -- text, one entry a line
          local cards = {}
          for i, job in ipairs(jobs) do
            cards[i] = ui.hstack{ id = "job" .. job.id, padding = 10, corner_radius = 8, transition = "slide",
              background = open == job.id and "field" or nil,
              on_tap = function() open = job.id end,
              on_hover = function(inside) hovered = inside and job.id or nil end,
              ui.image{ "shippingbox" }, ui.text{ job.name },
            }
          end
          return ui.vstack{ animation = "spring", spacing = 6,
            #jobs > 0 and ui.button{ "Latest", on_tap = function() ui.scroll_to("job" .. jobs[#jobs].id, "bottom") end },
            ui.scroll{ id = "jobs", height = 300, lazy = true, table.unpack(cards) },
            ui.scroll{ height = 160, anchor = "bottom", ui.lines{ data = log_text, mono = true } },
          }
        end
        ```

        - **Taps.** `on_tap()` on a stack, grid, flow, section, group box, text, image, badge, progress, gauge, shape,
          2D canvas or lines makes the whole element, padding and gaps included, a click target with a link pointer, so a
          stack of an icon and a label is one target. Controls handle their own clicks.
        - **Hover.** `on_hover(inside)` on an element hears true when the pointer settles over it and false when it
          settles outside. Passing straight over an element sends nothing, so a sweep across a list stays cheap.
          An element that leaves the interface hears no false, so a handler that removes one clears its hover state
          itself. Give hovered rows ids from their data, as above: a positional id passes to the next row.
          Columns, menu items, a `controlgroup`'s items and a `section` directly in a `form` are drawn by what holds
          them, so they take no `on_hover` or `context_menu`, and such a section is no `ui.scroll_to` target.
        - **Animation.** `animation = "default"` (or `"spring"`) on an element animates what changes inside it
          between renders: sizes, positions, colours, text. `animated = true` is short for `"default"`, except on
          `ui.canvas`, where it runs the frame clock. `animation = "none"` keeps an element out of an animation around it.
          Put it on the root to animate the whole applet.
        - **Transitions.** `transition = "opacity"`, `"slide"` or `"scale"` says how an element comes and goes,
          including when `hidden` changes; it animates even without `animation` around it. Give such elements an
          `id`, or keep their place with `cond and ui.text{ ... }`: a `false` child keeps its place in the list, so
          the positional ids after it do not change.
        - **Scrolling to an element.** `ui.scroll_to(id, anchor)` in a handler scrolls the nearest `ui.scroll` around
          the element, or the applet itself, until the element shows, once the applet has rendered, so it may name
          an element the same handler added. `anchor` (`top`, `center`, `bottom`, `leading`, `trailing`) says
          where it ends up; without one the view moves only as far as needed. It fails inside `render()`.
        - **Long lists.** `lazy = true` on a `vstack` or `hstack` inside a scroll, or on the `scroll` itself,
          builds only the children that show. They still count as elements.
        - **Logs.** `ui.lines{ data = lines }` shows a list of strings or numbers, or a text split at its line
          breaks (`data = run.output`), one line each, built lazily. Its lines count with table cells, not as
          elements: one `lines` keeps the last 10,000 of its data, a line is cut at 2,000 bytes, and an interface
          shows at most 20,000 cells and lines together. In a `ui.scroll{ anchor = "bottom" }` it starts at the end
          and follows new lines while the person has not scrolled away. `wrap = false` keeps each line to one row;
          `empty` is what it says with no lines. With `selectable = true` the person selects and copies within one
          line at a time; a `ui.text{ selectable = true }` lets them select across lines.

        ## Context menus, confirmations and keyboard

        ```lua
        ui.text{ device.name, context_menu = {
          ui.button{ "Rename", symbol = "pencil", on_tap = rename },
          ui.divider{},
          ui.button{ "Remove", style = "destructive", confirm = "Remove " .. device.name .. "?", on_tap = remove },
        } }
        ui.button{ "Reset", on_tap = reset,
          confirm = { title = "Reset the device?", message = "Its settings are lost.", action = "Reset" } }
        ```

        - **Context menu.** `context_menu = { ... }` on any element but a chart mark opens on a secondary click. It
          holds what `ui.menu` holds (`ui.button`, `ui.divider`, `ui.menu`), with the same item settings;
          `false` items are skipped. On a table, `row_menu` acts on the rows it opens on; a table takes one or the
          other, not both.
        - **Confirm.** `confirm = "Question?"` or `confirm = { title, message, action }` on a `ui.button`, a menu
          item or a column of row buttons asks before `on_tap` runs; `on_tap` runs only if the person goes ahead.
          The action button is `action`, else the button's title; `style = "destructive"` draws it as destructive.
        - **Alert.** `ui.alert{ title = "Saved", message = "..." }` (or `ui.alert("Saved")`) in a handler shows a
          message over the applet with an OK button. It fails in `render()`.
        - **Shortcut.** `shortcut` on a `ui.button` or a `ui.menu` item: modifiers (`cmd`, `shift`, `option`,
          `ctrl`) and a key joined by `+`, such as `"cmd+r"`, `"cmd+shift+k"`, `"return"`, `"escape"`. Keys are
          a letter, a digit, a backtick, one of `, . / ; ' [ ] - = \` or `return`, `escape`, `delete`,
          `deleteforward`, `tab`, `space`, `up`, `down`, `left`, `right`, `home`, `end`, `pageup`, `pagedown`.
          A letter, digit, symbol or space needs `cmd`, `option` or `ctrl`. The app's own commands are taken:
          `cmd` with `q`, `w`, `h`, `m`, `,`, `z`, `x`, `c`, `v`, `a` or a backtick, `cmd+shift+z` and `cmd+option+h`.
          A `context_menu` or `row_menu` reads keys only while it is open, so its items take no `shortcut`. An
          unknown or taken key fails the render and says why.
        - **Focus.** `autofocus = true` on a `textfield` or `texteditor` puts the keyboard in it when it appears,
          as when a popover opens. `ui.focus(id)` in a handler focuses one once it is showing, including one the
          render after the handler draws.

        ## Ids and reading elements

        - Give every input an `id` (1 to 64 characters, not starting with
          `_`, unique in the interface). Elements without one get a positional id such as `_0.2.1`, which changes
          when the layout does.
        - `ui.get(id)` returns the control's current value: text for `textfield` and `texteditor`, true/false for
          `toggle`, a number for `slider`, `stepper` and a `format = "number"` field, the chosen option's value for
          `picker`, ISO 8601 text for `datepicker`, `#RRGGBB` for `colorpicker`, the showing tab for `tabs` and
          `sidebar`, true/false for a `disclosure`, the picked value for a selectable `chart` or `table` (a list of
          keys for a `selectable = "multiple"` table).
          It is `nil` for an element that has not been drawn yet.
        - `ui.element(id)` returns a table with the element's `kind`, its current `value`, and the settings it was
          last drawn with (`label`, `placeholder`, `disabled`, ...).
        - `ui.set(id, value)` changes a control's value; `ui.set(id, nil)` resets it to its `value` setting.
        - `value` on an input is its starting value: after that the control keeps what the person typed. When a later
          render passes a different `value` than the render before, the control takes the new one, so a control
          bound to a database column follows the data.

        ## 2D canvas

        `ui.canvas2d` draws paths, shapes and text in a native SwiftUI Canvas. Give it a `draw` function.
        The applet calls it once per render to record the drawing in order. Change a variable in a handler
        to redraw. Resizing fits and centres the drawing without calling Lua again.

        ```lua
        function render()
          return ui.canvas2d{ "Rolling hills", view_width = 320, height = 160,
            draw = function(c, w, h)
              c:rect(0, 0, w, h, {fill = {"#436BA0", "#FFDDB5"}})
              c:circle(238, 60, 25, {fill = "#FFF3B5"})
              c:path({
                {"move", 0, 90}, {"curve", 85, 35, 155, 150, w, 75},
                {"line", w, h}, {"line", 0, h}, {"close"}
              }, {fill = "#234E56", stroke = "#327076", line_width = 2})
              c:text("Dusk", 16, 136, {color = "#FFFFFF", size = 18, anchor = "leading"})
            end }
        end
        ```

        - `draw(c, w, h)` receives the drawing context and logical size. `view_width` and `view_height`
          default to the element's `width` and `height`, falling back to 320 and 240. Dimensions are 1 to 65536.
          The element takes the available width and defaults to 240 points tall; `max_height = "fill"` fills the
          height, as for a live canvas. The origin is at the top left,
          y increases downwards and the drawing is clipped to its logical bounds. The label describes it to
          VoiceOver. Taps and hover apply to the whole element.
        - Use `c:rect(x, y, width, height, style)`, `c:ellipse(x, y, width, height, style)`,
          `c:circle(cx, cy, radius, style)` or `c:line(x1, y1, x2, y2, style)`. A rectangle can take
          `corner_radius` in its style. All style tables are optional.
        - `c:path(segments, style)` takes a list. Begin each subpath with `{"move", x, y}`, then use
          `{"line", x, y}`, quadratic Bézier `{"quad", cx, cy, x, y}` or cubic Bézier
          `{"curve", c1x, c1y, c2x, c2y, x, y}`. End with `{"close"}` to join the starting point.
        - Set `fill` to a colour or a gradient of up to eight colours, such as
          `{"accent", "#FFAA66", direction = "horizontal"}`. Directions are vertical (default), horizontal,
          diagonal and radial. Set `stroke` to a colour and `line_width` to 0.01–1024 (default 1).
          A stroke alone draws an outline. With neither setting, lines and paths use an ink stroke and
          other shapes use an accent fill. Every style accepts `opacity` from 0 to 1.
        - `c:text(string, x, y, style)` takes `color` (default ink), `size` (1–512, default 13) and
          `anchor` (leading, center or trailing, default center). The anchor is at mid-height.
        - `c:translate(x, y)`, `c:rotate(degrees)` clockwise and `c:scale(x, y)` affect subsequent commands.
          One scale factor applies to both axes. Pair `c:save()` and `c:restore()` to scope transforms.
          Use up to 64 nested saves. A zero scale or excessive transform fails the render.
        - Keep the context inside `draw`. Each drawing allows 4096 commands including path segments,
          65536 bytes of text and coordinates from −1000000 to 1000000. The usual value transfer limit applies.

        ## Native Metal module

        Applets have a Lua 5.4 `metal` global. Create a pipeline with
        `metal.makeRenderPipelineState(mslSource, vertexName, fragmentName)`. Render a BGRA8 texture with
        `local texture = metal.render(pipeline, width, height, function(encoder) ... end)` and return
        `ui.canvas{ texture = texture, height = 240 }`. Pipelines, buffers, and completed textures can be
        kept in Lua locals between renders. The encoder is valid inside its callback.
        Use `encoder:setFragmentBytes(slot, string.pack("ffff", r, g, b, a))` or `setVertexBytes` for
        inline shader data. Use `metal.makeBuffer(packedBytes)` with `setVertexBuffer(slot, buffer)`
        or `setFragmentBuffer(slot, buffer)` for reusable data. Call `buffer:write(byteOffset, packedBytes)`
        to replace bytes in that fixed-size buffer. Bind it again after writing to use the new bytes.
        An indexed draw reads the index buffer version current at that call. Issue one or more
        `encoder:drawPrimitives("triangle", 0, 3)` calls. Other primitive types are point, line,
        lineStrip and triangleStrip. Texture canvases show the completed pass on applet redraws.

        For GPU simulation, compile an MSL kernel with `metal.makeComputePipelineState(source, kernelName)`.
        Seed writable records once with `local particles = metal.makeComputeBuffer(packedRecords)`.
        Call `metal.compute(kernel, count, {[0] = particles, [1] = string.pack("<f", dt)})` between passes.
        This dispatches 1–262144 threads in one dimension. Bind every active buffer slot (0–7).
        A buffer supplies one record per thread. Ordinary buffers are read-only to kernels, and packed strings
        of up to 4096 bytes supply shared read-only constants. Bind the resulting compute buffer directly as
        an instance stream for the next draw. Use ordinary buffers for index data and Lua writes.
        Outside a frame a dispatch waits for completion. Discarding an unsubmitted live frame discards its kernels.

        For ray-traced reflections, check `metal.supportsRaytracing()` and build an immutable scene outside a frame
        with `scene = metal.makeTriangleAccelerationStructure(packedVertices)`. Supply three packed float32 XYZ
        vertices per triangle (36 little-endian bytes), up to 4 MiB of finite coordinates. The structure, vertex
        staging, and scratch share the 32 MiB buffer budget. Use a primitive_acceleration_structure at [[buffer(n)]]
        in a compute kernel and pass the scene at [n] in the buffer table. Hit primitive IDs follow triangle order.

        For moving ray-traced objects, build `scene = metal.makeInstanceAccelerationStructure(meshes, transforms)`
        during setup. Supply a dense array of 1–4096 triangle or bounding-box handles. Multiple entries may share a mesh.
        Pack 12 little-endian float32 values per instance, three per column in X, Y, Z, translation order.
        Between passes, call `metal.refitInstances(scene, transforms)` with a complete pose in the original order.
        This costs one live pass and retains descriptor and scratch storage within the buffer budget.
        Bind the scene to an instance_acceleration_structure in a compute kernel and trace with mask 0xff.
        The closest hit’s instance_id is the zero-based mesh array index and primitive_id is local to that mesh.

        For GPU-deformed triangles, create a compute buffer of packed float32 XYZ triples during setup, then
        pass it to `mesh = metal.makeTriangleAccelerationStructure(positions)`. The buffer fixes the triangle
        count and order. After a kernel writes finite positions, call `metal.refitTriangles(mesh)` between passes.
        Before tracing each enclosing instance scene, call `metal.refitInstances(scene, transforms)` even when
        its transforms are unchanged. Each refit uses one pass and charges scratch to the shared buffer budget.

        For procedural ray tracing, build `metal.makeBoundingBoxAccelerationStructure(packedBoxes)` during setup.
        Each 24-byte record holds finite float32 XYZ minima then maxima. Pass the structure directly to a compute
        kernel or instance it alongside triangles. Compile `metal.makeComputePipelineState(source, kernel, hitFunction)`
        with an MSL bounding-box intersection function and matching intersection_function_table in the kernel.
        LuaMetal binds that table automatically. Leave its slot out of the Lua buffer table. Pass the table to
        the MSL intersector and return an accepted distance within the current ray interval for each shape hit.

        For GPU-selected instance counts create `draw = metal.makeIndirectDraw(vertexStart, vertexCount, maxInstances)`.
        Between passes call `metal.updateIndirectDraw(draw, counts, byteOffset)` after the culling kernel.
        The GPU reads an aligned uint32 from the compute buffer (offset defaults to zero) and clamps it to maxInstances.
        Bind the mesh and compacted instance stream, then call `encoder:drawPrimitivesIndirect("triangle", draw)`.
        A new handle starts at zero instances. Each draw reserves vertexCount * maxInstances vertices.
        Each update uses one pass and is discarded along with an unsubmitted live frame.

        Check `metal.supportsMeshShaders()` before using a mesh pipeline. Build one with
        `metal.makeMeshPipelineState(source, meshName, fragmentName, {depth = "less"})`.
        Bind geometry inputs with setMeshBytes, setMeshBuffer, setMeshTexture, and setMeshSamplerState.
        Use `encoder:drawMeshThreadgroups(groupCount, threadsPerGroup)` in render, renderInto, or present.
        Each group runs the mesh function directly and reserves 1536 vertex references from the shared pass budget.
        The shader can emit zero primitives for a culled patch. Compatible pipelines can share a depth-tested pass.

        For a 2D simulation call `metal.compute2D(kernel, width, height, buffers, textures)` with
        up to 4,194,304 total threads across all compute dispatches in the frame or Lua-owned command.
        Buffers and textures use separate zero-based slots 0–7.
        Create outputs with `metal.makeComputeTexture(width, height, "rg16Float", bytes)` for pairs of
        little-endian binary16 concentrations, or use "bgra8Unorm" for color. Both take four bytes per texel.
        Use "rgba16Float" for HDR color, with four little-endian binary16 channels in RGBA order (eight bytes per texel).
        A write texture must cover the grid and be distinct from every other bound texture. Alternate two
        textures to evolve a field, then sample the result in a render shader. A direct 2D dispatch uses one pass.
        For GPU-selected work use metal.computeIndirect2D(kernel, counts, {maxGroupsX,maxGroupsY},
        {threadsX,threadsY}, buffers[, textures[, byteOffset]]). The GPU clamps two consecutive uint32 group
        counts at a four-byte-aligned offset (default zero). A zero on either axis skips the consumer. Reserve
        two passes and the maximum thread count, size outputs for the padded grid, and guard edge pixels.

        Use `encoder:setViewport(x, y, width, height)` to place a scene inside a target.
        Viewports support fractional pixels, positive dimensions, and a depth range of 0 to 1.
        Use `encoder:setScissorRect(x, y, width, height)` to clip subsequent draws to whole pixels.
        A zero-width or zero-height scissor clips the entire draw. Both rectangles must fit inside
        the target and use its top-left pixel origin. They survive pipeline switches and start
        at full target size in each new pass.

        For indexed meshes, pass a table as the fourth pipeline argument. For example,
        `{depth = "less", vertexLayout = {slot = 0, stride = 12, attributes = {{format = "float3", offset = 0}}}}`
        reads a packed position per vertex for MSL `[[attribute(0)]]`. List attributes in shader order.
        Formats are float, float2, float3, and float4. Bind the mesh with `encoder:setVertexBuffer(0, vertices)`.
        Pack zero-based indices into a separate buffer and call
        `encoder:drawIndexedPrimitives("triangle", indexCount, "uint16", indices, byteOffset)`.
        Use uint16 or uint32 indices. The optional offset defaults to zero and must align to the index size.
        Both draw methods accept a final positive instance count (default 1). For example,
        `encoder:drawIndexedPrimitives("triangle", 36, "uint16", indices, 0, 100)` draws 100 copies.
        Add `instanceLayout` to the pipeline options for a stream of per-instance attributes. It uses
        the same stride and attribute fields as `vertexLayout`, defaults to slot 1, and needs its own slot.
        Number its shader attributes after the per-vertex attributes (eight total across both streams).
        Bind one complete record per instance. Each copy counts toward the pass's 262144-vertex budget.
        Depth modes "less" and "lessEqual" enable depth writes. Each pass starts with depth 1.0.
        Draw objects that occlude one another in a single pass. Depth defaults to "none".
        Call `encoder:setRenderPipelineState(otherPipeline)` between draws to change shaders while
        keeping the current bindings and depth contents. The initial pipeline determines whether
        the pass has depth. All pipelines in it must use "none", or all must use "less" or "lessEqual".

        For shadow mapping, allocate a persistent map with `metal.makeDepthTexture(width, height)`.
        Compile the light's vertex function with `metal.makeDepthPipelineState(source, vertexName, options)`.
        Call `metal.renderDepth(pipeline, map, encode)` to clear depth to 1 and store the nearest surfaces.
        In the camera pass bind the map to a `depth2d<float>` shader argument and a comparison sampler from
        `metal.makeSamplerState("linear", "clampToEdge", "lessEqual")`. Use `sample_compare` with the
        receiver's light-space depth. A live shadow pass shares the frame command buffer with presentation.

        Upload a tightly packed, top-row-first BGRA8 image with `metal.makeTexture(width, height, bytes)`.
        To replace pixels in an uploaded or rendered texture, call
        `texture:writeRegion(x, y, width, height, bgraBytes)` between render passes.
        Use zero-based top-left coordinates, positive dimensions, and four bytes per texel with no row padding.
        An offscreen write completes before returning. A live write takes effect for later passes in the frame.
        Bind it with `encoder:setFragmentTexture(slot, texture)` and bind a sampler with
        `encoder:setFragmentSamplerState(slot, metal.makeSamplerState("linear", "clampToEdge"))`.
        The vertex stage has matching `setVertexTexture` and `setVertexSamplerState` methods.
        Samplers also accept "nearest" filtering and "repeat" or "mirrorRepeat" addressing.
        Pass "alpha" or "premultipliedAlpha" as the fourth pipeline argument for source-over blending.
        Use `metal.renderInto(pipeline, target, encode)` to draw over existing pixels. Pass "clear" as the
        fourth argument to clear first. A subsequent pass can sample the target as an ordinary texture.
        Within each pass, bind distinct textures for the source and destination.

        For a deferred geometry pass, declare `colorFormats = {"bgra8Unorm", "rgba16Float"}` in the
        pipeline options and return fragment outputs annotated with `[[color(0)]]` and `[[color(1)]]`.
        Create both textures with `metal.makeRenderTexture(width, height, format)`, then call
        `metal.renderInto(pipeline, {albedo, normalDepth}, encode, "clear")`. Supply distinct textures of
        matching dimensions in the declared order. Both share the depth test and can be sampled in a
        later lighting pass. RGBA16Float uses eight packed bytes per texel for readback and region uploads.
        The final presentation pipeline uses one BGRA8 output.

        Create mipmapped textures with metal.makeTextureDescriptor. For example:
        `metal.makeTextureDescriptor{type = "2dArray", width = 64, height = 64, arrayLength = 4, mipmapLevelCount = 7}`.
        Select a layer or mip with `metal.makeTextureView(texture, {type = "2d", baseSlice = 1, baseLevel = 2})`.
        Use `texture:generateMipmaps()` after uploading the base level. Volumes use type "3d" and a depth.
        Region writes and readback accept a final subresource table with level, slice, z and depth.
        Use `metal.compute3D(kernel, w, h, d, buffers, textures, options)` for a native 3D grid.
        Optional threadsPerThreadgroup = {x, y, z} and threadgroupMemory = {[0] = bytes} configure a dispatch.

        Check metal.supportsTextureSampleCount(n), then set sampleCount for automatic MSAA resolve in render or present. For explicit
        resolves use renderInto with {loadAction = "clear", resolve = target}. Pipeline options also include
        stencil, cullMode and frontFacingWinding. Render encoders can setStencilReferenceValue, setCullMode
        and setFrontFacingWinding between draws.

        Allocate private heap storage with `local heap = metal.makeHeap(bytes)` and
        `metal.makeHeapBuffer(heap, length)`, or pass heap to makeTextureDescriptor.
        Bind read-only resource structs with `metal.makeArgumentBuffer(pipeline, slot, members, stage)`.
        Member keys are MSL resource IDs. Use setVertexArgumentBuffer, setFragmentArgumentBuffer,
        setMeshArgumentBuffer, or pass the handle at its compute buffer slot.

        Outside a frame, use `local command = metal.newCommandQueue():commandBuffer()`. Inside
        `command:encode(function(c) ... end)` encode render and compute passes or call
        `c:blit(function(b) ... end)` for GPU copies and fills. Call commit(), then waitUntilCompleted()
        before consuming results on the CPU. The same blit methods work on `metal.frameCommandBuffer()`
        during a live frame. Use metal.newFence() for encoder dependencies and metal.newSharedEvent()
        for event signaling. For Metal 4 compute, check `metal.supportsMetal4()`, create a queue with
        `metal.makeMetal4CommandQueue()`, then call `metal.submitMetal4(queue, kernel, w, h, d, buffers, textures)`
        outside a recording scope. It also accepts an ordered list of compute dispatches.

        ## Live Metal canvas

        Return `ui.canvas{ id = "scene", height = 240, on_frame = function(frame) ... end }` for a
        live MetalKit surface. Each callback receives `frame.elapsed` in seconds and `frame.width`
        and `frame.height` in drawable pixels, including after a resize. The view requests 30 fps.
        Compile pipelines and create reusable resources outside the callback. Inside it, encode any
        intermediate passes with `metal.renderInto` or `metal.render`, then draw to the surface with
        `metal.present(pipeline, function(encoder) ... end)` exactly once. All passes share one
        command buffer. Lua returns before GPU completion and the applet tree is built separately.
        A frame supports up to 16 passes including compute dispatches, region uploads and presentation. Pixel readback requires a completed
        frame. Frame errors pause the canvas and show their message until the applet renders again.

        The canvas takes the available width and defaults to 240 points tall. For a scene that fills the window,
        leave `height` out, set `max_height = "fill"` and give the root stack `scroll = false`; a number instead
        of `"fill"` limits it. In a scrolling applet there is no height to fill, so it stays at 240, and a
        `height` always wins. Depth and multisample attachments are the size of the drawable and count towards
        the 256 MiB of live textures an applet may hold. Depth is 4 bytes a pixel, 56 MiB in a full-screen 5K
        window; `sampleCount` multiplies both colour and depth, so 4 samples fit up to about 8 million pixels.

        Set `interactive = true` on a live canvas to receive `frame.input`. Click the canvas to take
        control. Escape returns focus to the host immediately. Clicking away, switching windows, or
        removing the canvas clears held controls. Each canvas has its own input.

        - `input.captured` tells whether the canvas has control.
        - `input.x` and `input.y` are drawable pixels from the top left. A drag can go outside the canvas.
        - `input.keys.down.w` tests a held key. Use `pressed` and `released` for transitions since the
          previous frame. Both can be true for a quick tap. Letter keys use lowercase names. Arrows are
          `left`, `right`, `up`, `down`. Other names include `space`, `return`, `tab`, `backspace`,
          `delete`, printable ASCII characters, and `keyN` for other macOS virtual key codes.
        - `input.buttons` has the same three tables. Button names are `left`, `right`, `middle`,
          then `button3` and up. An absent entry means false.
        - `input.scrollX` and `input.scrollY` accumulate native scrolling deltas for this tick.
          `input.shift`, `input.control`, `input.option` and `input.command` report modifier state.

        ## Metal canvas

        `ui.canvas` draws a depth-tested triangle list on the Mac's GPU. Supply Metal Shading Language
        source as a string. Define `canvas_vertex` and `canvas_fragment`.
        Use `vertex_id` for geometry. Both stages receive a `constant float4&` at buffer 0 containing
        drawable width and height in pixels, elapsed seconds, and the number passed as `value`.
        These are the only bound resources. Metal clip-space depth runs from 0 to 1.
        `vertices` defaults to 3 and accepts multiples of 3 through 65535. Source is limited to 65536 bytes.
        The canvas defaults to 240 points tall, or fills the height as a live canvas does, and redraws on
        changes. Set `animated = true` for 30 fps.
        Shader compiler errors appear in the canvas. This rotating tetrahedron is a complete applet:

        ```lua
        local shader = [=[
        #include <metal_stdlib>
        using namespace metal;
        struct Vertex { float4 position [[position]]; float4 color; };

        vertex Vertex canvas_vertex(uint i [[vertex_id]], constant float4& frame [[buffer(0)]]) {
            constexpr float3 points[] = {float3(0,1,0), float3(-1,-0.6,0.6),
                                         float3(1,-0.6,0.6), float3(0,-0.6,-1)};
            constexpr uint indices[] = {0,1,2, 0,2,3, 0,3,1, 1,3,2};
            constexpr float4 colors[] = {float4(1,0.4,0.2,1), float4(0.1,0.7,1,1),
                                         float4(0.2,0.9,0.5,1), float4(1,0.8,0.3,1)};
            float3 p = points[indices[i]];
            float angle = frame.z + frame.w;
            float x = cos(angle)*p.x + sin(angle)*p.z;
            float distance = 3 + sin(angle)*p.x - cos(angle)*p.z;
            return {float4(2*x*frame.y/frame.x, 2*p.y, distance-1, distance), colors[i/3]};
        }

        fragment float4 canvas_fragment(Vertex v [[stage_in]]) { return v.color; }
        ]=]
        function render()
          return ui.canvas{ shader = shader, vertices = 12, animated = true, height = 300 }
        end
        ```

        ## Charts

        `ui.chart{ ... }` draws data with Swift Charts. Its children are marks, and row-based marks take their rows as
        `data`: a list of rows, each a table keyed by column name. `x`, `y` and `series` name columns of those rows
        (default `"x"` and `"y"`); rows with no value in either are skipped.

        ```lua
        function render()
          local sales = load_sales()             -- rows with the columns month, region and total
          local picked = ui.get("sales")          -- the month the person clicked, or nil
          return ui.vstack{ padding = 16, spacing = 12,
            ui.chart{ id = "sales", height = 240, y_label = "Revenue", selectable = true,
              ui.bar{ data = sales, x = "month", y = "total", series = "region" },
              ui.rule{ "Target", y = 5000, dash = true },
            },
            picked and ui.text{ "Orders in " .. picked, font = "headline" },
          }
        end
        ```

        | Mark | Draws | Settings |
        |---|---|---|
        | `bar` | a bar per row | `data`, `x`, `y`, `series`, `stack` (`stacked`, `grouped`, `normalized`, `centered`, `none`), `width`, `corner_radius`, `labels` |
        | `line` | a line through the rows, one per series | `data`, `x`, `y`, `series`, `curve` (`linear`, `smooth`, `monotone`, `step`, `step_start`, `step_end`), `width`, `dash`, `symbol`, `size`, `labels` |
        | `area` | a filled area | `data`, `x`, `y`, `series`, `stack`, `curve` |
        | `point` | a dot per row | `data`, `x`, `y`, `series`, `size`, `labels` |
        | `rule` | a straight line at one value | main text labels it; `x` or `y` is the value, `width`, `dash` |
        | `rectangle` | heatmap cells or bounded rectangles | `data`, `x`, `y`, optional endpoint columns, `color_by` |
        | `sector` | a pie or donut slice per row | `data`, `angle` (column of sizes), `series` (column of names), `inner_radius` (0 to 0.95, above 0 is a donut), `gap`, `labels` |

        - Every mark takes `color`, `opacity` and `hidden`. `labels = true` writes each value on its mark; keep it
          for charts with few rows.
        - A mark's main text names it in the legend, which is how several marks share one chart:
          `ui.line{ "Actual", data = a }, ui.line{ "Forecast", data = f, dash = true }`. With `series`, the names come
          from that column instead.
        - A bar chart turns horizontal when `x` is the number and `y` the category.
        - Use paired columns `x_start` and `x_end`, or `y_start` and `y_end`, for interval geometry. A
          horizontal floating bar takes two x bounds and one y category. An uncertainty ribbon takes x plus
          two y bounds. A rectangle with bounds on both axes fills that exact region. A data-backed rule with
          bounds draws one whisker per row. Combine a narrow rectangle and whisker for a candlestick or box plot.
        - `ui.point` takes `size_by` and `shape_by` column names for bubble areas and symbol shapes.
          Shapes include circle, square, triangle, diamond, pentagon, plus, cross and asterisk.
          `color_by` maps numeric values to a heatmap or takes row colors. The chart can fix `color_min`
          and `color_max`, and choose `color_low` and `color_high` for the endpoints of the gradient.
        - Layer sector marks with disjoint `inner_radius` and `outer_radius` ratios for concentric rings.
          `inner_radius_by` and `outer_radius_by` name per-row radius columns. Keep sector charts separate
          from Cartesian marks.

        Chart settings:

        - `x_type`, `y_type`: `"category"`, `"number"` or `"date"`. Left out, an axis is numeric when every value on
          it is a number and a category axis otherwise. Dates must be asked for: `x_type = "date"` reads
          `YYYY-MM`, `YYYY-MM-DD`, `YYYY-MM-DD HH:MM:SS` (optionally ending in `Z` or `+hh:mm`) and Unix seconds.
          `x_unit` (`minute`, `hour`, `day`, `week`, `month`, `year`; default `day`) is the width of a bar on a date axis.
        - `x_label`, `y_label`; `x_axis = false` or `y_axis = false` hides an axis.
        - `y_min` with `y_max` (and `x_min` with `x_max`) fix a numeric or date axis; `y_zero = false` lets it start away
          from zero.
        - `legend`: `top`, `bottom`, `leading`, `trailing` or `hidden`. It appears by itself when there are series.
        - `colors`: a list for the series in the order the data first names them, and/or a colour per name:
          `colors = { "accent", "#F47230", Refunds = "bad" }`. Without it the renderer uses eight colours chosen to stay
          apart for colour-blind readers; order your rows the same way every time so a series keeps its colour.
        - `height` defaults to 220.
        - `selectable = true` lets the person click a value: `ui.get(id)` is then the clicked value on the category
          axis exactly as the data gave it (the x value, the y value for horizontal bars, the slice name for a pie),
          or `nil`. Clicking it again clears it. Every click renders the applet again, after `on_change(value)` if
          the chart has one; `value = ...` sets what is picked.
        - `x_format` and `y_format` support `integer`, `decimal`, `percent`, `scientific`, `currency:USD`
          (or another currency code), `date`, `time`, `datetime`, and date format patterns. Use
          `x_ticks` or `y_ticks` for explicit tick values. Set `x_grid` or `y_grid` to false to hide the
          grid, or to a list to draw grid lines at those coordinates.
          Set `x_scale` or `y_scale` to `"log"` for positive logarithmic values,
          `"sqrt"` for square root or `"power"` with a positive `x_exponent` or `y_exponent`.
          Square-root and power scales accept nonnegative values. Use `"symlog"` for signed values
          spanning several orders of magnitude. An optional positive `x_slope` or `y_slope` sets the
          slope at zero (default 1). The same scale options apply to y2 and z.
        - A numeric tick interval such as `y_ticks = 5` spaces ticks in source units. On a date axis,
          `x_ticks = "month", x_tick_count = 3` requests a tick every three calendar months.
          The units are second, minute, hour, day, week, month, quarter and year. Dense recurrences
          use a whole multiple of the requested interval to keep ticks readable. Set an axis's
          `_label_orientation` to automatic, horizontal, vertical or verticalReversed and
          `_label_collision` to automatic, greedy, truncate or disabled.
        - Set chart-wide series mappings with `strokes = {Actual = {width = 2, dash = {6, 3}}}`,
          `symbols = {Actual = "diamond"}`, or `symbol_sizes = {Actual = 60}`. A point chart with
          `size_by` can set `size_range = {16, 120}` to scale observed values into symbol areas.
          A line's `dash` can also be a list of lengths. Use `curve = "cardinal"` with optional
          `tension` or `curve = "catmull_rom"` with optional `alpha` to tune interpolation.
        - `scroll = "x"`, `"y"` or `"both"` enables native chart scrolling. For a date axis, a window of
          seven days is `x_window = 7 * 86400`. `x_scroll` sets the starting coordinate and `x_snap`
          sets a numeric interval or a calendar unit such as `"day"`. The same options work for y.
          Use `x_scroll_id` or `y_scroll_id` to bind a unique control ID. Read the current position with
          `ui.get(id)` or move the window from a handler with `ui.set(id, position)`. Dates report Unix seconds.
        - `selection = "point"` picks in both dimensions. Give the point mark a `key` column to read a
          stable row ID from `ui.get(chart_id)`. `selection = "range"` selects a numeric or date interval
          by dragging and returns `{lower = ..., upper = ...}`, with dates expressed as Unix seconds.
          Use `selection_axis = "y"` for a vertical range. Without a key column, point selection returns
          named fields `mark`, `row`, `x` and `y`, with a one-based row number. Use the same table shape
          with `value` to initialize a selection or `ui.set(chart_id, value)` to change it from a handler.
        - Pointing at a chart shows the values there. Set a mark's `tooltip` to a column name to show
          the script's own text for a row. Set `tooltip = false` on the chart to hide the hover popover.

        - Use a secondary numeric y axis for a series with its own units. Each side can infer its domain. For example, set
          `y_min = 0, y_max = 100, y2_min = 0, y2_max = 1, y2_label = "Margin", y2_format = "percent"`
          on the chart and `y_axis = "secondary"` on the margin mark. Secondary marks share the x axis.
          Set `y2_scale` and `y2_exponent` for their scale, and `y2_ticks` or `y2_grid` for tick and grid placement.
          Labels, tooltips and selected point identities report their source values. Overlays, drag bounds
          and gesture coordinates use the primary scale. Secondary bars and areas use explicit vertical
          intervals, with a baseline at zero or the nearest domain edge when zero is outside the domain.
        - Place callouts with `annotations = {{x = 3, y = 12, label = "Peak", position = "top"}}`.
          Positions are top, bottom, leading, trailing or center. Set spacing in points. For a styled label,
          supply `content = {text = "Peak", symbol = "star.fill", color = "accent", size = 12, weight = "bold"}`.
          For a full layout, set `content = ui.hstack{...}` in a callout or legend entry. Embedded controls use ordinary
          IDs and handlers. The optional styled-label background is a color. For plot-coordinate geometry, use `overlays` records with
          `kind = "crosshair"` (x, y or both), `"point"` (x and y), or `"line"` or `"rectangle"`
          (x, y, x_end, y_end). Appearance options include color, fill, width, dash, size and opacity.
        - Tick lists can mix values and records, e.g. `x_ticks = {0, {value = 1, label = "Launch",
          color = "accent", grid = true, tick = true}, 2}`. A tick accepts the same styled content as a
          callout. Override the legend with `legend_entries = {{series = "Mean", label = "Daily mean"},
          {label = "Threshold", color = "orange", symbol = "flag.fill"}}`.
        - Use `selection = "points"` to toggle individual rows by clicking. Its value is a list of row
          keys or point identity tables. Use `selection = "brush"` to drag across two numeric or date axes.
          The result contains `x_lower`, `x_upper`, `y_lower`, `y_upper` and `points` (the selected
          row keys or identities). Setting the four bounds from Lua recomputes membership.
        - Use `on_plot_tap = function(p) ... end` or `on_plot_drag = function(p) ... end` for custom
          2D plot actions. Cartesian events carry the plot's x and y values. A completed drag
          also supplies start_x and start_y. Use on_plot_drag_changed for live updates during a drag.
          Intermediate positions are coalesced when the script is busy. Dates use Unix seconds.
        - `on_plot_hover(p)` receives the latest pointer position and receives nil when the pointer leaves.
          `on_plot_zoom(p)` receives the pinch anchor and final magnification in `p.scale` (1 is unchanged).
          Use `on_plot_zoom_changed(p)` for coalesced updates during the pinch. Both callbacks
          give the anchor at the start of the pinch and cumulative magnification. To zoom smoothly,
          divide the starting window by p.scale and commit the new window when the pinch ends.
          On pies and donuts these handlers and tap/drag report `angle` (degrees clockwise from the top),
          `radius` (1 at the outer plot circle), and `slice` (nil in gaps). Drags include starting values
          with a `start_` prefix.
        - On a 2D Cartesian chart, use `plot_queries = {{id = "a", x = "Monday", pixel_y = 40}}`
          with `on_plot_geometry(g)`. Each query can supply x, y, pixel_x or pixel_y independently.
          `g.results.a.pixel_x` gives the category center. Its `x_start` and `x_end` give the
          plot positions of its edges when available. `g.results.a.y` gives the data value at 40
          points below the top of the full plot. The opposite axes work the same way. Dates return
          Unix seconds. Unresolved fields are nil. Coordinates use the primary axes and logical
          points. The callback reports changes after layout. It includes the full plot's width,
          height and origin_x/origin_y in the chart overlay, and the visible viewport's visible_x,
          visible_y, visible_width and visible_height in full-plot coordinates.
        - Use `accessibility_label` and `accessibility_value` on a mark for spoken text, or
          `accessibility_label_by` and `accessibility_value_by` to read different text for each row.

        Chart data shares the applet's Lua memory, execution and value-transfer budgets. Use vectorized
        drawing for large collections. The number of rows that fit depends on the fields each row carries.

        ### Histograms, functions and 3D

        `ui.number_bins(values, {count = 10})` returns rows with `lower`, `upper` and `count`. To supply
        boundaries, use `{thresholds = {0, 5, 10, 25}}`. Observations outside that range are excluded.
        Each interior boundary belongs to the bin on its right, and the final bin includes the last boundary.
        `ui.date_bins(values, {unit = "month"})` accepts date strings or Unix seconds and returns bounds in
        Unix seconds. Calendar units are minute, hour, day, week, month or year. Both helpers include empty
        bins between boundaries within the runtime value-transfer budget. For unequal histogram widths, divide each count
        by its bin width and draw a rectangle from zero to that density.

        `ui.line{fn = math.sin, x_min = -3, x_max = 3, samples = 128}` plots a function. `ui.area`
        accepts the same settings. Samples run during the Lua render. Line and area functions require at least two samples,
        defaulting to 128, within the applet budgets. Set `vectorized = true`
        on a chart or mark to request collection-based drawing for bar, line, area, point, rule, rectangle and
        sector data. Marks that need individual annotations or symbols use the per-row renderer.

        An area function can return both bounds at each sample, for example
        `ui.area{x_min=0, x_max=10, fn=function(x) return x - 1, x + 1 end}`.
        For a parametric line, set `t_min` and `t_max` and return both coordinates:
        `ui.line{t_min = 0, t_max = 2 * math.pi, fn = function(t) return math.cos(t), math.sin(t) end}`.
        Sample order follows t through turns, loops and repeated x values.

        On macOS 26 and later, `ui.chart{dimension = 3, ...}` displays 3D content. Give a point mark numeric
        x, y and z columns. Use `ui.surface{fn = function(x, z) return math.sin(x) * math.cos(z) end,
        x_min = -3, x_max = 3, z_min = -3, z_max = 3, samples = 24}` for a height field. Surface samples
        specify the resolution on each axis (at least 2, default 32; 24 means 576 evaluations). A surface
        also accepts `data` with one height for every pair of x and z coordinates in a rectangular grid.
        A 3D rule spans one axis, such as `ui.rule{x_start = 0, x_end = 10, y = 2, z = 1}`. A 3D rectangle
        spans two axes and has a constant coordinate on the third. The chart options `z_min`, `z_max`
        and `z_label` configure the depth axis. Native 3D charts require Metal. Interactive selection and anchored callouts use a
        projected SwiftUI view, whose lighting can differ from native 3D. See the Chart Techniques gallery applet.

        On a 3D chart, clicking with point selection can also inspect a surface, rule or plane.
        Surface hits return the mark ID, row 1 and the interpolated x, y and z on the rendered
        surface. Rules and planes return the selected row key or identity. Brush selection
        operates on point rows.

        A 3D point chart accepts `selection = "point"`, `"points"`, or `"brush"`. Brush selection
        returns the keys of points inside the dragged screen rectangle in the current camera view.
        With brushing and camera rotation enabled, drag to select and Option-drag to rotate.
        Unkeyed points return mark, row, x, y and z. Supply `x_ticks`, `y_ticks` and `z_ticks`, as well
        as per-axis grid and format options, to customize the three axes. Depth supports `z_scale` and `z_exponent`.
        To anchor an annotation, supply
        all three coordinates, for example `annotations = {{x=1, y=4, z=2, label="Peak"}}`.

        Enable drag rotation with `camera_interactive = true`. Set `camera_pose` to default, front, back,
        top, bottom, left or right, or supply `camera_azimuth` and `camera_inclination` in degrees.
        `camera_projection` accepts automatic, orthographic or perspective. Give the chart a unique
        `camera_pose_id` to read or set `{azimuth = ..., inclination = ...}` through ui.get and ui.set.
        Binding a pose enables rotation by default. Set camera_interactive to false for script-only control.
        3D points support sphere, cube, cone and cylinder symbols, a per-row shape_by column, and
        symbol_rotation_x/y/z in degrees. Surfaces accept `surface_style = "solid"`, `"height"` or
        `"normal"`, plus roughness and metalness from zero to one. For a height gradient, set both
        surface_low_color and surface_high_color, optionally with surface_y_min and surface_y_max.

        ## Handlers

        `on_tap()`, `on_change(value)`, `on_submit(value)`, `on_hover(inside)` and, on a table, `on_open(key)`.
        Text, slider and colour changes arrive a moment after the person stops typing or dragging. A `confirm` setting
        asks before `on_tap` runs. In a handler, `ui.alert`, `ui.focus` and `ui.scroll_to` act once it has finished.

        - A global `on_load()` runs after the script's top level each time the script starts, including after it is
          edited. It is a handler, so it may start runs and write files.
        - `timer.every(seconds, fn)` calls `fn` as a handler every so often (at least 1 second apart, at most 16
          timers) and returns an id for `timer.cancel(id)`. Start timers at the top level, in `on_load` or in a
          handler, not in `render()`. A tick waits while the last one is still to run, and the applet renders after
          each one. Timers do not tick while the applet is off screen.

        ## Runs

        When the host gives the script run functions, such as `shell.run(command, options)`, a handler starts a run
        and gets its id. Options are `{ timeout = seconds, lane = "name", on_output = function(text, run) ... end,
        on_done = function(run) ... end }`.

        - Runs in a lane go one at a time, in the order they were asked for; runs in different lanes go side by side.
          Without a `lane` a run goes in `"default"`. Put polling in its own lane so it does not wait behind a deploy.
        - `on_output(text, run)` hears what a run printed since it was last called, a few times a second while the
          run goes, when the host's runner reports output as it comes. `run.output` holds what it printed so far.
        - `on_done(run)` runs once it ends. `run` has `id`, `state` (`queued`, `running`, `done`, `failed`,
          `cancelled`), `ok`, `lane`, `output`, `error`, `exit_status`, `timed_out` and times in seconds.
        - `runs.get(id)`, `runs.list()` (newest first), `runs.last()`, `runs.busy(lane)` (any lane when nil) and
          `runs.cancel(id)`. At most 8 runs wait or run at once.
        - A run outlives a reload of the script, but its `on_output` and `on_done` do not. Check `runs.busy(lane)`
          in `on_load` before starting a run that may still be going.

        ## Files

        Paths are relative to the project's files, the folder supplied by the host. A path cannot leave that
        folder or reach `.git`.

        - `fs.read(path)` returns a file's text, or `nil` when there is no such file (at most 4 MB of UTF-8).
        - `fs.read_json(path)` returns a JSON file as Lua values, or `nil` when it is missing. An object is a table keyed
          by name and an array a list. `null` is left out of an object, and is `false` in a list.
        - `fs.read_csv(path)` returns a CSV file as a list of rows keyed by the header's names, or `nil` when it is
          missing. Cells that read as numbers are numbers; empty cells are absent from their row. Pass a separator as a
          second argument for other formats: `fs.read_csv("runs.tsv", "\t")`. One read takes 50,000 cells. The rows go
          straight into a table's or a chart mark's `data`.
        - `fs.exists(path)` is true when something is there.
        - `fs.list(path)` returns a folder's entries in name order, each `{ name, path, is_dir, size, modified }`, with
          `modified` in seconds since 1970. `fs.list("")` lists the project's files. Hidden entries are left out.
        - `fs.write(path, text)` and `fs.write_json(path, value)` replace a file (at most 1 MB), making the folders on
          the way. They work only in handlers.

        A missing file is `nil`, not an error, so write `fs.read_csv(path) or {}` and say in the interface what to run
        to produce it.

        ## Modules

        `require(name)` loads another Lua file of the project's files, so a large applet can share helpers between
        scripts. A name is dot-separated parts of letters, digits, `_` and `-`: `require("lib.stats")` looks for
        `lib/stats.lua`, then `lib/stats/init.lua`, first in the folder that holds the script and then from the root of
        the project's files. Modules obey the same rules as the `fs` functions: they cannot leave the project's files or
        reach `.git`, and each may be 256 KB.

        ```lua
        -- lib/stats.lua
        local M = {}
        function M.mean(rows, key)
          local total = 0
          for _, row in ipairs(rows) do total = total + row[key] end
          return #rows > 0 and total / #rows or 0
        end
        return M

        -- the applet
        local stats = require("lib.stats")
        ```

        - A module runs once per interpreter, as a function of the same globals as the script, given its name as `...`.
          What it returns (`true` when nothing) is what every `require` of that name returns.
        - A module that fails to load or compile fails the `require` with the file and line. A module that requires
          itself, directly or through others, is an error.
        - Changing a module, or adding a file a `require` looked for, loads the script again from the start.
        - Keep modules in a folder of their own, such as `lib/`, so the host does not take them for applets.

        ## JSON

        - `json.decode(text)` returns JSON text as Lua values: an object as a table keyed by name, an array as a list.
          `json.encode(value)` writes Lua values as JSON text. A table with named fields encodes as an object, a list as
          an array, and an empty table as `{}`.

        ## Sandbox and limits

        Available: base, table, string, math, utf8 and print.
        `require` loads only Lua files of the project's files, as source text.
        Not available: `io`, `os`, `package`, `load`, coroutines, `__gc`, and any file outside the project;
        the script itself reaches no network.
        Each load, handler and render may run for 2 seconds and 20 million instructions; the script may use 32 MB;
        an interface may have 2,000 elements and 20,000 table cells and log lines; a script may be 256 KB.

        ## Errors

        A script that fails to load shows its error instead of the applet. A failing `render()` keeps the last good
        interface on screen with the error above it. A failing handler shows the error and renders again.
        """#

    /// The headings of the chapters a host is likeliest to rewrite for what it gives scripts.
    public enum ChapterTitle {
        /// How a script is laid out, with an example that reads and saves files and keeps `State`.
        public static let shape = "Shape of a script"
        /// What the script can run through the host's runner.
        public static let runs = "Runs"
        /// The `fs` functions.
        public static let files = "Files"
        /// `require`.
        public static let modules = "Modules"
        /// What a script can reach and how long it may run.
        public static let sandbox = "Sandbox and limits"
    }

    /// One chapter of the manual: its heading, and its text with the heading line included.
    public struct Chapter: Hashable, Sendable {
        public let title: String
        public let text: String
    }

    /// The manual's chapters in order. The first is the title and introduction, before any `##` heading.
    public static let chapters: [Chapter] = text.components(separatedBy: "\n## ").enumerated().map { index, part in
        let body = part.trimmingCharacters(in: .newlines)
        let title = index == 0 ? "" : String(body.prefix { !$0.isNewline })
        return Chapter(title: title, text: index == 0 ? body : "## " + body)
    }

    /// The manual as a host gives it to agents: each chapter whose heading is a key of `replacements` gives way to
    /// the text given for it, or is left out when that is nil, and `appending` chapters follow at the end. A
    /// replacement or appended chapter starts with its own `## ` heading.
    public static func text(replacing replacements: [String: String?] = [:], appending: [String] = []) -> String {
        let kept = chapters.compactMap { chapter -> String? in
            guard let replacement = replacements[chapter.title] else { return chapter.text }
            return replacement?.trimmingCharacters(in: .newlines)
        }
        let added = appending.map { $0.trimmingCharacters(in: .newlines) }
        return (kept + added).joined(separator: "\n\n")
    }
}
