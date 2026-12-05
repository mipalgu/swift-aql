//
//  AQLSpecialValueTests.swift
//  AQL
//
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Foundation
import Testing

@testable import AQL

/// A number of each kind that AQL computes with, as an operand beside a special value.
///
/// Every operand is exactly a `Double`, so that the IEEE result of an operation on the
/// `Double` values of two operands is also the exact result of the operation.
enum SpecialOperand: String, CaseIterable, Sendable {
    /// The `Int` three.
    case int
    /// The `EBigInteger` five, within the range of `Int`.
    case bigInteger
    /// The `EBigInteger` two to the power of 70, beyond the range of `Int`.
    case largeBigInteger
    /// The `EBigDecimal` two and a half.
    case bigDecimal
    /// The `Double` one and a half.
    case double

    /// The operand.
    var value: any EcoreValue {
        switch self {
        case .int: 3
        case .bigInteger: EBigInteger(5)
        case .largeBigInteger: EBigInteger(1) << 70
        case .bigDecimal: Decimal(sign: .plus, exponent: -1, significand: 25)
        case .double: 1.5
        }
    }

    /// Whether the operand is an arbitrary precision number.
    var isArbitraryPrecision: Bool { EcoreNumber.isArbitraryPrecision(value) }
}

/// A special `Double` value: an infinity, a NaN, an extreme magnitude or a negative zero.
enum SpecialValue: String, CaseIterable, Sendable {
    /// Positive infinity.
    case infinity
    /// Negative infinity.
    case negativeInfinity
    /// A value that is not a number value (NaN).
    case nan
    /// The largest finite `Double`.
    case greatestFinite
    /// The smallest positive `Double`, a subnormal number.
    case leastNonzero
    /// A finite magnitude beyond the range of decimal numbers.
    case huge
    /// A positive magnitude below the range of decimal numbers.
    case tiny
    /// Negative zero.
    case negativeZero

    /// The value.
    var value: Double {
        switch self {
        case .infinity: .infinity
        case .negativeInfinity: -.infinity
        case .nan: .nan
        case .greatestFinite: .greatestFiniteMagnitude
        case .leastNonzero: .leastNonzeroMagnitude
        case .huge: 1e200
        case .tiny: 1e-200
        case .negativeZero: -0.0
        }
    }

    /// Whether a decimal number holds the value exactly.
    var isDecimal: Bool { self == .negativeZero }
}

/// The outcome of evaluating an expression with special values.
enum SpecialOutcome {
    /// The expression gave a value.
    case value((any EcoreValue)?)
    /// The expression failed with an execution error.
    case failure(AQLExecutionError)

    /// The `Double` value, if the outcome is one.
    var double: Double? {
        guard case .value(let value) = self else { return nil }
        return value as? Double
    }

    /// The value, if the outcome is one.
    var value: (any EcoreValue)? {
        guard case .value(let value) = self else { return nil }
        return value
    }

    /// Whether the outcome is a failure of the given kind.
    func fails(with kind: FailingExample.Kind) -> Bool {
        switch (kind, self) {
        case (.type, .failure(.typeError)), (.operation, .failure(.invalidOperation)): true
        default: false
        }
    }
}

/// Evaluates AQL text with `a` and `b` bound.
///
/// - Parameters:
///   - source: The AQL text.
///   - a: The value of `a`.
///   - b: The value of `b`.
/// - Returns: The value or the execution error.
@MainActor
private func evaluate(_ source: String, a: any EcoreValue, b: any EcoreValue) async throws -> SpecialOutcome {
    let context = makeContext()
    context.setVariable("a", value: a)
    context.setVariable("b", value: b)
    let parsed = AQLParser().parse(source)
    let expression = try #require(parsed.expression, "\(parsed.diagnostics)")
    do {
        return .value(try await expression.evaluate(in: context))
    } catch let error as AQLExecutionError {
        return .failure(error)
    }
}

/// Whether two `Double` values are the same IEEE value, NaN and the sign of zero included.
private func isSameDouble(_ value: Double?, _ expected: Double) -> Bool {
    guard let value else { return false }
    return value.bitPattern == expected.bitPattern || (value.isNaN && expected.isNaN)
}

/// Whether a value is the number that a `Double` denotes, by exact value; a NaN is a NaN.
private func hasValue(_ value: (any EcoreValue)?, _ expected: Double) -> Bool {
    guard let value else { return false }
    if expected.isNaN { return EcoreNumber.double(value)?.isNaN == true }
    return EcoreNumber.compare(value, expected) == .orderedSame
}

