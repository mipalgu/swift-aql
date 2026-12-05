//
//  AQLArbitraryPrecisionTests.swift
//  AQL
//
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Foundation
import Testing

@testable import AQL

/// Numbers beyond the range of `Int` and decimal numbers with more digits than a `Double` holds.
enum ArbitraryPrecision {
    /// The largest unsigned 64-bit integer, one more than twice the largest 64-bit integer.
    static let largestUnsigned = "18446744073709551615"

    /// One less than ``largestUnsigned``.
    static let belowLargestUnsigned = "18446744073709551614"

    /// One less than the smallest 64-bit integer.
    static let belowSmallestInt64 = "-9223372036854775809"

    /// Two to the power of 128, with more digits than a decimal number holds.
    static let twoTo128 = "340282366920938463463374607431768211456"

    /// A decimal number with thirty significant digits.
    static let thirtyDigits = "1234567890.12345678901234567891"

    /// The decimal number just below ``thirtyDigits``.
    static let belowThirtyDigits = "1234567890.1234567890123456789"

    /// A decimal number whose integer part is beyond the range of `Int`.
    static let hugeDecimal = "123456789012345678901234567890.5"

    /// The integer that a text denotes.
    static func integer(_ text: String) throws -> EBigInteger {
        try #require(EcoreNumber.bigInteger(parsing: text))
    }

    /// The decimal number that a text denotes.
    static func decimal(_ text: String) throws -> EBigDecimal {
        try #require(EcoreNumber.bigDecimal(parsing: text))
    }

    /// The variables that the expressions of the tests refer to.
    ///
    /// `u` is ``largestUnsigned``, `ul` ``belowLargestUnsigned``, `uc` a second copy of `u`,
    /// `n` ``belowSmallestInt64``, `t` ``twoTo128``, `d` ``thirtyDigits``, `dl`
    /// ``belowThirtyDigits``, `dh` ``hugeDecimal``, `ud` `u` as a decimal number, `one`, `two`,
    /// `three`, `five` and `zero` small arbitrary precision integers, `fived` five, `half` one half,
    /// `nhalf` minus one half times five, and `tenth` one tenth as decimal numbers, and `mx`
    /// and `mn` the largest and the smallest `Int`, `r70` two to the power of 70 and `r93` 9.3e18
    /// as `Double` values beyond the range of `Int`, `f100` two to the power of 100 as a `Float`,
    /// and `inf` and `nan` an infinity and a NaN.
    static func variables() throws -> [String: any EcoreValue] {
        [
            "u": try integer(largestUnsigned), "ul": try integer(belowLargestUnsigned),
            "uc": try integer(largestUnsigned), "n": try integer(belowSmallestInt64), "t": try integer(twoTo128),
            "d": try decimal(thirtyDigits), "dl": try decimal(belowThirtyDigits), "dh": try decimal(hugeDecimal),
            "ud": try decimal(largestUnsigned), "one": EBigInteger(1), "two": EBigInteger(2),
            "three": EBigInteger(3), "five": EBigInteger(5), "zero": EBigInteger(0), "fived": try decimal("5"),
            "half": try decimal("0.5"), "nhalf": try decimal("-2.5"), "tenth": try decimal("0.1"),
            "mx": Int.max, "mn": Int.min, "r70": Double(sign: .plus, exponent: 70, significand: 1),
            "r93": 9.3e18, "f100": Float(sign: .plus, exponent: 100, significand: 1),
            "inf": Double.infinity, "nan": Double.nan,
        ]
    }

    /// Evaluates AQL text with the variables of the tests bound.
    @MainActor
    static func value(of source: String, options: AQLOptions = .standard) async throws -> (any EcoreValue)? {
        let context = makeContext(options: options)
        for (name, value) in try variables() { context.setVariable(name, value: value) }
        let parsed = AQLParser().parse(source)
        let expression = try #require(parsed.expression, "\(parsed.diagnostics)")
        return try await expression.evaluate(in: context)
    }

    /// The error that evaluating AQL text throws, if any.
    @MainActor
    static func error(of source: String) async throws -> AQLExecutionError? {
        do {
            _ = try await value(of: source)
            return nil
        } catch let error as AQLExecutionError {
            return error
        }
    }
}

