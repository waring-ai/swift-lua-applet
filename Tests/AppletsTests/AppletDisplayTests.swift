import AppKit
import SwiftUI
import Testing
@testable import Applets

@MainActor
struct AppletDisplayTests {
    @Test func textCarriesMarkdownStylingAlignmentTruncationAndASymbol() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{
                ui.text{ "**Bold** and *soft* with `code` and ~~old~~ [link](https://example.com)", id = "md",
                  markdown = true, italic = true, strikethrough = true, underline = true },
                ui.text{ "**literal**", id = "plain" },
                ui.text{ "A long path", id = "path", text_align = "center", truncate = "middle", symbol = "folder" },
              }
            end
            """)
        defer { session.stop() }
        let markdown = try #require(session.node("md"))
        #expect(markdown.flag("italic") && markdown.flag("strikethrough") && markdown.flag("underline"))

        let text = AppletTextView.text(of: markdown)
        #expect(String(text.characters) == "Bold and soft with code and old link")
        let intents = text.runs.compactMap(\.inlinePresentationIntent)
        #expect(intents.contains(.stronglyEmphasized))
        #expect(intents.contains(.emphasized))
        #expect(intents.contains(.code))
        #expect(intents.contains(.strikethrough))
        #expect(text.runs.contains { $0.link == URL(string: "https://example.com") })

        let plain = try #require(session.node("plain"))
        #expect(String(AppletTextView.text(of: plain).characters) == "**literal**")
        let path = try #require(session.node("path"))
        #expect(path.string("text_align") == "center")
        #expect(path.string("truncate") == "middle")
        #expect(path.string("symbol") == "folder")
    }

    @Test func aSymbolTakesARenderingModePaletteAndEffect() async throws {
        let session = try await load("""
            function render()
              return ui.image{ "cloud.sun.rain", id = "weather", rendering = "palette",
                colors = { "accent", "#FFCC00", "ink3" }, effect = "pulse" }
            end
            """)
        defer { session.stop() }
        let image = try #require(session.node("weather"))
        #expect(image.string("rendering") == "palette")
        #expect(image.string("colors") == "accent #FFCC00 ink3")
        #expect(image.string("effect") == "pulse")
    }

    @Test func aPaletteMustListColourNames() async throws {
        let session = try await load("""
            function render() return ui.image{ "star", colors = { 1, 2 } } end
            """)
        defer { session.stop() }
        #expect(session.problem?.message.contains("must be a list of colour names") == true)
    }

    @Test func gaugesAndProgressCarryTheirLabelsAndStyles() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{
                ui.gauge{ "CPU", id = "cpu", value = 72, min = 0, max = 100, current_value_label = "72%",
                  style = "circular" },
                ui.gauge{ id = "backwards", value = 3, min = 5, max = 2 },
                ui.progress{ "Uploading", id = "upload", value = 0.4, style = "circular" },
              }
            end
            """)
        defer { session.stop() }
        let cpu = try #require(session.node("cpu"))
        #expect(cpu.kind == .gauge)
        #expect(cpu.string("label") == "CPU")
        #expect(cpu.string("current_value_label") == "72%")
        #expect(AppletGaugeView.range(of: cpu) == 0...100)
        #expect(AppletGaugeView.range(of: try #require(session.node("backwards"))) == 5...6)
        let upload = try #require(session.node("upload"))
        #expect(upload.string("label") == "Uploading")
        #expect(upload.string("style") == "circular")
        // Display elements hold nothing the script can read back.
        #expect(session.values["cpu"] == nil)
    }

    @Test func formsGroupLabeledRowsSectionsAndGroupBoxes() async throws {
        let session = try await load("""
            function render()
              return ui.form{ id = "form", style = "grouped",
                ui.section{ "Account", id = "account",
                  ui.labeled{ "Name", id = "name-row", ui.textfield{ id = "name", placeholder = "Name" } },
                  ui.labeled{ "Plan", id = "plan", value = "Pro" },
                },
                ui.groupbox{ "Limits", id = "limits", ui.toggle{ "Throttle", id = "throttle" } },
              }
            end
            """)
        defer { session.stop() }
        let form = try #require(session.tree)
        #expect(form.kind == .form)
        #expect(form.string("style") == "grouped")
        #expect(form.children.map(\.kind) == [.section, .groupbox])
        #expect(session.node("name-row")?.children.map(\.id) == ["name"])
        #expect(session.node("plan")?.props["value"] == .string("Pro"))
        #expect(session.node("limits")?.string("label") == "Limits")
        #expect(session.values["name"] == .string(""))
    }

    @Test func shapesAndSurfacesTakeGradientsAndMaterials() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{ id = "card", background = { "#112233", "#445566", direction = "horizontal" },
                ui.shape{ "circle", id = "dot", color = "ok", width = 12, height = 12 },
                ui.shape{ "rounded", id = "bar", gradient = { "accent", "bad" }, height = 8, max_width = "fill" },
                ui.hstack{ id = "glass", background = "thin_material" },
              }
            end
            """)
        defer { session.stop() }
        let theme = AppletTheme()
        let card = try #require(session.node("card"))
        #expect(card.string("background") == "#112233 #445566")
        guard case .gradient(let stops, .horizontal) = AppletFill.background(of: card, theme: theme) else {
            Issue.record("Expected a horizontal gradient")
            return
        }
        #expect(stops.count == 2)

        let bar = try #require(session.node("bar"))
        // A shape's gradient fills the shape, not a surface behind it.
        #expect(AppletFill.background(of: bar, theme: theme) == nil)
        guard case .gradient(_, .vertical) = AppletFill(bar.string("gradient"), theme: theme) else {
            Issue.record("Expected a vertical gradient")
            return
        }
        guard case .material = AppletFill.background(of: try #require(session.node("glass")), theme: theme) else {
            Issue.record("Expected a material")
            return
        }
        #expect(AppletFill("#12 nope", theme: theme) == nil)
        #expect(session.node("dot")?.string("label") == "circle")
    }

    @Test func anUnknownShapeFailsTheRender() async throws {
        let session = try await load("""
            function render() return ui.shape{ "star" } end
            """)
        defer { session.stop() }
        #expect(session.problem?.message.contains("needs circle, capsule, rectangle, rounded or ellipse") == true)
    }

    @Test func everyDisplayElementLaysOut() async throws {
        let session = try await load("""
            function render()
              return ui.vstack{ id = "root", background = { "ink3", "panel" }, padding = 8,
                ui.text{ "**Hi** there", markdown = true, symbol = "hand.wave", truncate = "tail" },
                ui.image{ "wifi", rendering = "hierarchical", effect = "variable_color" },
                ui.image{ "heart", effect = "bounce" },
                ui.image{ "lungs", effect = "breathe", rendering = "multicolor" },
                ui.gauge{ "Disk", value = 0.3, style = "linear" },
                ui.gauge{ value = 0.6, style = "accessory", current_value_label = 60 },
                ui.progress{ "Waiting", style = "linear" },
                ui.form{ style = "columns", ui.labeled{ "Mode", value = "Fast" } },
                ui.groupbox{ ui.text{ "Untitled box" } },
                ui.shape{ "capsule", id = "pill", line_width = 2, background = "material" },
              }
            end
            """)
        defer { session.stop() }
        let tree = try #require(session.tree, "\(session.problem?.message ?? "")")
        let root = NSHostingView(rootView: AppletNodeView(node: tree, session: session).frame(width: 320))
        root.layoutSubtreeIfNeeded()
        #expect(root.fittingSize.height > 100)

        // A shape the script did not size keeps a small default rather than taking all the room.
        let pill = NSHostingView(rootView: AppletNodeView(node: try #require(session.node("pill")), session: session))
        pill.layoutSubtreeIfNeeded()
        #expect(pill.fittingSize == CGSize(width: 24, height: 24))
    }

    // MARK: - Private helpers

    private func load(_ source: String) async throws -> AppletSession {
        let folder = try TemporaryFolder()
        let script = try folder.write(source, to: "Applets/Main.lua")
        let session = AppletSession(script: script, files: folder.url)
        await session.reload()
        return session
    }
}