/// Operations of AQL on special values and numbers of every kind, in both operand orders.
///
/// Every result is the IEEE result of the operation on the `Double` values of the operands,
/// the exact result, or an execution error, and no operation traps.
@MainActor
@Suite("AQL special floating point values")
struct AQLSpecialValueTests {

    /// The operand pairs of a number and a special value, in both orders.
    static func pairs(_ operand: SpecialOperand, _ special: SpecialValue) -> [(any EcoreValue, any EcoreValue)] {
        [(operand.value, special.value), (special.value, operand.value)]
    }

    /// The `Double` value of a number.
    static func double(_ value: any EcoreValue) throws -> Double {
        try #require(EcoreNumber.double(value))
    }

    nonisolated static let arithmetic: [(String, @Sendable (Double, Double) -> Double)] = [
        ("+", { $0 + $1 }), ("-", { $0 - $1 }), ("*", { $0 * $1 }), ("/", { $0 / $1 }),
    ]

    @Test(
        "Arithmetic gives the IEEE result, or the exact result of decimal numbers",
        arguments: SpecialOperand.allCases, SpecialValue.allCases)
    func arithmetic(_ operand: SpecialOperand, _ special: SpecialValue) async throws {
        for (symbol, operation) in Self.arithmetic {
            for (a, b) in Self.pairs(operand, special) {
                let source = "a \(symbol) b"
                let outcome = try await evaluate(source, a: a, b: b)
                let (left, right) = (try Self.double(a), try Self.double(b))
                let label = "\(AQLValues.description(of: a)) \(symbol) \(AQLValues.description(of: b))"
                if symbol == "/" && right == 0 {
                    #expect(outcome.fails(with: .operation), "\(label): \(outcome)")
                    continue
                }
                let expected = operation(left, right)
                if operand == .bigDecimal && special.isDecimal {
                    #expect(outcome.value is EBigDecimal, "\(label): \(outcome)")
                    #expect(hasValue(outcome.value, expected), "\(label): \(outcome)")
                } else {
                    #expect(isSameDouble(outcome.double, expected), "\(label): \(outcome), not \(expected)")
                }
            }
        }
    }

    @Test(
        "Integer operations on a special value fail with a type error",
        arguments: SpecialOperand.allCases, SpecialValue.allCases)
    func integerOperations(_ operand: SpecialOperand, _ special: SpecialValue) async throws {
        for source in ["a mod b", "a div b"] {
            for (a, b) in Self.pairs(operand, special) {
                let outcome = try await evaluate(source, a: a, b: b)
                #expect(outcome.fails(with: .type), "\(source) of \(a) and \(b): \(outcome)")
            }
        }
    }

    nonisolated static let comparisons: [(String, @Sendable (Double, Double) -> Bool)] = [
        ("<", { $0 < $1 }), ("<=", { $0 <= $1 }), (">", { $0 > $1 }), (">=", { $0 >= $1 }),
        ("=", { $0 == $1 }), ("<>", { $0 != $1 }),
    ]

    @Test(
        "Comparisons and equality give the IEEE outcome, false beside a NaN",
        arguments: SpecialOperand.allCases, SpecialValue.allCases)
    func comparisons(_ operand: SpecialOperand, _ special: SpecialValue) async throws {
        for (symbol, comparison) in Self.comparisons {
            for (a, b) in Self.pairs(operand, special) {
                let outcome = try await evaluate("a \(symbol) b", a: a, b: b)
                let expected = comparison(try Self.double(a), try Self.double(b))
                let label = "\(AQLValues.description(of: a)) \(symbol) \(AQLValues.description(of: b))"
                #expect(outcome.value as? Bool == expected, "\(label): \(outcome)")
            }
        }
    }

    @Test(
        "min and max choose by value, and beside a NaN the operand that the kind chooses",
        arguments: SpecialOperand.allCases, SpecialValue.allCases)
    func minimumAndMaximum(_ operand: SpecialOperand, _ special: SpecialValue) async throws {
        for wantsMax in [true, false] {
            let name = wantsMax ? "max" : "min"
            for (a, b) in Self.pairs(operand, special) {
                let (left, right) = (try Self.double(a), try Self.double(b))
                let receiverChosen: Bool
                if left.isNaN || right.isNaN {
                    receiverChosen = operand.isArbitraryPrecision || wantsMax
                } else {
                    receiverChosen = wantsMax ? left >= right : left <= right
                }
                let expected = receiverChosen ? left : right
                let label = "\(AQLValues.description(of: a)).\(name)(\(AQLValues.description(of: b)))"
                let service = try await evaluate("a.\(name)(b)", a: a, b: b)
                #expect(hasValue(service.value, expected), "\(label): \(service)")
                let collection = try await evaluate("Sequence{a, b}->\(name)()", a: a, b: b)
                let firstChosen: Bool
                if left.isNaN || right.isNaN {
                    firstChosen = operand.isArbitraryPrecision || !wantsMax
                } else {
                    firstChosen = receiverChosen
                }
                let element = firstChosen ? left : right
                #expect(hasValue(collection.value, element), "Sequence\(label): \(collection)")
            }
        }
    }