/// An expression whose value has the given Swift type and text.
struct ExactExample: Sendable, CustomTestStringConvertible {
    let source: String
    let type: any EcoreValue.Type
    let text: String

    init(_ source: String, _ type: any EcoreValue.Type, _ text: String) {
        self.source = source
        self.type = type
        self.text = text
    }

    var testDescription: String { "\(source) = \(text) (\(type))" }

    /// The type of the value on the platform.
    ///
    /// An integer value of type `Int` that the `Int` of the platform cannot hold is an
    /// `EBigInteger`, as `EcoreNumber.normalised(_:)` represents it; every other type is the
    /// given one.
    var expectedType: any EcoreValue.Type {
        guard type == Int.self, let integer = EcoreNumber.bigInteger(parsing: text) else { return type }
        return Swift.type(of: EcoreNumber.normalised(integer))
    }

    /// Checks the value of the expression.
    @MainActor
    func check() async throws {
        let result = try #require(try await ArbitraryPrecision.value(of: source))
        #expect(Swift.type(of: result) == expectedType, "got \(Swift.type(of: result))")
        #expect(AQLValues.description(of: result) == text)
    }
}

/// An expression whose evaluation throws an execution error of the given kind.
struct FailingExample: Sendable, CustomTestStringConvertible {
    /// The kind of execution error expected.
    enum Kind: Sendable { case type, operation }

    let source: String
    let kind: Kind

    init(_ source: String, _ kind: Kind) {
        self.source = source
        self.kind = kind
    }

    var testDescription: String { "\(source) fails with a \(kind) error" }

    /// Checks that the expression fails as expected.
    @MainActor
    func check() async throws {
        let error = try #require(try await ArbitraryPrecision.error(of: source))
        switch (kind, error) {
        case (.type, .typeError), (.operation, .invalidOperation): break
        default: Issue.record("unexpected error \(error)")
        }
    }
}

@MainActor
@Suite("AQL arbitrary precision numbers")
struct AQLArbitraryPrecisionTests {

    // MARK: Arithmetic

    nonisolated static let arithmetic: [ExactExample] = [
        ExactExample("u + 1", EBigInteger.self, "18446744073709551616"),
        ExactExample("1 + u", EBigInteger.self, "18446744073709551616"),
        ExactExample("u + u", EBigInteger.self, "36893488147419103230"),
        ExactExample("u - u", Int.self, "0"),
        ExactExample("u - ul", Int.self, "1"),
        ExactExample("n - 1", EBigInteger.self, "-9223372036854775810"),
        ExactExample("n + 1", Int.self, "-9223372036854775808"),
        ExactExample("0 - u", EBigInteger.self, "-18446744073709551615"),
        ExactExample(
            "t * t", EBigInteger.self,
            "115792089237316195423570985008687907853269984665640564039457584007913129639936"),
        ExactExample("u * 2", EBigInteger.self, "36893488147419103230"),
        ExactExample("t / 2", EBigInteger.self, "170141183460469231731687303715884105728"),
        ExactExample("u / 2", Int.self, "9223372036854775807"),
        ExactExample("t div 3", EBigInteger.self, "113427455640312821154458202477256070485"),
        ExactExample("u div two", Int.self, "9223372036854775807"),
        ExactExample("u mod 10", Int.self, "5"),
        ExactExample("n mod 10", Int.self, "-9"),
        ExactExample("t mod u", Int.self, "1"),
        ExactExample("five + 1", Int.self, "6"),
        ExactExample("d + 1", EBigDecimal.self, "1234567891.12345678901234567891"),
        ExactExample("1 + d", EBigDecimal.self, "1234567891.12345678901234567891"),
        ExactExample("d * 2", EBigDecimal.self, "2469135780.24691357802469135782"),
        ExactExample("d - dl", EBigDecimal.self, "0.00000000000000000001"),
        ExactExample("d / 2", EBigDecimal.self, "617283945.061728394506172839455"),
        ExactExample("d + 0.5", EBigDecimal.self, "1234567890.62345678901234567891"),
        ExactExample("u + half", EBigDecimal.self, "18446744073709551615.5"),
        ExactExample("-u", EBigInteger.self, "-18446744073709551615"),
        ExactExample("-n", EBigInteger.self, "9223372036854775809"),
        ExactExample("-d", EBigDecimal.self, "-1234567890.12345678901234567891"),
        ExactExample("-(-u)", EBigInteger.self, "18446744073709551615"),
    ]

