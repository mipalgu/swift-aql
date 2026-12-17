//
//  AQLOverflowDeterminismTests.swift
//  AQL
//
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import EMFBase
import Foundation
import Testing

@testable import AQL

/// Boundary tests confirming deterministic arithmetic and index behaviour across optimisation levels.
@MainActor
@Suite("AQL deterministic overflow handling")
struct AQLOverflowDeterminismTests {
    /// Returns its argument without allowing the optimiser to fold it as a literal.
    @inline(never)
    private static func runtimeInt(_ value: Int) -> Int { value }

    /// Returns its argument without allowing the optimiser to fold it as a literal.
    @inline(never)
    private static func runtimeDouble(_ value: Double) -> Double { value }

    /// Evaluates an AQL expression with runtime-supplied variables.
    private func evaluate(
        _ source: String,
        variables: [String: (any EcoreValue)?] = [:]
    ) async throws -> (any EcoreValue)? {
        let context = makeContext()
        for (name, value) in variables {
            context.setVariable(name, value: value)
        }
        let parsed = AQLParser().parse(source)
        let expression = try #require(parsed.expression, "\(parsed.diagnostics)")
        return try await expression.evaluate(in: context)
    }

    @Test("Binary integer operators promote deterministically on overflow")
    func binaryIntegerOverflow() async throws {
        let maxVal = Self.runtimeInt(.max)
        let minVal = Self.runtimeInt(.min)
        let one = Self.runtimeInt(1)
        let negOne = Self.runtimeInt(-1)
        let two = Self.runtimeInt(2)
        let vars: [String: (any EcoreValue)?] = [
            "mx": maxVal, "mn": minVal, "one": one, "negOne": negOne, "two": two,
        ]

        let sum = try #require(try await evaluate("mx + one", variables: vars))
        #expect(type(of: sum) == EBigInteger.self)
        #expect(sum as? EBigInteger == EBigInteger(maxVal) + 1)

        let diff = try #require(try await evaluate("mn - one", variables: vars))
        #expect(type(of: diff) == EBigInteger.self)
        #expect(diff as? EBigInteger == EBigInteger(minVal) - 1)

        let prod = try #require(try await evaluate("mx * two", variables: vars))
        #expect(type(of: prod) == EBigInteger.self)
        #expect(prod as? EBigInteger == EBigInteger(maxVal) * 2)

        let negProd = try #require(try await evaluate("mn * negOne", variables: vars))
        #expect(type(of: negProd) == EBigInteger.self)
        #expect(negProd as? EBigInteger == -EBigInteger(minVal))

        let quot = try #require(try await evaluate("mn / negOne", variables: vars))
        #expect(type(of: quot) == EBigInteger.self)
        #expect(quot as? EBigInteger == -EBigInteger(minVal))

        let intDiv = try #require(try await evaluate("mn div negOne", variables: vars))
        #expect(type(of: intDiv) == EBigInteger.self)
        #expect(intDiv as? EBigInteger == -EBigInteger(minVal))

        let rem = try #require(try await evaluate("mn mod negOne", variables: vars))
        #expect(type(of: rem) == Int.self)
        #expect(rem as? Int == 0)

        let subOk = try #require(try await evaluate("mx - one", variables: vars))
        #expect(type(of: subOk) == Int.self)
        #expect(subOk as? Int == maxVal - 1)

        let addOk = try #require(try await evaluate("mn + one", variables: vars))
        #expect(type(of: addOk) == Int.self)
        #expect(addOk as? Int == minVal + 1)
    }

