import Foundation
import LuaSandbox
import Testing
@testable import Applets

struct AppletDataTests {
    @Test func decodesJSONIntoTablesAndLists() throws {
        let value = try AppletData.decodeJSON(#"{"name": "dam", "n": 3, "x": 1.5, "ok": true, "none": null, "runs": [1, null, "a"]}"#)
        let fields = try #require(value.tableValue?.fields)
        #expect(fields["name"] == .string("dam"))
        #expect(fields["n"] == .integer(3))
        #expect(fields["x"] == .number(1.5))
        #expect(fields["ok"] == .bool(true))
        #expect(fields["none"] == nil)
        #expect(fields["runs"]?.tableValue?.array == [.integer(1), .bool(false), .string("a")])
    }

    @Test func encodesTablesAsObjectsAndListsAsArrays() throws {
        let value = LuaValue.table(LuaTable(fields: [
            "resolution": .integer(128),
            "tags": .table(LuaTable(array: [.string("a"), .string("b")])),
            "empty": .table(LuaTable()),
        ]))
        #expect(try AppletData.encodeJSON(value, pretty: false) == #"{"empty":{},"resolution":128,"tags":["a","b"]}"#)
        #expect(throws: LuaError.self) { try AppletData.encodeJSON(.number(.infinity), pretty: false) }
    }

    @Test func refusesTextThatIsNotJSON() {
        #expect(throws: LuaError.self) { try AppletData.decodeJSON("{nope") }
    }

    @Test func decodesCSVRowsByHeaderWithNumbers() throws {
        let csv = "name,resolution,error,note\r\ncoarse,64,0.25,\n\"fine, really\",256,1e-3,\"said \"\"ok\"\"\"\n\n"
        let rows = try #require(try AppletData.decodeCSV(csv, maxCells: 100).tableValue?.array)
        #expect(rows.count == 2)
        #expect(rows[0].tableValue?.fields == ["name": .string("coarse"), "resolution": .integer(64), "error": .number(0.25)])
        #expect(rows[1].tableValue?.fields == [
            "name": .string("fine, really"), "resolution": .integer(256), "error": .number(0.001), "note": .string(#"said "ok""#),
        ])
    }

    @Test func keepsNamesThatLookLikeSpecialNumbersAsText() throws {
        let rows = try #require(try AppletData.decodeCSV("who\nnan\ninf\n", maxCells: 100).tableValue?.array)
        #expect(rows.map { $0.tableValue?.fields["who"] } == [.string("nan"), .string("inf")])
    }

    @Test func readsOtherSeparatorsAndBoundsTheSize() throws {
        let rows = try #require(try AppletData.decodeCSV("a\tb\n1\t2\n", separator: "\t", maxCells: 100).tableValue?.array)
        #expect(rows.first?.tableValue?.fields == ["a": .integer(1), "b": .integer(2)])
        #expect(throws: LuaError.self) { try AppletData.decodeCSV("a,b\n1,2\n3,4\n", maxCells: 3) }
    }
}