    @Test("Arithmetic with arbitrary precision operands is exact", arguments: arithmetic)
    func exactArithmetic(_ example: ExactExample) async throws {
        try await example.check()
    }

    @Test("An arbitrary precision integer combines with a real as a real")
    func integerWithReal() async throws {
        let sum = try await ArbitraryPrecision.value(of: "u + 0.5")
        #expect(sum as? Double == Double(ArbitraryPrecision.largestUnsigned).map { $0 + 0.5 })
        let quotient = try await ArbitraryPrecision.value(of: "u / 2.0")
        #expect(quotient as? Double == Double(ArbitraryPrecision.largestUnsigned).map { $0 / 2 })
    }

    nonisolated static let failures: [FailingExample] = [
        FailingExample("t / 0", .operation),
        FailingExample("t div 0", .operation),
        FailingExample("t mod 0", .operation),
        FailingExample("d / 0", .operation),
        FailingExample("u / zero", .operation),
        FailingExample("d mod 2", .type),
        FailingExample("d div 2", .type),
        FailingExample("u - true", .type),
        FailingExample("u * 'x'", .type),
        FailingExample("d / 3", .operation),
        FailingExample("t + half", .operation),
        FailingExample("Sequence{t, half}->sum()", .operation),
        FailingExample("u < 'x'", .type),
        FailingExample("'x' >= d", .type),
    ]

    @Test("Invalid arithmetic with arbitrary precision operands fails as for Int", arguments: failures)
    func invalidArithmetic(_ example: FailingExample) async throws {
        try await example.check()
    }

    // MARK: Comparison and equality

    nonisolated static let comparisons: [(String, Bool)] = [
        ("u > \(Int.max)", true),
        ("\(Int.max) < u", true),
        ("n < \(Int.min)", true),
        ("n >= \(Int.min)", false),
        ("t > u", true),
        ("u > ul", true),
        ("ul < u", true),
        ("u <= ul", false),
        ("u >= uc", true),
        ("u > 1.5", true),
        ("1.5 < u", true),
        ("d > 1234567890", true),
        ("d < 1234567891", true),
        ("d > dl", true),
        ("dl >= d", false),
        ("u > d", true),
        ("d < 0.5", false),
        ("half < 0.75", true),
        ("five <= 5", true),
        ("u = uc", true),
        ("u = ul", false),
        ("u <> ul", true),
        ("u = ud", true),
        ("ud = u", true),
        ("five = 5", true),
        ("5 = five", true),
        ("five = 5.0", true),
        ("fived = 5", true),
        ("fived = five", true),
        ("half = 0.5", true),
        ("tenth = 0.1", false),
        ("tenth < 0.1", true),
        ("tenth <> 0.1", true),
        ("d = dl", false),
        ("d <> dl", true),
        ("u = 'u'", false),
        ("u = null", false),
        ("u.equals(uc)", true),
        ("u.differs(ul)", true),
    ]

    @Test("Arbitrary precision numbers compare and equal exactly", arguments: comparisons)
    func compareExactly(_ example: (String, Bool)) async throws {
        let result = try await ArbitraryPrecision.value(of: example.0)
        #expect(result as? Bool == example.1, "got \(AQLValues.description(of: result))")
    }

    // MARK: Collections

    nonisolated static let collections: [ExactExample] = [
        ExactExample("Sequence{u, uc, five, 5, 5.0}->asSet()->size()", Int.self, "2"),
        ExactExample("Sequence{u, ul, ud}->asOrderedSet()->size()", Int.self, "2"),
        ExactExample("Sequence{1, u}->count(uc)", Int.self, "1"),
        ExactExample("Sequence{1, u}->indexOf(uc)", Int.self, "2"),
        ExactExample("Sequence{u, 1}->sum()", EBigInteger.self, "18446744073709551616"),
        ExactExample("Sequence{u, n}->sum()", Int.self, "9223372036854775806"),
        ExactExample("Sequence{d, 1}->sum()", EBigDecimal.self, "1234567891.12345678901234567891"),
        ExactExample("Sequence{t, u, n, 0}->max()", EBigInteger.self, ArbitraryPrecision.twoTo128),
        ExactExample("Sequence{t, u, n, 0}->min()", EBigInteger.self, ArbitraryPrecision.belowSmallestInt64),
        ExactExample("Sequence{ul, u, 1}->max()", EBigInteger.self, ArbitraryPrecision.largestUnsigned),
        ExactExample("Sequence{d, 1}->max()", EBigDecimal.self, ArbitraryPrecision.thirtyDigits),
        ExactExample("Sequence{d, dl}->min()", EBigDecimal.self, ArbitraryPrecision.belowThirtyDigits),
        ExactExample("Sequence{u, two}->min()", Int.self, "2"),
        ExactExample("Sequence{u, d}->toString()", String.self, "184467440737095516151234567890.12345678901234567891"),
    ]

