//
//  AQLNumberServices.swift
//  AQL
//
//  Created by Rene Hexel on 1/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import EMFBase
import Foundation

/// Services available on integers and reals.
///
/// Provides `abs`, `min(other)`, `max(other)`, `floor`, `ceil`, `round`, `div(other)`,
/// `mod(other)` and `add(other)`, which yields what `+` yields, so that `1.add(2)` is `3` and
/// `1.add('x')` is `'1x'`. Standalone calls such as `min(a, b)` reach these services through the
/// dispatcher's receiver rule. Operations on two integers stay integral; mixed operands
/// produce reals.
///
/// Arbitrary precision `EBigInteger` and `EBigDecimal` numbers, which model attributes can
/// hold, are computed with as the operators compute with them: exactly with integers and
/// decimal numbers, where an integer result is an `Int` within the range of `Int` and an
/// `EBigInteger` beyond it, and `min` and `max` choose by exact values. An integer rounds to
/// itself, and a real number rounds to its exact integer. A result that is beyond the range
/// of `Int`, such as the absolute value of the smallest `Int` or the floor of `1e300`, is
/// exact as well, and rounding an infinity or a NaN is an invalid operation.
public struct AQLNumberServices: AQLServiceProvider {
    /// Creates the provider.
    public init() {}

    /// The receiver or the argument of `min` or `max`, whichever the service chooses.
    ///
    /// Two integers give the integer chosen, and an integer and a real number give the real
    /// number chosen, as a `Double`; if either of them is not a number value (NaN), `max`
    /// chooses the receiver and `min` the argument. An arbitrary precision number is chosen
    /// exactly, as the OCL `max` and `min` operations choose it, which choose the receiver if
    /// either number is a NaN.
    ///
    /// - Parameters:
    ///   - call: The call of `min` or `max`.
    ///   - wantsMax: Whether the larger number is chosen.
    /// - Returns: The number chosen.
    /// - Throws: ``AQLExecutionError/typeError(_:)`` if the receiver and the argument are not
    ///   numbers that compare.
    private static func pick(_ call: AQLServiceCall, wantsMax: Bool) throws -> (any EcoreValue)? {
        guard let other = call.argument(0), AQLValues.isNumber(other) else {
            throw AQLExecutionError.typeError("\(call.name) requires numeric arguments")
        }
        guard let ordering = AQLValues.compare(call.receiver, other) else {
            if let receiver = call.receiver, let chosen = try AQLNumbers.extreme(receiver, other, wantsMax: wantsMax) {
                return chosen
            }
            throw AQLExecutionError.typeError("\(call.name) requires numeric arguments")
        }
        let chooseFirst = wantsMax ? ordering != .orderedAscending : ordering != .orderedDescending
        if AQLValues.integer(call.receiver) != nil && AQLValues.integer(other) != nil {
            return chooseFirst ? call.receiver : other
        }
        if let receiver = call.receiver, let chosen = try AQLNumbers.extreme(receiver, other, wantsMax: wantsMax) {
            return chosen
        }
        return chooseFirst ? AQLValues.numericValue(call.receiver) : AQLValues.numericValue(other)
    }

    /// The quotient or the remainder of two integers, as `div` or `mod` gives it.
    ///
    /// Two integers that ``AQLValues/integer(_:)`` converts give an `Int`, or the exact result
    /// if it is beyond the range of `Int`; an arbitrary precision integer gives the exact
    /// result.
    ///
    /// - Parameters:
    ///   - call: The call of `div` or `mod`.
    ///   - operation: The operation, ``AQLNumbers/Operation/division`` or
    ///     ``AQLNumbers/Operation/remainder``.
    ///   - compute: The operation on two `Int` values, reporting whether it overflowed.
    /// - Returns: The result.
    /// - Throws: ``AQLExecutionError/invalidOperation(_:)`` if either operand is not an
    ///   integer or the divisor is zero.
    private static func integerOperation(
        _ call: AQLServiceCall, _ operation: AQLNumbers.Operation,
        _ compute: @Sendable (Int, Int) -> (partialValue: Int, overflow: Bool)
    ) throws -> (any EcoreValue)? {
        let invalid = AQLExecutionError.invalidOperation("\(call.name) requires non-zero integer operands")
        if let left = AQLValues.integer(call.receiver), let right = AQLValues.integer(call.argument(0)) {
            guard right != 0 else { throw invalid }
            let (result, overflow) = compute(left, right)
            return overflow ? try AQLNumbers.overflowed(operation, left, right) : result
        }
        guard let left = call.receiver, let right = call.argument(0),
            AQLNumbers.involveArbitraryPrecisionIntegers(left, right),
            let result = try AQLNumbers.exactly(operation, left, right, zeroDivisor: invalid)
        else {
            throw invalid
        }
        return result
    }

