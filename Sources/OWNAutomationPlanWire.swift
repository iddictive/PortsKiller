import Foundation

/// Versioned, local wire contract. Decoding is pure: successful validation does
/// not select a target, confer authority, or execute even the first step.
struct OWNAutomationWirePlan: Sendable {
    let steps: [OWNAutomationStep]
    let timeout: Duration
}

enum OWNAutomationPlanWireError: Error, Equatable {
    case oversizedPayload
    case malformedJSON
    case duplicateField
    case invalidSchema
    case unsupportedVersion
}

enum OWNAutomationPlanWire {
    static let maximumPayloadBytes = 131_072

    static func decode(_ data: Data) throws -> OWNAutomationWirePlan {
        guard data.count <= maximumPayloadBytes else {
            throw OWNAutomationPlanWireError.oversizedPayload
        }
        guard String(data: data, encoding: .utf8) != nil else {
            throw OWNAutomationPlanWireError.malformedJSON
        }
        var parser = Parser(bytes: Array(data))
        let parsed = try parser.parse()
        guard case .object(let object) = parsed,
              Set(object.keys) == ["version", "timeout_ms", "steps"],
              case .integer(let version) = object["version"],
              case .integer(let timeout) = object["timeout_ms"],
              case .array(let steps) = object["steps"] else {
            throw OWNAutomationPlanWireError.invalidSchema
        }
        guard version == 1 else { throw OWNAutomationPlanWireError.unsupportedVersion }
        guard (1...30_000).contains(timeout), (1...20).contains(steps.count) else {
            throw OWNAutomationPlanWireError.invalidSchema
        }
        return try .init(steps: steps.map(decodeStep), timeout: .milliseconds(timeout))
    }

    private static func decodeStep(_ value: Value) throws -> OWNAutomationStep {
        guard case .object(let object) = value,
              case .string(let operation) = object["op"],
              let selectorValue = object["selector"] else {
            throw OWNAutomationPlanWireError.invalidSchema
        }
        let selector = try decodeSelector(selectorValue)
        switch operation {
        case "press", "waitFor", "assertExists":
            guard Set(object.keys) == ["op", "selector"] else {
                throw OWNAutomationPlanWireError.invalidSchema
            }
            switch operation {
            case "press": return .press(selector)
            case "waitFor": return .waitFor(selector)
            default: return .assertExists(selector)
            }
        case "setText", "assertValue":
            let field = operation == "setText" ? "text" : "value"
            guard Set(object.keys) == ["op", "selector", field],
                  case .string(let text) = object[field], text.utf8.count <= 4_096 else {
                throw OWNAutomationPlanWireError.invalidSchema
            }
            return operation == "setText" ? .setText(selector, text) : .assertValue(selector, text)
        default:
            throw OWNAutomationPlanWireError.invalidSchema
        }
    }

    private static func decodeSelector(_ value: Value) throws -> OWNAutomationSelector {
        guard case .object(let object) = value else {
            throw OWNAutomationPlanWireError.invalidSchema
        }
        func string(_ key: String) throws -> String {
            guard case .string(let text) = object[key],
                  !text.isEmpty, text.utf8.count <= 1_024 else {
                throw OWNAutomationPlanWireError.invalidSchema
            }
            return text
        }
        switch Set(object.keys) {
        case ["id"]:
            return try .init(id: string("id"))
        case ["role", "label"]:
            return try .init(role: string("role"), label: string("label"))
        default:
            throw OWNAutomationPlanWireError.invalidSchema
        }
    }

    /// Foundation's ordinary JSON object decoder silently collapses duplicate
    /// keys. A narrow structural parser preserves that distinction, and delegates
    /// string decoding/Unicode and escape validation to Foundation. The accepted
    /// schema has no nulls, booleans, floating points or signed integers.
    private enum Value {
        case object([String: Value])
        case array([Value])
        case string(String)
        case integer(Int)
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        mutating func parse() throws -> Value {
            let value = try parseValue(depth: 0)
            skipWhitespace()
            guard index == bytes.count else { throw OWNAutomationPlanWireError.malformedJSON }
            return value
        }

        private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

        private mutating func skipWhitespace() {
            while let byte = next, byte == 32 || byte == 9 || byte == 10 || byte == 13 {
                index += 1
            }
        }

        private mutating func consume(_ expected: UInt8) -> Bool {
            skipWhitespace()
            guard next == expected else { return false }
            index += 1
            return true
        }

        private mutating func parseValue(depth: Int) throws -> Value {
            // Expected deepest value: root.steps[n].selector.key (depth 4).
            guard depth <= 5 else { throw OWNAutomationPlanWireError.invalidSchema }
            skipWhitespace()
            guard let byte = next else { throw OWNAutomationPlanWireError.malformedJSON }
            switch byte {
            case 123:
                index += 1
                var values = [String: Value]()
                if consume(125) { return .object(values) }
                repeat {
                    skipWhitespace()
                    let key = try parseString()
                    guard values[key] == nil else { throw OWNAutomationPlanWireError.duplicateField }
                    guard consume(58) else { throw OWNAutomationPlanWireError.malformedJSON }
                    values[key] = try parseValue(depth: depth + 1)
                    guard values.count <= 8 else { throw OWNAutomationPlanWireError.invalidSchema }
                } while consume(44)
                guard consume(125) else { throw OWNAutomationPlanWireError.malformedJSON }
                return .object(values)
            case 91:
                index += 1
                var values = [Value]()
                if consume(93) { return .array(values) }
                repeat {
                    guard values.count < 20 else { throw OWNAutomationPlanWireError.invalidSchema }
                    values.append(try parseValue(depth: depth + 1))
                } while consume(44)
                guard consume(93) else { throw OWNAutomationPlanWireError.malformedJSON }
                return .array(values)
            case 34:
                return try .string(parseString())
            case 48...57:
                let start = index
                index += 1
                if bytes[start] == 48 {
                    if let byte = next, (48...57).contains(byte) {
                        throw OWNAutomationPlanWireError.malformedJSON
                    }
                } else {
                    while let byte = next, (48...57).contains(byte) { index += 1 }
                }
                guard index - start <= 10,
                      let integer = Int(String(decoding: bytes[start..<index], as: UTF8.self)) else {
                    throw OWNAutomationPlanWireError.invalidSchema
                }
                return .integer(integer)
            default:
                throw OWNAutomationPlanWireError.malformedJSON
            }
        }

        private mutating func parseString() throws -> String {
            guard next == 34 else { throw OWNAutomationPlanWireError.malformedJSON }
            let start = index
            index += 1
            while let byte = next {
                index += 1
                if byte == 34 {
                    do {
                        return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
                    } catch {
                        // Never echo payload or Foundation's full decoding error.
                        throw OWNAutomationPlanWireError.malformedJSON
                    }
                }
                if byte < 32 { throw OWNAutomationPlanWireError.malformedJSON }
                if byte == 92 {
                    guard next != nil else { throw OWNAutomationPlanWireError.malformedJSON }
                    index += 1
                }
            }
            throw OWNAutomationPlanWireError.malformedJSON
        }
    }
}
