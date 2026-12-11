import Foundation
import Testing
@testable import Applets

@MainActor
struct AppletActionsTests {
    // MARK: - Context menus

    @Test func anyElementTakesAContextMenuWhoseItemsRunTheirHandlers() async throws {
        let session = try await load("""
            picked = "none"
            function render()
              return ui.vstack{
                ui.text{ picked, id = "picked", context_menu = {
                  ui.button{ "Rename", id = "rename", symbol = "pencil", on_tap = function() picked = "rename" end },
                  false,
                  ui.divider{},
                  ui.menu{ "More", ui.button{ "Archive", id = "archive", on_tap = function() picked = "archive" end } },
                } },
              }
            end
            """)
        #expect(session.problem == nil)
        let text = try #require(session.node("picked"))
        #expect(text.contextMenu.map(\.kind) == [.button, .divider, .menu])
        #expect(session.outline.contains("context_menu"))

        session.tap(try #require(session.node("archive")))
        try await settled { session.node("picked")?.string("label") == "archive" }
        session.stop()
    }

    @Test func aContextMenuHoldsOnlyMenuItems() async throws {
        let session = try await load("""
            function render()
              return ui.text{ "Device", context_menu = { ui.toggle{ "On" } } }
            end
            """)
        #expect(session.problem?.message.contains("context_menu holds only ui.button, ui.divider and ui.menu") == true)
        session.stop()
    }

    @Test func aContextMenuMustBeAList() async throws {
        let session = try await load("""
            function render()
              return ui.text{ "Device", id = "device", context_menu = ui.button{ "Rename" } }
            end
            """)
        #expect(session.problem?.message.contains("context_menu on 'device' must be a list") == true)
        session.stop()
    }

    @Test func aTableTakesARowMenuOrAContextMenuButNotBoth() async throws {
        let session = try await load("""
            function render()
              return ui.table{ id = "rows", data = { { name = "a" } },
                row_menu = { ui.button{ "Open", on_tap = function(key) end } },
                context_menu = { ui.button{ "Refresh", on_tap = function() end } },
                ui.column{ "Name", field = "name" } }
            end
            """)
        #expect(session.problem?.message.contains("ui.table 'rows' takes row_menu or context_menu, not both") == true)
        session.stop()
    }

    // MARK: - Confirmations and alerts

    @Test func aConfirmedButtonRunsItsHandlerOnlyOnceThePersonGoesAhead() async throws {
        let session = try await load("""
            removed = 0
            function render()
              return ui.vstack{
                ui.button{ "Remove", id = "remove", style = "destructive", confirm = "Remove device?",
                  on_tap = function() removed = removed + 1 end },
                ui.text{ tostring(removed), id = "count" },
              }
            end
            """)
        let button = try #require(session.node("remove"))

        session.tap(button)
        let question = try #require(session.confirmation)
        #expect(question.title == "Remove device?")
        #expect(question.action == "Remove")
        #expect(question.isDestructive)
        session.dismissConfirmation()
        await session.send(nil)
        #expect(session.node("count")?.string("label") == "0")

        session.tap(button)
        await session.confirm(try #require(session.confirmation))
        #expect(session.confirmation == nil)
        #expect(session.node("count")?.string("label") == "1")
        session.stop()
    }

    @Test func aConfirmationEndsWhenARenderGivesItsElementsIdToAnother() async throws {
        let session = try await load("""
            files = { "a.txt", "b.txt", "c.txt", "d.txt" }
            deleted = "none"
            ticks = 0
            function render()
              local rows = {}
              for _, f in ipairs(files) do
                rows[#rows + 1] = ui.button{ "Delete", confirm = "Delete " .. f .. "?",
                  on_tap = function() deleted = f end }
              end
              rows[#rows + 1] = ui.text{ deleted, id = "deleted" }
              rows[#rows + 1] = ui.button{ "Tick", id = "tick", on_tap = function() ticks = ticks + 1 end }
              rows[#rows + 1] = ui.button{ "Drop", id = "drop", on_tap = function() table.remove(files, 1) end }
              return ui.vstack{ table.unpack(rows) }
            end
            """)
        let third = try #require(session.node("_0.2"))

        // A render that changes nothing about the button keeps the question up, and going ahead runs its handler.
        session.tap(third)
        await session.send(AppletEvent(elementID: "tick", name: "tap"))
        let kept = try #require(session.confirmation)
        await session.confirm(kept)
        #expect(session.node("deleted")?.string("label") == "c.txt")

        // Once the list has moved up, the id names another file's button: the question goes, and an answer that
        // was already on its way runs nothing.
        session.tap(try #require(session.node("_0.2")))
        let asked = try #require(session.confirmation)
        #expect(asked.title == "Delete c.txt?")
        await session.send(AppletEvent(elementID: "drop", name: "tap"))
        #expect(session.confirmation == nil)
        await session.confirm(asked)
        #expect(session.node("deleted")?.string("label") == "c.txt")
        #expect(session.problem == nil)
        session.stop()
    }

    @Test func aConfirmationOutlastsARenderThatChangesOnlyTheButtonsOtherSettings() async throws {
        let session = try await load("""
            ticks, removed = 0, 0
            function render()
              return ui.vstack{
                ui.button{ "Remove", id = "remove", help = "Checked " .. ticks .. "s ago",
                  confirm = { title = "Remove device?", message = ticks .. " sessions are open." },
                  on_tap = function() removed = removed + 1 end },
                ui.button{ "Tick", id = "tick", on_tap = function() ticks = ticks + 1 end },
                ui.text{ tostring(removed), id = "count" },
              }
            end
            """)
        session.tap(try #require(session.node("remove")))
        let asked = try #require(session.confirmation)
        await session.send(AppletEvent(elementID: "tick", name: "tap"))
        #expect(session.confirmation != nil)
        await session.confirm(asked)
        #expect(session.node("count")?.string("label") == "1")
        session.stop()
    }

    @Test func reloadingTheScriptEndsAConfirmation() async throws {
        let folder = try TemporaryFolder()
        let script = try folder.write("""
            removed = 0
            function render()
              return ui.vstack{
                ui.button{ "Remove", id = "remove", confirm = "Remove?",
                  on_tap = function() removed = removed + 1 end },
                ui.text{ tostring(removed), id = "count" },
              }
            end
            """, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        session.tap(try #require(session.node("remove")))
        let asked = try #require(session.confirmation)
        await session.reload()
        #expect(session.confirmation == nil)
        await session.confirm(asked)
        #expect(session.node("count")?.string("label") == "0")
        session.stop()
    }

    @Test func aMenuItemsConfirmationCarriesItsMessageAndAction() async throws {
        let session = try await load("""
            function render()
              return ui.menu{ "More", id = "more",
                ui.button{ "Reset", id = "reset", on_tap = function() end,
                  confirm = { title = "Reset the device?", message = "Its settings are lost.", action = "Reset All" } },
              }
            end
            """)
        session.tap(try #require(session.node("reset")))
        let question = try #require(session.confirmation)
        #expect(question.title == "Reset the device?")
        #expect(question.message == "Its settings are lost.")
        #expect(question.action == "Reset All")
        #expect(!question.isDestructive)
        session.stop()
    }

    @Test func confirmWorksOnlyOnButtons() async throws {
        let session = try await load("""
            function render() return ui.toggle{ "On", id = "on", confirm = "Sure?" } end
            """)
        #expect(session.problem?.message.contains("confirm on 'on' works on ui.button and menu items") == true)
        session.stop()
    }

    @Test func aHandlerRaisesAnAlertAndRenderCannot() async throws {
        let session = try await load("""
            function render()
              return ui.button{ "Check", id = "check", on_tap = function()
                ui.alert{ title = "Device offline", message = "It last answered an hour ago." }
              end }
            end
            """)
        await session.send(AppletEvent(elementID: "check", name: "tap"))
        #expect(session.problem == nil)
        #expect(session.alert == AppletAlert(title: "Device offline", message: "It last answered an hour ago."))
        session.dismissAlert()
        #expect(session.alert == nil)
        session.stop()

        let rendering = try await load("""
            function render() ui.alert("Hello") return ui.text{ "Hi" } end
            """)
        #expect(rendering.problem?.message.contains("ui.alert works only in a handler") == true)
        rendering.stop()
    }

    // MARK: - Keyboard

    @Test func shortcutsReadModifiersAndKeys() throws {
        let save = try AppletShortcut(parsing: "cmd+shift+K", for: "save")
        #expect(save.key == .character("k"))
        #expect(save.modifiers == [.command, .shift])
        #expect(try AppletShortcut(parsing: "return", for: "ok").key == .named(.return))
        #expect(try AppletShortcut(parsing: "esc", for: "cancel").key == .named(.escape))
        #expect(try AppletShortcut(parsing: "option+up", for: "up").modifiers == [.option])
        #expect(throws: (any Error).self) { try AppletShortcut(parsing: "r", for: "reload") }
        #expect(throws: (any Error).self) { try AppletShortcut(parsing: "shift+r", for: "reload") }
        #expect(throws: (any Error).self) { try AppletShortcut(parsing: "cmd+", for: "reload") }
        #expect(throws: (any Error).self) { try AppletShortcut(parsing: "hyper+r", for: "reload") }
    }

    @Test func theAppsOwnCommandsCannotBeTaken() throws {
        for taken in ["cmd+q", "cmd+w", "cmd+c", "cmd+v", "cmd+x", "cmd+z", "cmd+shift+z", "cmd+a", "cmd+,",
                      "command+H", "cmd+option+h", "cmd+m"] {
            #expect(throws: (any Error).self, "\(taken)") { try AppletShortcut(parsing: taken, for: "x") }
        }
        #expect(try AppletShortcut(parsing: "cmd+shift+c", for: "x").modifiers == [.command, .shift])
        #expect(try AppletShortcut(parsing: "cmd+option+c", for: "x").key == .character("c"))
        #expect(try AppletShortcut(parsing: "ctrl+q", for: "x").modifiers == [.control])
    }

    @Test func aShortcutTakenByTheAppFailsTheRenderAndSaysWhich() async throws {
        let session = try await load("""
            function render() return ui.button{ "Copy row", id = "copy", shortcut = "cmd+c" } end
            """)
        #expect(session.problem?.message.contains("shortcut 'cmd+c' on 'copy' is the app's Copy command") == true)
        session.stop()
    }

    @Test func contextAndRowMenuItemsTakeNoShortcut() async throws {
        let context = try await load("""
            function render()
              return ui.text{ "Device", context_menu = {
                ui.menu{ "More", ui.button{ "Rename", id = "rename", shortcut = "cmd+r" } },
              } }
            end
            """)
        #expect(context.problem?.message.contains("shortcut on 'rename' does nothing in a context_menu") == true)
        context.stop()

        let rows = try await load("""
            function render()
              return ui.table{ id = "t", data = {}, ui.column{ "N", field = "n" },
                row_menu = { ui.button{ "Remove", id = "remove", shortcut = "cmd+delete" } } }
            end
            """)
        let rowsMessage = rows.problem?.message ?? ""
        #expect(rowsMessage.contains("shortcut on 'remove' does nothing in a context_menu or row_menu"))
        rows.stop()

        // Outside a context menu the same item keeps it.
        let menu = try await load("""
            function render()
              return ui.vstack{ ui.text{ "Device", context_menu = { ui.button{ "Rename" } } },
                ui.menu{ "More", ui.button{ "Rename", id = "rename", shortcut = "cmd+r" } } }
            end
            """)
        #expect(menu.problem == nil)
        menu.stop()
    }

    @Test func anUnknownShortcutKeyFailsTheRenderAndSaysWhy() async throws {
        let session = try await load("""
            function render() return ui.button{ "Reload", id = "reload", shortcut = "cmd+f13" } end
            """)
        #expect(session.problem?.message.contains("shortcut 'cmd+f13' on 'reload': unknown key 'f13'") == true)
        session.stop()

        let toggle = try await load("""
            function render() return ui.toggle{ "On", id = "on", shortcut = "cmd+t" } end
            """)
        #expect(toggle.problem?.message.contains("shortcut on 'on' works on ui.button and menu items") == true)
        toggle.stop()
    }

    @Test func buttonsAndMenuItemsKeepTheirShortcuts() async throws {
        let session = try await load("""
            function render()
              return ui.hstack{
                ui.button{ "Save", id = "save", shortcut = "return" },
                ui.menu{ "More", ui.button{ "Reload", id = "reload", shortcut = "cmd+r" } },
              }
            end
            """)
        #expect(session.problem == nil)
        #expect(session.node("save")?.string("shortcut") == "return")
        #expect(session.node("reload")?.string("shortcut") == "cmd+r")
        session.stop()
    }

    // MARK: - Focus

    @Test func aHandlerFocusesATextFieldItDrawsInAPopover() async throws {
        let session = try await load("""
            function render()
              local open = ui.get("add")
              return ui.vstack{
                ui.popover{ "Add", id = "add", open and ui.textfield{ "Name", id = "name", autofocus = true } },
                ui.button{ "New", id = "new", on_tap = function()
                  ui.set("add", true)
                  ui.focus("name")
                end },
              }
            end
            """)
        await session.send(AppletEvent(elementID: "new", name: "tap"))
        #expect(session.problem == nil)
        #expect(session.node("name")?.flag("autofocus") == true)
        let request = try #require(session.focusRequest)
        #expect(request.elementID == "name")

        session.focusTaken(request)
        #expect(session.focusRequest == nil)
        session.stop()
    }

    @Test func onlyTextInputsTakeFocus() async throws {
        let session = try await load("""
            function render()
              return ui.button{ "Go", id = "go", on_tap = function() ui.focus("go") end }
            end
            """)
        await session.send(AppletEvent(elementID: "go", name: "tap"))
        #expect(session.problem?.message.contains("ui.focus: 'go' is a ui.button") == true)
        #expect(session.focusRequest == nil)
        session.stop()
    }

    @Test func aFocusRequestIsDroppedWhenItsFieldLeaves() async throws {
        let session = try await load("""
            showing = true
            function render()
              return ui.vstack{
                showing and ui.textfield{ "Name", id = "name" },
                ui.button{ "Focus", id = "focus", on_tap = function() ui.focus("name") end },
                ui.button{ "Hide", id = "hide", on_tap = function() showing = false end },
              }
            end
            """)
        await session.send(AppletEvent(elementID: "focus", name: "tap"))
        #expect(session.focusRequest?.elementID == "name")
        await session.send(AppletEvent(elementID: "hide", name: "tap"))
        #expect(session.focusRequest == nil)
        session.stop()
    }

    // MARK: - Private helpers

    private func load(_ source: String) async throws -> AppletSession {
        let folder = try TemporaryFolder()
        let script = try folder.write(source, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        return session
    }

    private func settled(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