    @Test("Collection operations treat arbitrary precision numbers exactly", arguments: collections)
    func collectionOperations(_ example: ExactExample) async throws {
        try await example.check()
    }

    @Test("Arbitrary precision numbers sort by their exact values")
    func sorting() async throws {
        let sorted = try await ArbitraryPrecision.value(of: "Sequence{t, u, ul, n, 0, d, dl}->sortedBy(x | x)")
        let names = ["n", "0", "dl", "d", "ul", "u", "t"]
        let variables = try ArbitraryPrecision.variables()
        let expected = EcoreValueArray(names.map { variables[$0] ?? 0 })
        #expect(AQLValues.areEqual(sorted, expected), "got \(AQLValues.description(of: sorted))")
        let reversed = try await ArbitraryPrecision.value(of: "Sequence{u, t, ul}->sortedBy(x | -x)")
        let descending = [
            ArbitraryPrecision.twoTo128, ArbitraryPrecision.largestUnsigned, ArbitraryPrecision.belowLargestUnsigned,
        ]
        #expect(AQLValues.description(of: reversed) == "[" + descending.joined(separator: ", ") + "]")
    }

    @Test("A sum with a real is a real")
    func sumWithReal() async throws {
        let sum = try await ArbitraryPrecision.value(of: "Sequence{u, 0.5}->sum()")
        #expect(sum as? Double == Double(ArbitraryPrecision.largestUnsigned).map { $0 + 0.5 })
    }

    // MARK: Number services

    nonisolated static let services: [ExactExample] = [
        ExactExample("u.abs()", EBigInteger.self, ArbitraryPrecision.largestUnsigned),
        ExactExample("n.abs()", EBigInteger.self, "9223372036854775809"),
        ExactExample("(-d).abs()", EBigDecimal.self, ArbitraryPrecision.thirtyDigits),
        ExactExample("u.max(t)", EBigInteger.self, ArbitraryPrecision.twoTo128),
        ExactExample("u.min(1)", Int.self, "1"),
        ExactExample("u.max(n)", EBigInteger.self, ArbitraryPrecision.largestUnsigned),
        ExactExample("d.max(1)", EBigDecimal.self, ArbitraryPrecision.thirtyDigits),
        ExactExample("1.max(d)", EBigDecimal.self, ArbitraryPrecision.thirtyDigits),
        ExactExample("d.min(dl)", EBigDecimal.self, ArbitraryPrecision.belowThirtyDigits),
        ExactExample("u.floor()", EBigInteger.self, ArbitraryPrecision.largestUnsigned),
        ExactExample("n.ceil()", EBigInteger.self, ArbitraryPrecision.belowSmallestInt64),
        ExactExample("t.round()", EBigInteger.self, ArbitraryPrecision.twoTo128),
        ExactExample("d.floor()", Int.self, "1234567890"),
        ExactExample("d.ceil()", Int.self, "1234567891"),
        ExactExample("d.round()", Int.self, "1234567890"),
        ExactExample("(-d).floor()", Int.self, "-1234567891"),
        ExactExample("(-d).ceil()", Int.self, "-1234567890"),
        ExactExample("half.round()", Int.self, "1"),
        ExactExample("nhalf.round()", Int.self, "-3"),
        ExactExample("dh.floor()", EBigInteger.self, "123456789012345678901234567890"),
        ExactExample("dh.ceil()", EBigInteger.self, "123456789012345678901234567891"),
        ExactExample("dh.round()", EBigInteger.self, "123456789012345678901234567891"),
        ExactExample("(-dh).round()", EBigInteger.self, "-123456789012345678901234567891"),
        ExactExample("(-dh).floor()", EBigInteger.self, "-123456789012345678901234567891"),
        ExactExample("r70.floor()", EBigInteger.self, "1180591620717411303424"),
        ExactExample("(-r70).ceil()", EBigInteger.self, "-1180591620717411303424"),
        ExactExample("r93.round()", EBigInteger.self, "9300000000000000000"),
        ExactExample("f100.floor()", EBigInteger.self, "1267650600228229401496703205376"),
        ExactExample("u.div(2)", Int.self, "9223372036854775807"),
        ExactExample("t.div(u)", EBigInteger.self, "18446744073709551617"),
        ExactExample("u.mod(10)", Int.self, "5"),
        ExactExample("u.add(1)", EBigInteger.self, "18446744073709551616"),
        ExactExample("d.add(1)", EBigDecimal.self, "1234567891.12345678901234567891"),
        ExactExample("u.toString()", String.self, ArbitraryPrecision.largestUnsigned),
        ExactExample("n.toString()", String.self, ArbitraryPrecision.belowSmallestInt64),
        ExactExample("t.toString()", String.self, ArbitraryPrecision.twoTo128),
        ExactExample("d.toString()", String.self, ArbitraryPrecision.thirtyDigits),
        ExactExample("'u=' + u", String.self, "u=18446744073709551615"),
        ExactExample("d + ' units'", String.self, "1234567890.12345678901234567891 units"),
    ]

