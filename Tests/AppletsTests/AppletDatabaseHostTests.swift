import Foundation
import LuaSandbox
import Testing
@testable import Applets

/// A host that keeps scripts and their data in a database rather than in files: it gives the script as text, no
/// folder, and a `db` table of its own through `configure`. The scripts are the examples such a host has long taught
/// its agents, so they must keep working as the package grows.
@MainActor
struct AppletDatabaseHostTests {
    @Test func theTaskListExampleReadsAndWritesThroughTheHostsDatabase() async throws {
        let database = StubDatabase()
        let session = try await load(Self.taskList, database: database)

        try await session.perform(.submit(.string("Buy milk")), on: "new")
        try await session.perform(.set(.string("Call Lin")), on: "new")
        try await session.perform(.tap, on: "add")
        try await session.perform(.set(.bool(true)), on: "task-1")

        #expect(session.problem == nil)
        #expect(session.node("_0.0")?.string("label") == "2 tasks")
        #expect(session.value(of: "new") == .string(""))
        #expect(session.value(of: "task-1") == .bool(true))
        #expect(database.tasks.map(\.title) == ["Buy milk", "Call Lin"])
        #expect(database.tasks.map(\.done) == [true, false])
        session.stop()
    }

    @Test func writingFromRenderIsRefusedAsTheBuiltInsAre() async throws {
        let database = StubDatabase()
        let session = AppletSession(source: """
            function render()
              db.exec("insert into task (title) values (?)", "from render")
              return ui.text{ "never" }
            end
            """, name: "Bad", configure: database.configure)
        await session.reload()

        #expect(session.problem?.message.contains("db.exec cannot run inside render()") == true)
        #expect(database.tasks.isEmpty)
        session.stop()
    }

    @Test func theLayoutExampleDrawsTabsAGridAndAPickableTable() async throws {
        let session = try await load(Self.orders, database: StubDatabase())

        try await session.perform(.set(.number(2)), on: "orders")

        #expect(session.outline.contains("table #orders"))
        #expect(session.outline.contains("rows=2"))
        #expect(session.outline.contains("text #_0.0.0.1.0 \"Order 2\""))
        try await session.perform(.set(.bool(true)), on: "filters")
        #expect(session.outline.contains("toggle #cancelled \"Include cancelled\""))
        session.stop()
    }

    @Test func theChartExamplePlotsQueryRowsAndPicksACategory() async throws {
        let session = try await load(Self.sales, database: StubDatabase())

        try await session.perform(.set(.string("2026-02")), on: "sales")

        #expect(session.outline.contains("chart #sales"))
        #expect(session.outline.contains("bar #"))
        #expect(session.outline.contains("rows=4"))
        #expect(session.outline.contains("\"Orders in 2026-02\""))
        session.stop()
    }

    // MARK: - Private helpers

    private func load(_ source: String, database: StubDatabase) async throws -> AppletSession {
        let session = AppletSession(source: source, name: "Example", configure: database.configure)
        await session.reload()
        try #require(session.problem == nil, "\(session.problem?.message ?? "")")
        return session
    }

    // MARK: - Examples

    static let taskList = """
        db.exec("create table if not exists task (id integer primary key, title text, done integer default 0)")

        function render()
          local rows = db.query("select id, title, done from task order by id")
          local list = ui.vstack{ spacing = 6, align = "leading" }
          for _, row in ipairs(rows) do
            list[#list + 1] = ui.toggle{ row.title, id = "task-" .. row.id, value = row.done == 1,
              on_change = function(on) db.exec("update task set done = ? where id = ?", on and 1 or 0, row.id) end }
          end
          return ui.vstack{ padding = 16, spacing = 12, align = "leading",
            ui.text{ #rows .. " tasks", font = "headline" },
            ui.hstack{ spacing = 8,
              ui.textfield{ id = "new", placeholder = "New task", on_submit = function(text) add(text) end },
              ui.button{ "Add", id = "add", style = "prominent", on_tap = function() add(ui.get("new")) end },
            },
            list,
          }
        end

        function add(title)
          if title == nil or title == "" then return end
          db.exec("insert into task (title) values (?)", title)
          ui.set("new", "")
        end
        """

    static let orders = """
        function render()
          local view = ui.get("view")
          local orders = db.query("select id, customer, total, status from orders order by id desc")
          local picked = ui.get("orders")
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
              view == "Customers" and customers() },
          }
        end
        """

    static let sales = """
        function render()
          local sales = db.query([[select strftime('%Y-%m', day) as month, region, sum(total) as total
                                   from sale group by 1, 2 order by 1, 2]])
          local picked = ui.get("sales")
          return ui.vstack{ padding = 16, spacing = 12,
            ui.chart{ id = "sales", height = 240, y_label = "Revenue", selectable = true,
              ui.bar{ data = sales, x = "month", y = "total", series = "region" },
              ui.rule{ "Target", y = 5000, dash = true },
            },
            picked and ui.text{ "Orders in " .. picked, font = "headline" },
          }
        end
        """
}

/// A database host's `db` table over rows kept in memory. It reads the statements these examples send just well
/// enough to answer them; the point is the path from the script to the host and back, not SQL.
nonisolated final class StubDatabase: @unchecked Sendable {
    struct Task: Sendable {
        var id: Int
        var title: String
        var done: Bool
    }

    private let lock = NSLock()
    private var stored: [Task] = []

    var tasks: [Task] { lock.withLock { stored } }

    /// Installs `db.query` and `db.exec`, refusing writes from `render()` as a real host must.
    var configure: AppletConfiguration {
        { [self] lua, context in
            lua.register("query", in: "db") { arguments in
                [.table(LuaTable(array: self.query(arguments.first?.stringValue ?? "")))]
            }
            lua.register("exec", in: "db") { arguments in
                try context.refuseWhileRendering("db.exec")
                self.execute(arguments.first?.stringValue ?? "", Array(arguments.dropFirst()))
                return [.table(LuaTable(fields: ["changes": .integer(1)]))]
            }
        }
    }

    private func query(_ sql: String) -> [LuaValue] {
        if sql.contains("from task") {
            return tasks.map { task in
                .table(LuaTable(fields: [
                    "id": .integer(Int64(task.id)), "title": .string(task.title), "done": .integer(task.done ? 1 : 0),
                ]))
            }
        }
        if sql.contains("from orders") {
            return [(2, "Lin", 80.0, "open"), (1, "Ada", 120.5, "shipped")].map { id, customer, total, status in
                .table(LuaTable(fields: [
                    "id": .integer(Int64(id)), "customer": .string(customer), "total": .number(total),
                    "status": .string(status),
                ]))
            }
        }
        if sql.contains("from sale") {
            return [("2026-01", "North", 4200.0), ("2026-01", "South", 3100.0), ("2026-02", "North", 5100.0),
                    ("2026-02", "South", 2900.0)].map { month, region, total in
                .table(LuaTable(fields: ["month": .string(month), "region": .string(region), "total": .number(total)]))
            }
        }
        return []
    }

    private func execute(_ sql: String, _ parameters: [LuaValue]) {
        lock.withLock {
            if sql.hasPrefix("insert into task"), let title = parameters.first?.stringValue {
                stored.append(Task(id: stored.count + 1, title: title, done: false))
            } else if sql.hasPrefix("update task set done"), parameters.count == 2,
                      let done = parameters[0].doubleValue, let id = parameters[1].doubleValue,
                      let index = stored.firstIndex(where: { $0.id == Int(id) }) {
                stored[index].done = done == 1
            }
        }
    }
}
