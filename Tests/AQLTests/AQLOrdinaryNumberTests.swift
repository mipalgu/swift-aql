//
//  AQLOrdinaryNumberTests.swift
//  AQL
//
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Foundation
import Testing

@testable import AQL

/// Pins the values, Swift types and texts that `Int` and `Double` operands give.
@MainActor
@Suite("AQL ordinary numbers")
struct AQLOrdinaryNumberTests {

    nonisolated static let examples: [ExactExample] = [
        ExactExample("1 + 2", Int.self, "3"),
        ExactExample("1 + 2.5", Double.self, "3.5"),
        ExactExample("2.5 + 1", Double.self, "3.5"),
        ExactExample("1.5 + 2.5", Double.self, "4.0"),
        ExactExample("5 - 7", Int.self, "-2"),
        ExactExample("5 - 0.5", Double.self, "4.5"),
        ExactExample("6 * 7", Int.self, "42"),
        ExactExample("2.5 * 2", Double.self, "5.0"),
        ExactExample("7 / 2", Int.self, "3"),
        ExactExample("-7 / 2", Int.self, "-3"),
        ExactExample("7.0 / 2", Double.self, "3.5"),
        ExactExample("7 / 2.0", Double.self, "3.5"),
        ExactExample("7 div 2", Int.self, "3"),
        ExactExample("-7 div 2", Int.self, "-3"),
        ExactExample("7 mod 3", Int.self, "1"),
        ExactExample("-7 mod 3", Int.self, "-1"),
        ExactExample("-(3)", Int.self, "-3"),
        ExactExample("-(2.5)", Double.self, "-2.5"),
        ExactExample("mx", Int.self, "\(Int.max)"),
        ExactExample("mx - 1", Int.self, "\(Int.max - 1)"),
        ExactExample("mn + 1", Int.self, "\(Int.min + 1)"),
        ExactExample("mx / -1", Int.self, "\(-Int.max)"),
        ExactExample("mx * 1", Int.self, "\(Int.max)"),
        ExactExample("-mx", Int.self, "\(-Int.max)"),
        ExactExample("mx + 0.0", Double.self, AQLValues.description(of: Double(Int.max))),
        ExactExample("1 + 'x'", String.self, "1x"),
        ExactExample("'x' + 2.5", String.self, "x2.5"),
        ExactExample("2.5.toString()", String.self, "2.5"),
        ExactExample("10.toString()", String.self, "10"),
        ExactExample("Sequence{1, 2}->sum()", Int.self, "3"),
        ExactExample("Sequence{1, 2.5}->sum()", Double.self, "3.5"),
        ExactExample("Sequence{0.5, 0.25}->sum()", Double.self, "0.75"),
        ExactExample("Sequence{}->sum()", Int.self, "0"),
        ExactExample("Sequence{3, 1, 2}->max()", Int.self, "3"),
        ExactExample("Sequence{3, 1, 2}->min()", Int.self, "1"),
        ExactExample("Sequence{1, 2.5}->max()", Double.self, "2.5"),
        ExactExample("Sequence{1, 2.5}->min()", Double.self, "1.0"),
        ExactExample("Sequence{3, 1, 2}->sortedBy(i | i)->first()", Int.self, "1"),
        ExactExample("Sequence{1, 1.0, 2}->asSet()->size()", Int.self, "2"),
        ExactExample("3.max(5)", Int.self, "5"),
        ExactExample("3.max(5.5)", Double.self, "5.5"),
        ExactExample("3.min(5.5)", Double.self, "3.0"),
        ExactExample("(-3).abs()", Int.self, "3"),
        ExactExample("(-2.5).abs()", Double.self, "2.5"),
        ExactExample("5.floor()", Int.self, "5"),
        ExactExample("2.5.floor()", Int.self, "2"),
        ExactExample("(-2.5).floor()", Int.self, "-3"),
        ExactExample("2.5.ceil()", Int.self, "3"),
        ExactExample("2.5.round()", Int.self, "3"),
        ExactExample("(-2.5).round()", Int.self, "-3"),
        ExactExample("7.div(2)", Int.self, "3"),
        ExactExample("-7.mod(3)", Int.self, "-1"),
        ExactExample("1.add(2.5)", Double.self, "3.5"),
        ExactExample("Sequence{'a', 'b', 'c'}->at(2)", String.self, "b"),
        ExactExample("'hello'.substring(2, 3)", String.self, "el"),
    ]