    @Test("Integer comparisons with Real preserve Bool type and Double comparison semantics")
    func integerRealComparisonBoundaries() async throws {
        let maxVal = Self.runtimeInt(.max)
        let minVal = Self.runtimeInt(.min)
        let vars: [String: (any EcoreValue)?] = [
            "mx": maxVal,
            "mn": minVal,
            "dMax": Self.runtimeDouble(Double(Int.max)),
            "dMin": Self.runtimeDouble(Double(Int.min)),
            "dMaxBelow": Self.runtimeDouble(Double(Int.max).nextDown),
            "inf": Self.runtimeDouble(.infinity),
            "negInf": Self.runtimeDouble(-.infinity),
            "nan": Self.runtimeDouble(.nan),
        ]

        let cases: [(String, Bool)] = [
            ("mx = dMax", true),
            ("mx <> dMax", false),
            ("mx < dMax", false),
            ("mx <= dMax", true),
            ("mx > dMax", false),
            ("mx >= dMax", true),
            ("mx > dMaxBelow", true),
            ("mn = dMin", true),
            ("mn < dMin", false),
            ("mx < inf", true),
            ("mn > negInf", true),
            ("mx = nan", false),
            ("mx <> nan", true),
            ("mx < nan", false),
            ("mx <= nan", false),
            ("mx > nan", false),
            ("mx >= nan", false),
        ]
        for (source, expected) in cases {
            let value = try #require(try await evaluate(source, variables: vars), "\(source)")
            #expect(type(of: value) == Bool.self, "\(source) type")
            #expect(value as? Bool == expected, "\(source) value")
        }
    }

