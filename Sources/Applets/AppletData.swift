import Foundation
import LuaSandbox

/// Turning the data an applet reads (JSON and CSV text) into values its script can use, and back.
nonisolated enum AppletData {
    // MARK: - JSON

    /// JSON text as Lua values. An object becomes a table keyed by name and an array a list. `null` has no Lua
    /// value: it is left out of an object, and is `false` in a list so the list keeps its length.
    static func decodeJSON(_ text: String) throws -> LuaValue {
        do {
            let object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
            return lua(from: object, inList: false) ?? .nil
        } catch {
            throw LuaError(kind: .host, message: "not valid JSON: \(error.localizedDescription)")
        }
    }

    /// A Lua value as JSON text. A table with named fields is an object, one with only a sequence an array, and an
    /// empty one `{}`.
    static func encodeJSON(_ value: LuaValue, pretty: Bool) throws -> String {
        var options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        let data = try JSONSerialization.data(withJSONObject: try json(from: value), options: options)
        return String(decoding: data, as: UTF8.self)
    }

    private static func lua(from object: Any, inList: Bool) -> LuaValue? {
        switch object {
        case is NSNull:
            return inList ? .bool(false) : nil
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            let value = number.doubleValue
            if !CFNumberIsFloatType(number), let exact = Int64(exactly: number.int64Value) { return .integer(exact) }
            return value == value.rounded() && abs(value) < 1e15 ? .integer(Int64(value)) : .number(value)
        case let text as String:
            return .string(text)
        case let list as [Any]:
            return .table(LuaTable(array: list.map { lua(from: $0, inList: true) ?? .bool(false) }))
        case let fields as [String: Any]:
            return .table(LuaTable(fields: fields.compactMapValues { lua(from: $0, inList: false) }))
        default:
            return nil
        }
    }

    private static func json(from value: LuaValue) throws -> Any {
        switch value {
        case .nil: return NSNull()
        case .bool(let value): return value
        case .integer(let value): return value
        case .string(let value): return value
        case .number(let value):
            guard value.isFinite else {
                throw LuaError(kind: .host, message: "JSON has no way to write \(value)")
            }
            return value
        case .table(let table):
            if table.fields.isEmpty, !table.array.isEmpty {
                return try table.array.map(json(from:))
            }
            var object: [String: Any] = [:]
            for (key, element) in table.fields { object[key] = try json(from: element) }
            for (offset, element) in table.array.enumerated() { object[String(offset + 1)] = try json(from: element) }
            return object
        }
    }

    // MARK: - CSV

    /// CSV text as a list of rows keyed by the header's names. A cell that reads as a number is one; an empty cell
    /// is left out of its row. `maxCells` bounds what one read hands a script.
    static func decodeCSV(_ text: String, separator: Character = ",", maxCells: Int) throws -> LuaValue {
        var records = parse(text, separator: separator)
        guard !records.isEmpty else { return .table(LuaTable()) }
        let header = records.removeFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        guard records.count * max(header.count, 1) <= maxCells else {
            throw LuaError(
                kind: .host,
                message: "the CSV has \(records.count) rows of \(header.count) columns, more than an applet reads at once; "
                    + "have a script write a smaller summary"
            )
        }
        return .table(LuaTable(array: records.map { record in
            var fields: [String: LuaValue] = [:]
            for (name, cell) in zip(header, record) where !name.isEmpty && !cell.isEmpty {
                fields[name] = number(cell) ?? .string(cell)
            }
            return .table(LuaTable(fields: fields))
        }))
    }

    private static func number(_ cell: String) -> LuaValue? {
        let trimmed = cell.trimmingCharacters(in: .whitespaces)
        if let integer = Int64(trimmed) { return .integer(integer) }
        // `Double("nan")` and `Double("inf")` succeed, and a column of names should stay text.
        guard let first = trimmed.unicodeScalars.first, "+-.0123456789".unicodeScalars.contains(first),
              let value = Double(trimmed), value.isFinite else { return nil }
        return .number(value)
    }

    /// Records and their cells, with quoted cells (which may hold separators, line breaks and doubled quotes)
    /// unwrapped. Blank lines are skipped.
    private static func parse(_ text: String, separator: Character) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var cell = ""
        var isQuoted = false
        var wasQuoted = false
        var characters = text.makeIterator()
        var pending = characters.next()

        func endRecord() {
            record.append(cell)
            if record.count > 1 || !cell.isEmpty || wasQuoted { records.append(record) }
            record = []
            cell = ""
            wasQuoted = false
        }

        while let character = pending {
            pending = characters.next()
            if isQuoted {
                if character == "\"" {
                    if pending == "\"" {
                        cell.append("\"")
                        pending = characters.next()
                    } else {
                        isQuoted = false
                    }
                } else {
                    cell.append(character)
                }
            } else if character == "\"" && cell.isEmpty {
                isQuoted = true
                wasQuoted = true
            } else if character == separator {
                record.append(cell)
                cell = ""
            } else if character.isNewline {
                endRecord()
            } else {
                cell.append(character)
            }
        }
        if !cell.isEmpty || !record.isEmpty { endRecord() }
        return records
    }
}