    @Test("Int and Double operands give these values, types and texts", arguments: examples)
    func ordinaryNumbers(_ example: ExactExample) async throws {
        try await example.check()
    }

    nonisolated static let comparisons: [(String, Bool)] = [
        ("1 < 2", true),
        ("2 <= 2", true),
        ("3 > 2.5", true),
        ("2.5 >= 3", false),
        ("1 = 1.0", true),
        ("1.0 = 1", true),
        ("1 <> 2", true),
        ("0.1 + 0.2 = 0.3", false),
        ("mx = mx + 0", true),
        ("'a' < 'b'", true),
        ("1 = '1'", false),
        ("1.oclIsKindOf(Integer)", true),
        ("1.oclIsKindOf(Real)", false),
        ("1.5.oclIsKindOf(Real)", true),
        ("1.5.oclIsKindOf(Integer)", false),
        ("1.oclIsTypeOf(EInt)", true),
        ("'1'.oclIsKindOf(Integer)", false),
    ]

    @Test("Int and Double operands compare by value", arguments: comparisons)
    func ordinaryComparisons(_ example: (String, Bool)) async throws {
        let result = try await ArbitraryPrecision.value(of: example.0)
        #expect(result as? Bool == example.1, "got \(AQLValues.description(of: result))")
    }

    nonisolated static let failures: [FailingExample] = [
        FailingExample("1 / 0", .operation),
        FailingExample("1.5 / 0", .operation),
        FailingExample("1 div 0", .operation),
        FailingExample("1 mod 0", .operation),
        FailingExample("7.5 mod 2", .type),
        FailingExample("7.5 div 2", .type),
        FailingExample("true + 1", .type),
        FailingExample("1 < 'a'", .type),
        FailingExample("-'a'", .type),
        FailingExample("7.div(0)", .operation),
        FailingExample("7.5.div(2)", .operation),
        FailingExample("Sequence{'a'}->at(1.5)", .type),
        FailingExample("Sequence{1, 'a'}->sum()", .type),
        FailingExample("1.max('a')", .type),
    ]

    @Test("Invalid Int and Double operations fail with an execution error", arguments: failures)
    func ordinaryFailures(_ example: FailingExample) async throws {
        try await example.check()
    }

    @Test("Other fixed-width numbers equal, compare and test their types by value")
    func otherFixedWidthNumbers() throws {
        let long: any EcoreValue = Int64(5)
        let short: any EcoreValue = Int16(3)
        let byte: any EcoreValue = Int8(-2)
        let float: any EcoreValue = Float(2.5)
        #expect(AQLValues.areEqual(long, 5))
        #expect(AQLValues.areEqual(long, 5.0))
        #expect(AQLValues.areEqual(float, 2.5))
        #expect(!AQLValues.areEqual(float, 2))
        #expect(AQLValues.compare(short, 4) == .orderedAscending)
        #expect(AQLValues.compare(byte, -2.5) == .orderedDescending)
        #expect(AQLValues.compare(float, 2.5) == .orderedSame)
        #expect(AQLValues.isNumber(byte))
        #expect(AQLValues.integer(long) == 5)
        #expect(AQLValues.integer(float) == nil)
        #expect(AQLValues.numericValue(float) == 2.5)
        #expect(AQLValues.numericValue(short) == 3)
        #expect(AQLValues.description(of: long) == "5")
        #expect(AQLValues.description(of: float) == "2.5")
        #expect(AQLTypeDescriptor(typeName: AQLBuiltInType.integer).isKind(long))
        #expect(AQLTypeDescriptor(typeName: "ELong").isType(byte))
        #expect(!AQLTypeDescriptor(typeName: AQLBuiltInType.real).isKind(long))
        #expect(AQLTypeDescriptor(typeName: AQLBuiltInType.real).isKind(float))
        #expect(!AQLTypeDescriptor(typeName: AQLBuiltInType.integer).isKind(float))
        #expect(!AQLTypeDescriptor(typeName: AQLBuiltInType.integer).isKind(true))
        #expect(!AQLTypeDescriptor(typeName: AQLBuiltInType.real).isKind("1.5"))
        #expect(AQLValueType(of: long).name == AQLBuiltInType.integer)
        #expect(AQLValueType(of: float).name == AQLBuiltInType.real)
        #expect(AQLValueType(of: 1).name == AQLBuiltInType.integer)
        #expect(AQLValueType(of: 1.5).name == AQLBuiltInType.real)
        #expect(AQLValues.distinct([1, 1.0, long, float, 2.5, "1"]).count == 4)
    }
}