    /// The integer that a number rounds to, as `floor`, `ceil` and `round` give it.
    ///
    /// An integer is its own integer. A `Double` or a `Float` whose integer is within the range
    /// of `Int` rounds to that `Int`; any other number rounds exactly, as
    /// [`EcoreNumber.normalisedInteger(rounding:_:)`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorenumber/normalisedinteger(rounding:_:))
    /// rounds it, to an `Int` within the range of `Int` and an `EBigInteger` beyond it.
    ///
    /// - Parameters:
    ///   - call: The call of `floor`, `ceil` or `round`.
    ///   - rule: The way of rounding a `Double`.
    ///   - exactRule: The same way of rounding, for a number of any type.
    /// - Returns: The integer.
    /// - Throws: ``AQLExecutionError/invalidOperation(_:)`` if the receiver is an infinity or
    ///   not a number value (NaN).
    @inline(__always)
    private static func integral(
        _ call: AQLServiceCall, _ rule: FloatingPointRoundingRule, _ exactRule: EcoreNumberRoundingRule
    ) throws -> (any EcoreValue)? {
        if let value = AQLValues.integer(call.receiver) { return value }
        if let real = AQLValues.numericValue(call.receiver), let value = Int(exactly: real.rounded(rule)) {
            return value
        }
        guard let receiver = call.receiver else { return 0 }
        do {
            return try EcoreNumber.normalisedInteger(rounding: receiver, exactRule)
        } catch let error as EcoreNumberError {
            throw AQLExecutionError.invalidOperation("\(call.name): \(error)")
        }
    }

    /// The services offered.
    public var services: [AQLService] {
        [
            AQLService("abs", receiver: .number, traits: []) { call in
                if let value = AQLValues.integer(call.receiver) {
                    if value != .min { return abs(value) }
                } else if let real = AQLValues.numericValue(call.receiver) {
                    return abs(real)
                }
                if let receiver = call.receiver, let value = AQLNumbers.magnitude(receiver) { return value }
                return abs(AQLValues.numericValue(call.receiver) ?? 0)
            },
            AQLService("min", receiver: .number, arity: 1, traits: []) { try Self.pick($0, wantsMax: false) },
            AQLService("max", receiver: .number, arity: 1, traits: []) { try Self.pick($0, wantsMax: true) },
            AQLService("floor", receiver: .number, traits: []) { try Self.integral($0, .down, .down) },
            AQLService("ceil", receiver: .number, traits: []) { try Self.integral($0, .up, .up) },
            AQLService("round", receiver: .number, traits: []) {
                try Self.integral($0, .toNearestOrAwayFromZero, .toNearestOrAwayFromZero)
            },
            AQLService("div", receiver: .number, arity: 1, traits: []) {
                try Self.integerOperation($0, .division) { $0.dividedReportingOverflow(by: $1) }
            },
            AQLService("mod", receiver: .number, arity: 1, traits: []) {
                try Self.integerOperation($0, .remainder) { $0.remainderReportingOverflow(dividingBy: $1) }
            },
            AQLService("add", receiver: .number, arity: 1, traits: []) { call in
                try AQLBinaryExpression.addition(call.receiver, call.argument(0), in: call.context)
            },
        ]
    }
}
