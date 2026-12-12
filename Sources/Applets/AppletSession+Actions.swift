import Foundation

/// A value handed to a control from outside the applet, such as by an agent, in the shapes JSON carries.
public nonisolated enum AppletInput: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case list([AppletInput])

    /// `json` as `JSONSerialization` decodes it: `NSNull` or nil, a boolean, a number, a string or an array of these.
    /// Nil for anything else, such as an object.
    public init?(json: Any?) {
        switch json {
        case nil, is NSNull:
            self = .null
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            self = .bool(number.boolValue)
        case let number as NSNumber:
            self = .number(number.doubleValue)
        case let bool as Bool:
            self = .bool(bool)
        case let number as Double:
            self = .number(number)
        case let number as Int:
            self = .number(Double(number))
        case let text as String:
            self = .string(text)
        case let items as [Any]:
            var list: [AppletInput] = []
            for item in items {
                guard let input = AppletInput(json: item) else { return nil }
                list.append(input)
            }
            self = .list(list)
        default:
            return nil
        }
    }

    /// The value as JSON would hold it, for writing back to the host.
    public var json: Any {
        switch self {
        case .null: NSNull()
        case .bool(let bool): bool
        case .number(let number): number
        case .string(let text): text
        case .list(let items): items.map(\.json)
        }
    }

    init(_ value: AppletValue) {
        switch value {
        case .null: self = .null
        case .bool(let bool): self = .bool(bool)
        case .number(let number): self = .number(number)
        case .string(let text): self = .string(text)
        case .list(let items): self = .list(items.map(AppletInput.init))
        default: self = .string(value.text)
        }
    }

    var appletValue: AppletValue {
        switch self {
        case .null: .null
        case .bool(let bool): .bool(bool)
        case .number(let number): .number(number)
        case .string(let text): .string(text)
        case .list(let items): .list(items.map(\.appletValue))
        }
    }
}

/// What a host can do to an applet's element on the person's behalf, as the person could with the pointer and keys.
public nonisolated enum AppletAction: Hashable, Sendable {
    /// Clicks an element with an `on_tap`, such as a button or a menu item.
    case tap
    /// Gives a control a value, as the person would by typing, picking or switching it.
    case set(AppletInput)
    /// Presses Return in a text field with an `on_submit`, after giving it the value when there is one.
    case submit(AppletInput?)
}

/// Why an action could not be taken, in words for whoever asked for it.
public nonisolated struct AppletActionError: LocalizedError, Hashable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// What came of an action the host took.
public nonisolated enum AppletActionOutcome: Hashable, Sendable {
    /// The handler ran, or the control took the value, and the applet has drawn again.
    case done
    /// The element asks the person to confirm first. The question is up, and the handler runs only if the person
    /// goes ahead; a host cannot answer it for them.
    case awaitingConfirmation(question: String)
}

// MARK: - Acting on elements

public extension AppletSession {
    /// The question an element asked before its handler runs, while it waits for the person's answer.
    var confirmationQuestion: String? {
        confirmation?.title
    }

    /// What the control `elementID` holds now, or nil when the interface has no such control.
    func value(of elementID: String) -> AppletInput? {
        guard let node = node(elementID), node.kind.holdsValue else { return nil }
        return AppletInput(value(for: node))
    }

    /// Does `action` to the element `elementID` as the person could, and waits until the applet has drawn again.
    /// Throws when the interface has no such element, when the person could not do this to it either (it is
    /// hidden, disabled, or has no handler for it), or when the value is not one the control can hold.
    @discardableResult
    func perform(_ action: AppletAction, on elementID: String) async throws -> AppletActionOutcome {
        await ensureLoaded()
        guard let node = node(elementID) else {
            throw AppletActionError("The applet has no element with the id '\(elementID)'. The outline lists the ids.")
        }
        guard !node.flag("disabled"), !node.flag("hidden") else {
            throw AppletActionError("'\(elementID)' is disabled or hidden, so the person could not use it either.")
        }
        switch action {
        case .tap:
            guard node.handlers.contains("tap") else {
                throw AppletActionError("'\(elementID)' has no on_tap handler, so there is nothing to tap.")
            }
            guard await tapAndWait(node) else {
                return .awaitingConfirmation(question: confirmationQuestion ?? node.string("confirm") ?? "")
            }
        case .set(let input):
            await setAndWait(try AppletActionValue.fitted(input.appletValue, for: node), for: node)
        case .submit(let input):
            guard node.kind == .textfield, node.handlers.contains("submit") else {
                throw AppletActionError("Only a text field with an on_submit handler can be submitted.")
            }
            if let input {
                await setAndWait(try AppletActionValue.fitted(input.appletValue, for: node), for: node)
            }
            await submitAndWait(node)
        }
        return .done
    }
}
