import Foundation
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletTableTests {
    // MARK: - Sorting

    @Test func sortingPutsNumbersInOrderTextAsFinderDoesAndEmptyCellsLast() {
        let rows = [
            row(0, "item 10", 3),
            row(1, "item 2", nil),
            row(2, .null, 1),
            row(3, "Item 1", 20),
        ]
        let byName = AppletTableSort(index: 0, field: "name")
        #expect(rows.sorted(by: byName).map(\.id) == [3, 1, 0, 2])
        var bySize = AppletTableSort(index: 1, field: "size")
        #expect(rows.sorted(by: bySize).map(\.id) == [2, 0, 3, 1])
        bySize.order = .reverse
        #expect(rows.sorted(by: bySize).map(\.id) == [3, 0, 2, 1])
        #expect(rows.sorted(by: nil).map(\.id) == [0, 1, 2, 3])
    }

    @Test func sortingOrdersTheRowsUnderEachRowToo() {
        var parent = row(0, "b", 1)
        parent.children = [row(1, "z", 1), row(2, "a", 1)]
        let rows = [parent, row(3, "a", 1)]
        let sorted = rows.sorted(by: AppletTableSort(index: 0, field: "name"))
        #expect(sorted.map(\.id) == [3, 0])
        #expect(sorted[1].children?.map(\.id) == [2, 1])
    }

    @Test func aColumnSortsWhenItOrItsTableSaysSoButAButtonColumnNever() {
        let table = AppletNode(id: "t", kind: .table, props: ["sortable": .bool(true)])
        let name = AppletNode(id: "name", kind: .column, props: ["label": .string("Name")])
        let fixed = AppletNode(id: "fixed", kind: .column, props: ["field": .string("x"), "sortable": .bool(false)])
        var button = AppletNode(id: "b", kind: .column, props: ["symbol": .string("trash")])
        button.handlers = ["tap"]
        #expect(AppletTableSort(column: name, at: 0, in: table).isEnabled)
        #expect(AppletTableSort(column: name, at: 0, in: table).field == "Name")
        #expect(!AppletTableSort(column: fixed, at: 1, in: table).isEnabled)
        #expect(!AppletTableSort(column: button, at: 2, in: table).isEnabled)

        let plain = AppletNode(id: "p", kind: .table)
        let opted = AppletNode(id: "o", kind: .column, props: ["field": .string("x"), "sortable": .bool(true)])
        #expect(!AppletTableSort(column: name, at: 0, in: plain).isEnabled)
        #expect(AppletTableSort(column: opted, at: 0, in: plain).isEnabled)
    }

    @Test func theCurrentSortIsThePersonsPickOrElseTheTablesSetting() {
        let table = AppletNode(
            id: "t",
            kind: .table,
            props: ["sort": .string("size"), "sort_order": .string("descending")]
        )
        let columns = [
            AppletTableSort(index: 0, field: "name"),
            AppletTableSort(index: 1, field: "size", isEnabled: false),
            AppletTableSort(index: 2, field: "size"),
        ]
        let initial = AppletTableSort.current(of: table, stored: nil, columns: columns)
        #expect(initial?.index == 2)
        #expect(initial?.order == .reverse)

        let picked = AppletTableSort.current(of: table, stored: .list([.string("name"), .bool(true)]), columns: columns)
        #expect(picked?.index == 0)
        #expect(picked?.order == .forward)
        #expect(picked?.value == .list([.string("name"), .bool(true)]))
        #expect(AppletTableSort.current(of: table, stored: .list([.string("gone"), .bool(true)]), columns: columns) == nil)
        #expect(AppletTableSort.valueID(of: table) == "_sort:t")
        #expect(AppletTableSort.valueID(of: AppletNode(id: "x", kind: .text)) == nil)
    }

    @Test func renderReadsTheSortThePersonPicked() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local files = { { name = "b", size = 2 }, { name = "a", size = 10 } }
            function render()
              local sort = ui.sort("files")
              local text = sort and (sort.field .. (sort.ascending and " up" or " down")) or "none"
              return ui.vstack{
                ui.table{ id = "files", data = files, key = "name", selectable = true, sortable = true,
                  sort = "size", sort_order = "descending",
                  ui.column{ "Name", field = "name" },
                  ui.column{ "Size", field = "size" },
                },
                ui.text{ text, id = "sort" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)
        #expect(session.node("sort")?.string("label") == "none")

        // ui.sort reads the table's own setting once it has been drawn.
        session.refresh()
        try await settled { session.node("sort")?.string("label") == "size down" }
        #expect(session.node("sort")?.string("label") == "size down")

        let table = try #require(session.node("files"))
        session.setValue(.string("a"), for: table)
        session.setTableSort(.list([.string("name"), .bool(true)]), for: table)
        try await settled { session.node("sort")?.string("label") == "name up" }
        #expect(session.node("sort")?.string("label") == "name up")
        // The pick follows the row's key, not its place.
        #expect(session.value(for: try #require(session.node("files"))) == .string("a"))
        session.stop()
    }

    @Test func uiSortNamesNoHiddenColumnTheTableCannotSortBy() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local files = { { name = "b", size = 2 }, { name = "a", size = 10 } }
            function render()
              local sort = ui.sort("files")
              return ui.vstack{
                ui.table{ id = "files", data = files, key = "name", sortable = true, sort = "size",
                  ui.column{ "Name", field = "name" },
                  ui.column{ "Size", field = "size", hidden = true },
                },
                ui.text{ sort and sort.field or "none", id = "sort" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)
        session.refresh()
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.node("sort")?.string("label") == "none")
        session.stop()
    }

    // MARK: - Multiple selection

    @Test func uiSetPicksRowsOfATableNotDrawnYetAndRefusesAListForOneThatTakesOneRow() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local rows = { { n = "a" }, { n = "b" }, { n = "c" } }
            show, solo = false, false
            function on_load() ui.set("first", { "c" }) end
            function render()
              local items = {
                ui.table{ id = "first", data = rows, key = "n", selectable = "multiple", ui.column{ "N", field = "n" } },
                ui.table{ id = "one", data = rows, key = "n", selectable = true, ui.column{ "N", field = "n" } },
                ui.button{ "Show", id = "show", on_tap = function() show = true; ui.set("later", { "a", "b" }) end },
                ui.button{ "Solo", id = "solo", on_tap = function() solo = true; ui.set("picked", { "b", "c" }) end },
                ui.button{ "Pick", id = "pick", on_tap = function() ui.set("one", { "a" }) end },
              }
              if solo then
                items[#items + 1] = ui.table{ id = "picked", data = rows, key = "n", selectable = true,
                  ui.column{ "N", field = "n" } }
              end
              if show then
                items[#items + 1] = ui.table{ id = "later", data = rows, key = "n", selectable = "multiple",
                  ui.column{ "N", field = "n" } }
              end
              return ui.vstack{ table.unpack(items) }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)
        #expect(session.value(for: try #require(session.node("first"))) == .list([.string("c")]))

        await session.send(AppletEvent(elementID: "show", name: "tap"))
        #expect(session.problem == nil)
        #expect(session.value(for: try #require(session.node("later"))) == .list([.string("a"), .string("b")]))

        // A table that takes one row, drawn after its list was set, reads the list as the first key.
        await session.send(AppletEvent(elementID: "solo", name: "tap"))
        #expect(session.problem == nil)
        #expect(session.value(for: try #require(session.node("picked"))) == .string("b"))

        await session.send(AppletEvent(elementID: "pick", name: "tap"))
        #expect(session.problem?.message.contains("ui.set takes a list of keys only") == true)
        session.stop()
    }

    @Test func aTableThatTakesOneRowRefusesAListValue() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.table{ id = "t", data = { { n = "a" } }, key = "n", selectable = true, value = { "a" },
                ui.column{ "N", field = "n" } }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.message.contains("takes a list of keys only with selectable") == true)
        session.stop()
    }

    @Test func aTableThatTakesSeveralRowsHoldsTheListOfTheirKeys() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            heard = "none"
            local people = { { id = "p1", name = "Ada" }, { id = "p2", name = "Grace" }, { id = "p3", name = "Edsger" } }
            function render()
              local picked = ui.get("people") or {}
              return ui.vstack{
                ui.table{ id = "people", data = people, key = "id", selectable = "multiple", value = { "p2" },
                  on_change = function(keys) heard = table.concat(keys, ",") end,
                  ui.column{ "Name", field = "name" },
                },
                ui.text{ tostring(#picked), id = "count" },
                ui.text{ heard, id = "heard" },
                ui.button{ "Clear", id = "clear", on_tap = function() ui.set("people", { "p1", "p3" }) end },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let table = try #require(session.node("people"))
        #expect(session.value(for: table) == .list([.string("p2")]))
        let selection = AppletTableSelection(table)
        #expect(selection.mode == .multiple)
        #expect(selection.ids(of: session.value(for: table), in: table.rows) == [1])
        #expect(selection.value(of: [2, 0], in: table.rows) == .list([.string("p1"), .string("p3")]))

        session.setValue(.list([.string("p1"), .string("p2")]), for: table)
        try await settled { session.node("heard")?.string("label") == "p1,p2" }
        #expect(session.node("heard")?.string("label") == "p1,p2")
        #expect(session.node("count")?.string("label") == "2")

        await session.send(AppletEvent(elementID: "clear", name: "tap"))
        #expect(session.value(for: try #require(session.node("people"))) == .list([.string("p1"), .string("p3")]))
        session.stop()
    }

    @Test func aSelectableTableStillTakesOneRow() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.table{ id = "t", data = { { n = "a" }, { n = "b" } }, selectable = true,
                ui.column{ "N", field = "n" } }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        let table = try #require(session.node("t"))
        let selection = AppletTableSelection(table)
        #expect(selection.mode == .single)
        #expect(session.value(for: table) == .null)
        #expect(selection.value(of: [1], in: table.rows) == .number(2))
        #expect(selection.ids(of: .number(2), in: table.rows) == [1])
        #expect(AppletTableSelection(AppletNode(id: "x", kind: .table)).initialValue(nil) == nil)
        session.stop()
    }

    // MARK: - Row actions

    @Test func rowActionsHandTheirHandlersTheRowKeys() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            opened, removed = "none", "none"
            local function keys(value)
              if type(value) == "table" then return table.concat(value, ",") end
              return tostring(value)
            end
            function render()
              return ui.vstack{
                ui.table{ id = "files", data = { { id = "f1" }, { id = "f2" } }, key = "id", selectable = "multiple",
                  on_open = function(value) opened = keys(value) end,
                  row_menu = {
                    ui.button{ "Remove", id = "remove", on_tap = function(value) removed = keys(value) end },
                    ui.divider{},
                    ui.menu{ "More", ui.button{ "Rename", id = "rename" } },
                  },
                  ui.column{ "Id", field = "id" },
                },
                ui.text{ opened, id = "opened" },
                ui.text{ removed, id = "removed" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let table = try #require(session.node("files"))
        #expect(table.children.map(\.kind) == [.column, .button, .divider, .menu])
        #expect(table.handlers.contains("open"))
        #expect(AppletTableRowActions.applies(to: table))
        #expect(session.node("rename") != nil)

        await session.send(AppletEvent(elementID: "files", name: "open", value: .list([.string("f2")])))
        #expect(session.node("opened")?.string("label") == "f2")
        await session.send(AppletEvent(elementID: "remove", name: "tap", value: .list([.string("f1"), .string("f2")])))
        #expect(session.node("removed")?.string("label") == "f1,f2")
        session.stop()
    }

    @Test func aRowMenuMustBeAList() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.table{ id = "t", data = {}, row_menu = ui.button{ "Remove", on_tap = function() end },
                ui.column{ "N", field = "n" } }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.message.contains("row_menu on 't' must be a list such as") == true)
        session.stop()

        let strings = try folder.write("""
            function render()
              return ui.table{ id = "t", data = {}, row_menu = { "Remove" }, ui.column{ "N", field = "n" } }
            end
            """, to: "Applets/Strings.lua")
        let other = AppletSession(script: strings, files: folder.url)
        await other.reload()
        #expect(other.problem?.message.contains("row_menu on 't' holds only ui.button") == true)
        other.stop()
    }

    @Test func aSortNoColumnSortsByIsNoSort() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local files = { { name = "b", size = 2 }, { name = "a", size = 10 } }
            function render()
              local function describe(id)
                local sort = ui.sort(id)
                return sort and (sort.field .. (sort.ascending and " up" or " down")) or "none"
              end
              return ui.vstack{
                ui.table{ id = "plain", data = files, sort = "size", ui.column{ "Size", field = "size" } },
                ui.table{ id = "unknown", data = files, sortable = true, sort = "date",
                  ui.column{ "Size", field = "size" } },
                ui.table{ id = "off", data = files, sortable = true, sort = "size",
                  ui.column{ "Size", field = "size", sortable = false } },
                ui.table{ id = "on", data = files, sort = "size",
                  ui.column{ "Size", field = "size", sortable = true } },
                ui.text{ describe("plain") .. "," .. describe("unknown") .. "," .. describe("off") .. ","
                  .. describe("on"), id = "sorts" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)
        session.refresh()
        try await settled { session.node("sorts")?.string("label") == "none,none,none,size up" }

        // A pick on a column that does not sort is ignored by the table, and so by ui.sort.
        let plain = try #require(session.node("plain"))
        session.setTableSort(.list([.string("size"), .bool(false)]), for: plain)
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.node("sorts")?.string("label") == "none,none,none,size up")
        session.stop()
    }

    @Test func aRowMenuHoldsOnlyActions() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            function render()
              return ui.table{ id = "t", data = {}, row_menu = { ui.text{ "no" } }, ui.column{ "N", field = "n" } }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.message.contains("row_menu on 't' holds only ui.button") == true)
        #expect(!AppletTableRowActions.applies(to: AppletNode(id: "x", kind: .table)))
        session.stop()
    }

    // MARK: - Nested rows

    @Test func aChildrenFieldNestsRowsUnderTheirParent() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            local tree = {
              { name = "Sources", items = { { name = "App.swift", size = 4 }, { name = "Views", items = {
                { name = "Row.swift", size = 2 } } } } },
              { name = "README.md", size = 1 },
            }
            function render()
              return ui.table{ id = "files", data = tree, children = "items", selectable = true,
                ui.column{ "Name", field = "name" }, ui.column{ "Size", field = "size" } }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem == nil)

        let table = try #require(session.node("files"))
        #expect(table.rows.map { $0.cells[0] } == [.string("Sources"), .string("README.md")])
        #expect(table.rows[0].children?.map { $0.cells[0] } == [.string("App.swift"), .string("Views")])
        #expect(table.rows[0].children?[1].children?.map(\.key) == [.number(4)])
        #expect(table.rows[1].children == nil)
        // Without a key, a row's key is its place in the data, parents before their children.
        #expect(table.rows.flattened.map(\.key) == (1...5).map { .number(Double($0)) })
        #expect(table.rows.flattened.map(\.id) == [0, 1, 2, 3, 4])
        #expect(AppletTableSelection(table).ids(of: .number(4), in: table.rows) == [3])
        session.stop()
    }

    @Test func nestedRowsCountTowardTheLimits() async throws {
        let folder = try TemporaryFolder()
        let source = """
            local function rows(count)
              local list = {}
              for i = 1, count do list[i] = { n = i } end
              return list
            end
            mode = mode or "rows"
            function render()
              if mode == "rows" then
                return ui.table{ data = { { n = 0, items = rows(1000) } }, children = "items", ui.column{ "N", field = "n" } }
              elseif mode == "loop" then
                local row = { n = 1 }
                row.items = { row }
                return ui.table{ data = { row }, children = "items", ui.column{ "N", field = "n" } }
              elseif mode == "cells" then
                local wide = {}
                for i = 1, 25 do wide[i] = ui.column{ "C" .. i, field = "n" } end
                wide.data, wide.children = { { n = 0, items = rows(800) } }, "items"
                return ui.table(wide)
              end
              return ui.table{ id = "t", data = { { n = 1, items = "no" } }, children = "items", ui.column{ "N", field = "n" } }
            end
            """
        let script = try folder.write(source, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        #expect(session.problem?.message.contains("has more than 1000 rows") == true)

        for (mode, message) in [
            ("loop", "has more than 1000 rows"),
            ("cells", "more than 20000 table cells"),
            ("bad", "field 'items' of row 1 on 't' must be a list of rows"),
        ] {
            try folder.write("mode = \"\(mode)\"\n" + source, to: "Applets/Main.lua")
            await session.reload()
            #expect(session.problem?.message.contains(message) == true, "\(mode): \(session.problem?.message ?? "")")
        }
        session.stop()
    }

    @Test func nestingKeepsChildrenAfterTheirParentAndDropsMalformedParents() {
        let rows = (0..<4).map { row($0, .string("r\($0)"), nil) }
        let nested = AppletTableRow.nested(rows, parents: [0, 1, 1, 9])
        #expect(nested.map(\.id) == [0])
        #expect(nested[0].children?.map(\.id) == [1, 2])
    }

    // MARK: - Column customization

    @Test func aTablesColumnLayoutOutlivesItsView() {
        let columns = AppletTableColumns()
        var layout = TableColumnCustomization<AppletTableRow>()
        layout[visibility: "size"] = .hidden
        columns.binding(for: "files").wrappedValue = layout
        #expect(columns.binding(for: "files").wrappedValue[visibility: "size"] == .hidden)
        #expect(columns.binding(for: "other").wrappedValue[visibility: "size"] == .automatic)
    }

    // MARK: - Private helpers

    private func row(_ id: Int, _ name: AppletValue, _ size: Double?) -> AppletTableRow {
        AppletTableRow(id: id, key: .number(Double(id + 1)), cells: [name, size.map(AppletValue.number) ?? .null])
    }

    private func row(_ id: Int, _ name: String, _ size: Double?) -> AppletTableRow {
        row(id, .string(name), size)
    }

    private func settled(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