    @Test(
        "A sum gives the IEEE sum, or the exact sum of decimal numbers",
        arguments: SpecialOperand.allCases, SpecialValue.allCases)
    func sum(_ operand: SpecialOperand, _ special: SpecialValue) async throws {
        for (a, b) in Self.pairs(operand, special) {
            let outcome = try await evaluate("Sequence{a, b}->sum()", a: a, b: b)
            let expected = 0 + (try Self.double(a)) + (try Self.double(b))
            let label = "Sequence{\(AQLValues.description(of: a)), \(AQLValues.description(of: b))}->sum()"
            if operand == .bigDecimal && special.isDecimal {
                #expect(outcome.value is EBigDecimal, "\(label): \(outcome)")
                #expect(hasValue(outcome.value, expected), "\(label): \(outcome)")
            } else {
                #expect(isSameDouble(outcome.double, expected), "\(label): \(outcome)")
            }
        }
    }

    @Test(
        "Sorting, sets and inclusion treat a special value by its IEEE equality and order",
        arguments: SpecialOperand.allCases, SpecialValue.allCases)
    func collections(_ operand: SpecialOperand, _ special: SpecialValue) async throws {
        for (a, b) in Self.pairs(operand, special) {
            let (left, right) = (try Self.double(a), try Self.double(b))
            let label = "\(AQLValues.description(of: a)) and \(AQLValues.description(of: b))"
            let sorted = try await evaluate("Sequence{a, b}->sortedBy(x | x)", a: a, b: b)
            let elements = try #require(AQLValues.elements(of: sorted.value), "\(label): \(sorted)")
            let order = left.isNaN || right.isNaN || left <= right ? [left, right] : [right, left]
            #expect(elements.count == 2, "\(label): \(sorted)")
            #expect(zip(elements, order).allSatisfy { hasValue($0, $1) }, "\(label): \(sorted)")
            let set = try await evaluate("Sequence{a, b, a}->asSet()->size()", a: a, b: b)
            #expect(set.value as? Int == (left == left ? 2 : 3), "\(label): \(set)")
            let excluded = try await evaluate("Sequence{a}->includes(b)", a: a, b: b)
            #expect(excluded.value as? Bool == (left == right), "\(label): \(excluded)")
            let included = try await evaluate("Sequence{a, b}->includes(b)", a: a, b: b)
            #expect(included.value as? Bool == (right == right), "\(label): \(included)")
        }
    }

    @Test("Negation and the absolute value give the IEEE result", arguments: SpecialValue.allCases)
    func signs(_ special: SpecialValue) async throws {
        let negation = try await evaluate("-a", a: special.value, b: 0)
        #expect(isSameDouble(negation.double, -special.value), "\(negation)")
        let magnitude = try await evaluate("a.abs()", a: special.value, b: 0)
        #expect(isSameDouble(magnitude.double, Swift.abs(special.value)), "\(magnitude)")
    }

    nonisolated static let roundings: [(String, FloatingPointRoundingRule)] = [
        ("floor", .down), ("ceil", .up), ("round", .toNearestOrAwayFromZero),
    ]

    @Test(
        "Rounding gives the exact integer of a finite value and fails for an infinity or a NaN",
        arguments: SpecialValue.allCases)
    func rounding(_ special: SpecialValue) async throws {
        for (name, rule) in Self.roundings {
            let outcome = try await evaluate("a.\(name)()", a: special.value, b: 0)
            guard special.value.isFinite else {
                #expect(outcome.fails(with: .operation), "\(name): \(outcome)")
                continue
            }
            let expected = special.value.rounded(rule)
            #expect(hasValue(outcome.value, expected), "\(name): \(outcome)")
            let type: any EcoreValue.Type = Int(exactly: expected) == nil ? EBigInteger.self : Int.self
            #expect(outcome.value.map { Swift.type(of: $0) == type } == true, "\(name): \(outcome)")
        }
    }

    @Test("A 64-bit integer is an Int within the range of Int and a number beyond it")
    func wideIntegers() {
        for value in [Int64.max, Int64.min, Int64(Int32.max) + 1, Int64(Int32.min) - 1, 5] {
            #expect(AQLValues.integer(value) == Int(exactly: value))
            #expect(AQLValues.numericValue(value) == Double(value))
            #expect(AQLValues.isNumber(value))
        }
    }
}