    @Test("Number services treat arbitrary precision numbers exactly", arguments: services)
    func numberServices(_ example: ExactExample) async throws {
        try await example.check()
    }

    nonisolated static let serviceFailures: [FailingExample] = [
        FailingExample("t.div(0)", .operation),
        FailingExample("t.mod(0)", .operation),
        FailingExample("d.div(2)", .operation),
        FailingExample("inf.floor()", .operation),
        FailingExample("(-inf).ceil()", .operation),
        FailingExample("nan.round()", .operation),
        FailingExample("u.max('x')", .type),
    ]

    @Test("Invalid number service calls fail without trapping", arguments: serviceFailures)
    func invalidServiceCalls(_ example: FailingExample) async throws {
        try await example.check()
    }

    // MARK: Type tests

    nonisolated static let typeTests: [(String, Bool)] = [
        ("u.oclIsKindOf(Integer)", true),
        ("u.oclIsTypeOf(Integer)", true),
        ("u.oclIsKindOf(EInt)", true),
        ("u.oclIsKindOf(Real)", false),
        ("u.oclIsKindOf(String)", false),
        ("d.oclIsKindOf(Real)", true),
        ("d.oclIsTypeOf(Real)", true),
        ("d.oclIsKindOf(EDouble)", true),
        ("d.oclIsKindOf(Integer)", false),
        ("Sequence{u, 'a', d, 1}->filter(Integer)->size() = 2", true),
        ("Sequence{u, 'a', d, 1.5}->filter(Real)->size() = 2", true),
    ]

    @Test("Arbitrary precision numbers test as integers and reals", arguments: typeTests)
    func typeTests(_ example: (String, Bool)) async throws {
        let result = try await ArbitraryPrecision.value(of: example.0)
        #expect(result as? Bool == example.1, "got \(AQLValues.description(of: result))")
    }

    @Test("Diagnostics name arbitrary precision numbers as Integer and Real")
    func diagnosticTypeNames() throws {
        let variables = try ArbitraryPrecision.variables()
        #expect(AQLValueType(of: variables["u"]).name == AQLBuiltInType.integer)
        #expect(AQLValueType(of: variables["d"]).name == AQLBuiltInType.real)
    }

    // MARK: Integer arguments

    nonisolated static let arguments: [ExactExample] = [
        ExactExample("Sequence{'a', 'b', 'c'}->at(two)", String.self, "b"),
        ExactExample("Sequence{'a', 'b', 'c'}->subSequence(one, two)->size()", Int.self, "2"),
        ExactExample("Sequence{'a', 'b', 'c'}->drop(two)->size()", Int.self, "1"),
        ExactExample("'hello'.substring(two, three)", String.self, "el"),
        ExactExample("'hello'.at(two)", String.self, "e"),
        ExactExample("'hello'.first(two)", String.self, "he"),
    ]