    @Test("Division and remainder by zero throw invalidOperation")
    func divisionAndModuloByZero() async throws {
        let one = Self.runtimeInt(1)
        let zero = Self.runtimeInt(0)
        let oneD = Self.runtimeDouble(1.0)
        let zeroD = Self.runtimeDouble(0.0)
        let negZeroD = Self.runtimeDouble(-0.0)
        let vars: [String: (any EcoreValue)?] = [
            "one": one, "zero": zero, "oneD": oneD, "zeroD": zeroD, "negZeroD": negZeroD,
        ]

        for source in ["one / zero", "one div zero", "one mod zero", "one.div(zero)", "one.mod(zero)", "oneD / zeroD", "oneD / negZeroD"] {
            await #expect(throws: AQLExecutionError.self) {
                _ = try await evaluate(source, variables: vars)
            }
        }
    }

    @Test("Unary negation and abs handle signed minimum and boundary values")
    func unaryNegationAndAbs() async throws {
        let minVal = Self.runtimeInt(.min)
        let maxVal = Self.runtimeInt(.max)
        let negOne = Self.runtimeInt(-1)
        let zero = Self.runtimeInt(0)
        let one = Self.runtimeInt(1)
        let vars: [String: (any EcoreValue)?] = [
            "mn": minVal, "mx": maxVal, "negOne": negOne, "zero": zero, "one": one,
            "mnPlusOne": Self.runtimeInt(Int.min + 1),
            "negInf": Self.runtimeDouble(-.infinity),
            "nan": Self.runtimeDouble(.nan),
        ]

        let negMin = try #require(try await evaluate("-mn", variables: vars))
        #expect(type(of: negMin) == EBigInteger.self)
        #expect(negMin as? EBigInteger == -EBigInteger(minVal))
        let negMax = try #require(try await evaluate("-mx", variables: vars))
        #expect(type(of: negMax) == Int.self)
        #expect(negMax as? Int == -maxVal)
        #expect(try await evaluate("-zero", variables: vars) as? Int == 0)
        #expect(try await evaluate("-mnPlusOne", variables: vars) as? Int == Int.max)

        let absMin = try #require(try await evaluate("mn.abs()", variables: vars))
        #expect(type(of: absMin) == EBigInteger.self)
        #expect(absMin as? EBigInteger == -EBigInteger(minVal))
        let absMinPlusOne = try #require(try await evaluate("mnPlusOne.abs()", variables: vars))
        #expect(type(of: absMinPlusOne) == Int.self)
        #expect(absMinPlusOne as? Int == Int.max)
        #expect(try await evaluate("mx.abs()", variables: vars) as? Int == Int.max)
        #expect(try await evaluate("zero.abs()", variables: vars) as? Int == 0)
        #expect(try await evaluate("negOne.abs()", variables: vars) as? Int == 1)
        #expect(try await evaluate("one.abs()", variables: vars) as? Int == 1)
        #expect(try await evaluate("negInf.abs()", variables: vars) as? Double == .infinity)
        let absNan = try #require(try await evaluate("nan.abs()", variables: vars) as? Double)
        #expect(absNan.isNaN)
    }

    @Test("Number services div, mod and Real-to-Integer rounding handle boundaries and non-finite doubles")
    func numberServicesBoundaries() async throws {
        let minVal = Self.runtimeInt(.min)
        let negOne = Self.runtimeInt(-1)
        let insideMax = Self.runtimeDouble(Double(Int.max).nextDown)
        let outsideMax = Self.runtimeDouble(Double(Int.max))
        let exactMin = Self.runtimeDouble(Double(Int.min))
        let outsideMin = Self.runtimeDouble(Double(Int.min).nextDown)
        let vars: [String: (any EcoreValue)?] = [
            "mn": minVal,
            "negOne": negOne,
            "negZero": Self.runtimeDouble(-0.0),
            "insideMax": insideMax,
            "outsideMax": outsideMax,
            "exactMin": exactMin,
            "outsideMin": outsideMin,
            "huge": Self.runtimeDouble(1e30),
            "negHuge": Self.runtimeDouble(-1e30),
            "inf": Self.runtimeDouble(.infinity),
            "negInf": Self.runtimeDouble(-.infinity),
            "nan": Self.runtimeDouble(.nan),
        ]

        let divRes = try #require(try await evaluate("mn.div(negOne)", variables: vars))
        #expect(type(of: divRes) == EBigInteger.self)
        #expect(divRes as? EBigInteger == -EBigInteger(minVal))

        let modRes = try #require(try await evaluate("mn.mod(negOne)", variables: vars))
        #expect(type(of: modRes) == Int.self)
        #expect(modRes as? Int == 0)

        for service in ["floor", "ceil", "round"] {
            let negZeroRes = try #require(try await evaluate("negZero.\(service)()", variables: vars))
            #expect(type(of: negZeroRes) == Int.self)
            #expect(negZeroRes as? Int == 0)

            let inMax = try #require(try await evaluate("insideMax.\(service)()", variables: vars))
            #expect(type(of: inMax) == Int.self)
            #expect(inMax as? Int == Int(insideMax))

            let outMax = try #require(try await evaluate("outsideMax.\(service)()", variables: vars))
            #expect(type(of: outMax) == EBigInteger.self)
            #expect(outMax as? EBigInteger == EBigInteger(Int.max) + 1)

            let atMin = try #require(try await evaluate("exactMin.\(service)()", variables: vars))
            #expect(type(of: atMin) == Int.self)
            #expect(atMin as? Int == Int.min)

            let outMin = try #require(try await evaluate("outsideMin.\(service)()", variables: vars))
            #expect(type(of: outMin) == EBigInteger.self)
            #expect(outMin as? EBigInteger == EcoreNumber.bigInteger(parsing: "-9223372036854777856"))

            let pos = try #require(try await evaluate("huge.\(service)()", variables: vars))
            #expect(type(of: pos) == EBigInteger.self)
            let neg = try #require(try await evaluate("negHuge.\(service)()", variables: vars))
            #expect(type(of: neg) == EBigInteger.self)

            for nonFinite in ["inf", "negInf", "nan"] {
                do {
                    _ = try await evaluate("\(nonFinite).\(service)()", variables: vars)
                    Issue.record("\(nonFinite).\(service)() should throw invalidOperation")
                } catch AQLExecutionError.invalidOperation {
                    // Expected
                }
            }
        }

        // ceiling and toInteger are not defined on Real
        for unsupported in ["negZero.ceiling()", "negZero.toInteger()"] {
            await #expect(throws: AQLExecutionError.self) {
                _ = try await evaluate(unsupported, variables: vars)
            }
        }

        // Real arguments passed where an integer index, count or position is expected throw typeError
        let realIndexVars: [String: (any EcoreValue)?] = ["r": Self.runtimeDouble(1.0)]
        for source in [
            "Sequence{'a', 'b'}->at(r)",
            "Sequence{'a', 'b'}->subSequence(r, r)",
            "Sequence{'a', 'b'}->insertAt(r, 'x')",
            "Sequence{'a', 'b'}->drop(r)",
            "Sequence{'a', 'b'}->dropRight(r)",
            "'abc'.substring(r)",
            "'abc'.at(r)",
            "'abc'.index('b', r)",
            "'abc'.lastIndex('b', r)",
            "'abc'.first(r)",
            "'abc'.last(r)",
        ] {
            do {
                _ = try await evaluate(source, variables: realIndexVars)
                Issue.record("\(source) should throw typeError")
            } catch AQLExecutionError.typeError {
                // Expected
            }
        }
    }

    @Test("Collection services handle boundary sums and indices deterministically")
    func collectionServicesBoundaries() async throws {
        let maxVal = Self.runtimeInt(.max)
        let minVal = Self.runtimeInt(.min)
        let one = Self.runtimeInt(1)
        let negOne = Self.runtimeInt(-1)
        let zero = Self.runtimeInt(0)
        let vars: [String: (any EcoreValue)?] = [
            "mx": maxVal, "mn": minVal, "one": one, "negOne": negOne, "zero": zero,
            "big": EBigInteger(maxVal) + 1,
        ]

        let sumPos = try #require(try await evaluate("Sequence{mx, one}->sum()", variables: vars))
        #expect(type(of: sumPos) == EBigInteger.self)
        #expect(sumPos as? EBigInteger == EBigInteger(maxVal) + 1)
        let sumNeg = try #require(try await evaluate("Sequence{mn, negOne}->sum()", variables: vars))
        #expect(type(of: sumNeg) == EBigInteger.self)
        #expect(sumNeg as? EBigInteger == EBigInteger(minVal) - 1)
        let sumCancel = try #require(try await evaluate("Sequence{mx, mn}->sum()", variables: vars))
        #expect(type(of: sumCancel) == Int.self)
        #expect(sumCancel as? Int == -1)

        #expect(try await evaluate("Sequence{'a', 'b'}->at(mn)", variables: vars) == nil)
        #expect(try await evaluate("Sequence{'a', 'b'}->at(zero)", variables: vars) == nil)
        #expect(try await evaluate("Sequence{'a', 'b'}->at(one)", variables: vars) as? String == "a")
        #expect(try await evaluate("Sequence{'a', 'b'}->at(mx)", variables: vars) == nil)

        #expect(try await evaluate("Sequence{'a', 'b'}->subSequence(mn, one)", variables: vars) == nil)
        #expect(try await evaluate("Sequence{'a', 'b'}->subSequence(one, mx)", variables: vars) == nil)
        #expect(try await evaluate("Sequence{'a', 'b'}->subSequence(mx, mx)", variables: vars) == nil)
        let sub = try #require(try await evaluate("Sequence{'a', 'b'}->subSequence(one, one)", variables: vars) as? EcoreValueArray)
        #expect(sub.values as? [String] == ["a"])

        #expect(try await evaluate("Sequence{'a', 'b'}->insertAt(mn, 'x')", variables: vars) == nil)
        #expect(try await evaluate("Sequence{'a', 'b'}->insertAt(mx, 'x')", variables: vars) == nil)
        let inserted = try #require(try await evaluate("Sequence{'a', 'b'}->insertAt(one, 'x')", variables: vars) as? EcoreValueArray)
        #expect(inserted.values as? [String] == ["x", "a", "b"])

        let droppedMax = try #require(try await evaluate("Sequence{'a', 'b'}->drop(mx)", variables: vars) as? EcoreValueArray)
        #expect(droppedMax.values.isEmpty)
        let droppedMin = try #require(try await evaluate("Sequence{'a', 'b'}->drop(mn)", variables: vars) as? EcoreValueArray)
        #expect(droppedMin.values as? [String] == ["a", "b"])
        let droppedRightMax = try #require(try await evaluate("Sequence{'a', 'b'}->dropRight(mx)", variables: vars) as? EcoreValueArray)
        #expect(droppedRightMax.values.isEmpty)
        let droppedRightMin = try #require(try await evaluate("Sequence{'a', 'b'}->dropRight(mn)", variables: vars) as? EcoreValueArray)
        #expect(droppedRightMin.values as? [String] == ["a", "b"])

        await #expect(throws: AQLExecutionError.self) {
            _ = try await evaluate("Sequence{'a', 'b'}->at(big)", variables: vars)
        }
    }

    @Test("String services handle boundary indices without overflow or traps")
    func stringServicesBoundaries() async throws {
        let maxVal = Self.runtimeInt(.max)
        let minVal = Self.runtimeInt(.min)
        let one = Self.runtimeInt(1)
        let zero = Self.runtimeInt(0)
        let negOne = Self.runtimeInt(-1)
        let vars: [String: (any EcoreValue)?] = [
            "mx": maxVal, "mxMinusOne": Self.runtimeInt(Int.max - 1),
            "mn": minVal, "one": one, "zero": zero, "negOne": negOne,
        ]

        // lastIndex with large from must not overflow when adding needle length
        #expect(try await evaluate("'abc'.lastIndex('b', mx)", variables: vars) as? Int == 2)
        #expect(try await evaluate("'abc'.lastIndex('bc', mxMinusOne)", variables: vars) as? Int == 2)
        #expect(try await evaluate("'abc'.lastIndex('z', mx)", variables: vars) as? Int == -1)
        #expect(try await evaluate("'abc'.lastIndex('', mx)", variables: vars) as? Int == 4)
        #expect(try await evaluate("'abc'.lastIndex('b', mn)", variables: vars) as? Int == -1)
        #expect(try await evaluate("'abc'.lastIndex('b', negOne)", variables: vars) as? Int == -1)

        // index with boundary from
        #expect(try await evaluate("'abc'.index('b', mx)", variables: vars) as? Int == -1)
        #expect(try await evaluate("'abc'.index('', mx)", variables: vars) as? Int == -1)
        #expect(try await evaluate("'abc'.index('b', mn)", variables: vars) as? Int == 2)

        // substring and at with boundary positions
        #expect(try await evaluate("'abc'.substring(mn)", variables: vars) == nil)
        #expect(try await evaluate("'abc'.substring(mx)", variables: vars) == nil)
        #expect(try await evaluate("'abc'.substring(one, mx)", variables: vars) == nil)
        #expect(try await evaluate("'abc'.substring(one, one)", variables: vars) as? String == "a")
        #expect(try await evaluate("'abc'.at(mn)", variables: vars) == nil)
        #expect(try await evaluate("'abc'.at(zero)", variables: vars) == nil)
        #expect(try await evaluate("'abc'.at(one)", variables: vars) as? String == "a")
        #expect(try await evaluate("'abc'.at(mx)", variables: vars) == nil)

        // first and last with boundary counts
        #expect(try await evaluate("'abc'.first(mn)", variables: vars) == nil)
        #expect(try await evaluate("'abc'.first(mx)", variables: vars) as? String == "abc")
        #expect(try await evaluate("'abc'.last(mn)", variables: vars) == nil)
        #expect(try await evaluate("'abc'.last(mx)", variables: vars) as? String == "abc")

        // String-to-number conversions on out-of-range inputs
        #expect(try await evaluate("'9223372036854775808'.toInteger()") == nil)
        #expect(try await evaluate("'-9223372036854775809'.toInteger()") == nil)
        let hugeReal = try #require(try await evaluate("'1e500'.toReal()") as? Double)
        #expect(hugeReal.isInfinite)
    }

    @Test("Tokeniser reports out-of-range integer literals without trapping")
    func tokeniserOutOfRangeInteger() {
        let result = AQLTokeniser.tokenise("9223372036854775808")
        #expect(!result.diagnostics.isEmpty)
        #expect(result.tokens.first?.kind == .invalid("9223372036854775808"))
    }
}