    @Test("An arbitrary precision integer within the range of Int serves as an index", arguments: arguments)
    func integerArguments(_ example: ExactExample) async throws {
        try await example.check()
    }

    nonisolated static let outOfRangeArguments: [FailingExample] = [
        FailingExample("Sequence{'a', 'b', 'c'}->at(u)", .operation),
        FailingExample("Sequence{'a', 'b', 'c'}->at(n)", .operation),
        FailingExample("Sequence{'a', 'b', 'c'}->subSequence(1, t)", .operation),
        FailingExample("Sequence{'a', 'b', 'c'}->drop(u)", .operation),
        FailingExample("'hello'.substring(u)", .operation),
        FailingExample("'hello'.first(t)", .operation),
        FailingExample("'hello'.at(d)", .type),
    ]

    @Test("An integer argument beyond the range of Int fails without trapping", arguments: outOfRangeArguments)
    func outOfRangeIntegerArguments(_ example: FailingExample) async throws {
        try await example.check()
    }

    // MARK: Value helpers

    @Test("The value helpers classify, view, compare and print arbitrary precision numbers")
    func valueHelpers() throws {
        let variables = try ArbitraryPrecision.variables()
        let u = variables["u"], ul = variables["ul"], d = variables["d"], five = variables["five"]
        #expect(AQLValues.isNumber(u))
        #expect(AQLValues.isNumber(d))
        #expect(AQLValues.isNumber(five))
        #expect(AQLValues.integer(u) == nil)
        #expect(AQLValues.integer(d) == nil)
        #expect(AQLValues.numericValue(u) == nil)
        #expect(AQLValues.numericValue(d) == nil)
        #expect(AQLValues.compare(u, ul) == .orderedDescending)
        #expect(AQLValues.compare(ul, u) == .orderedAscending)
        #expect(AQLValues.compare(u, variables["uc"]) == .orderedSame)
        #expect(AQLValues.compare(d, 1.5) == .orderedDescending)
        #expect(AQLValues.compare(u, "x") == nil)
        #expect(AQLValues.areEqual(u, variables["ud"]))
        #expect(!AQLValues.areEqual(u, ul))
        #expect(AQLValues.areEqual(five, 5))
        #expect(AQLValues.description(of: u) == ArbitraryPrecision.largestUnsigned)
        #expect(AQLValues.description(of: d) == ArbitraryPrecision.thirtyDigits)
        #expect(AQLValues.distinct([u!, ul!, variables["uc"]!, d!, variables["dl"]!, d!]).count == 4)
        #expect(AQLValues.distinct([five!, 5, 5.0, variables["fived"]!, u!, variables["ud"]!]).count == 2)
    }

    // MARK: Integer overflow

    nonisolated static let overflows: [ExactExample] = [
        ExactExample("mx + 1", EBigInteger.self, "\(EBigInteger(Int.max) + 1)"),
        ExactExample("1 + mx", EBigInteger.self, "\(EBigInteger(Int.max) + 1)"),
        ExactExample("mn - 1", EBigInteger.self, "\(EBigInteger(Int.min) - 1)"),
        ExactExample("mx * 2", EBigInteger.self, "\(EBigInteger(Int.max) * 2)"),
        ExactExample("mn / -1", EBigInteger.self, "\(-EBigInteger(Int.min))"),
        ExactExample("mn div -1", EBigInteger.self, "\(-EBigInteger(Int.min))"),
        ExactExample("mn mod -1", Int.self, "0"),
        ExactExample("-mn", EBigInteger.self, "\(-EBigInteger(Int.min))"),
        ExactExample("mn.abs()", EBigInteger.self, "\(-EBigInteger(Int.min))"),
        ExactExample("mn.div(-1)", EBigInteger.self, "\(-EBigInteger(Int.min))"),
        ExactExample("mn.mod(-1)", Int.self, "0"),
        ExactExample("Sequence{mx, 1}->sum()", EBigInteger.self, "\(EBigInteger(Int.max) + 1)"),
        ExactExample("Sequence{mx, 1, -2}->sum()", Int.self, "\(Int.max - 1)"),
        ExactExample("mx + 1 - 1", Int.self, "\(Int.max)"),
    ]

    @Test("Int arithmetic that overflows gives the exact result", arguments: overflows)
    func integerOverflow(_ example: ExactExample) async throws {
        try await example.check()
    }
}
