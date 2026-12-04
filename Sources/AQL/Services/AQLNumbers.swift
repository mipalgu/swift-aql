//
//  AQLNumbers.swift
//  AQL
//
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import EMFBase
import Foundation
import OCL

/// Computation with the numbers that the `Int` and `Double` operations of AQL leave aside.
///
/// The operators and services of AQL compute with `Int` and `Double` values directly. A number
/// of another kind, such as an [`EBigInteger`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ebiginteger/)
/// or an [`EBigDecimal`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ebigdecimal/)
/// that a model attribute holds, and an `Int` operation whose result is beyond the range of
/// `Int`, are computed here instead, by the OCL operations of swift-ecore and by
/// [`EcoreNumber`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorenumber/).
///
/// Integers and decimal numbers compute exactly; an exact result that an `EBigDecimal` cannot
/// hold, such as one third, is an error. Beside a `Double` or a `Float`, an `EBigInteger`
/// computes as a floating point number, and an `EBigDecimal` as a decimal number, unless the
/// floating point number or the result is an infinity, not a number value (NaN) or beyond the
/// range of decimal numbers, which gives the `Double` that IEEE floating point arithmetic
/// gives. Numbers compare by their exact values, and a NaN has no order.
///
/// An integer result is normalised as `EcoreNumber` describes: it is an `Int` within the range
/// of `Int` and an `EBigInteger` beyond it, so that it prints, compares, indexes and tests its
/// type as an `Int` with the same value does. No operation traps; an operation that is not
/// defined for its operands either yields `nil`, so that the caller reports the error that it
/// reports for any other operands, or throws an ``AQLExecutionError``.
enum AQLNumbers {
    /// An arithmetic operation of two numbers.
    enum Operation: Sendable {
        /// Addition, as `+` computes it.
        case addition
        /// Subtraction, as `-` computes it.
        case subtraction
        /// Multiplication, as `*` computes it.
        case multiplication
        /// Division, as `/` computes it: integers divide as integers, truncating towards zero.
        case division
        /// The remainder of an integer division, with the sign of the dividend, as `mod`
        /// computes it.
        case remainder

        /// The OCL operation that computes this operation.
        ///
        /// - Parameters:
        ///   - left: The left operand.
        ///   - right: The right operand.
        /// - Returns: The result of the OCL operation, which may not be normalised.
        /// - Throws: `OCLError` if the OCL operation is not defined for the operands.
        func apply(_ left: any EcoreValue, _ right: any EcoreValue) throws -> any EcoreValue {
            switch self {
            case .addition: return try OCL.add(left, right)
            case .subtraction: return try OCL.subtract(left, right)
            case .multiplication: return try OCL.multiply(left, right)
            case .division: return try OCL.divide(left, right)
            case .remainder: return try OCL.modulo(left, right)
            }
        }
    }

    // MARK: Classification

    /// Whether two values are numbers, at least one of which is an arbitrary precision number.
    ///
    /// - Parameters:
    ///   - left: The left value.
    ///   - right: The right value.
    /// - Returns: `true` if both values are numbers and at least one of them is an
    ///   `EBigInteger` or an `EBigDecimal`.
    static func involveArbitraryPrecision(_ left: any EcoreValue, _ right: any EcoreValue) -> Bool {
        (EcoreNumber.isArbitraryPrecision(left) || EcoreNumber.isArbitraryPrecision(right))
            && EcoreNumber.kind(of: left) != nil && EcoreNumber.kind(of: right) != nil
    }

    /// Whether two values are integers, at least one of which is an arbitrary precision integer.
    ///
    /// - Parameters:
    ///   - left: The left value.
    ///   - right: The right value.
    /// - Returns: `true` if both values are integers of any integer type and at least one of
    ///   them is an `EBigInteger`.
    static func involveArbitraryPrecisionIntegers(_ left: any EcoreValue, _ right: any EcoreValue) -> Bool {
        (EcoreNumber.isArbitraryPrecision(left) || EcoreNumber.isArbitraryPrecision(right))
            && EcoreNumber.kind(of: left) == .integer && EcoreNumber.kind(of: right) == .integer
    }

    // MARK: Arithmetic

    /// The result of an operation on two numbers, at least one of which is an arbitrary
    /// precision number, as the type describes it.
    ///
    /// - Parameters:
    ///   - operation: The operation.
    ///   - left: The left operand.
    ///   - right: The right operand.
    ///   - zeroDivisor: The error that a division or remainder by zero throws.
    /// - Returns: The normalised result, or `nil` if neither operand is an arbitrary precision
    ///   number, either operand is not a number, or the operation is not defined for the
    ///   operands, as the remainder of a real number is not.
    /// - Throws: `zeroDivisor` if the operation divides by zero, or
    ///   ``AQLExecutionError/invalidOperation(_:)`` if the exact result of integers and decimal
    ///   numbers is not a number that an `EBigDecimal` holds, as one third is not.
    static func exactly(
        _ operation: Operation, _ left: any EcoreValue, _ right: any EcoreValue,
        zeroDivisor: @autoclosure () -> AQLExecutionError
    ) throws -> (any EcoreValue)? {
        guard involveArbitraryPrecision(left, right) else { return nil }
        if operation == .remainder, !involveArbitraryPrecisionIntegers(left, right) { return nil }
        return try compute(operation, left, right, zeroDivisor: zeroDivisor())
    }

    /// The exact result of an operation on two `Int` values whose result is beyond the range of
    /// `Int`.
    ///
    /// - Parameters:
    ///   - operation: The operation, which overflowed for the operands.
    ///   - left: The left operand.
    ///   - right: The right operand, which is not zero for a division or a remainder.
    /// - Returns: The normalised exact result.
    /// - Throws: ``AQLExecutionError/invalidOperation(_:)`` if the operation is not defined
    ///   for the operands.
    static func overflowed(_ operation: Operation, _ left: Int, _ right: Int) throws -> any EcoreValue {
        try compute(
            operation, left, right, zeroDivisor: .invalidOperation("\(operation) of \(left) and \(right) is undefined"))
    }

    /// The exact quotient of two integers, at least one of which is an arbitrary precision
    /// integer, truncated towards zero as `div` computes it.
    ///
    /// - Parameters:
    ///   - left: The dividend.
    ///   - right: The divisor.
    ///   - zeroDivisor: The error that a division by zero throws.
    /// - Returns: The normalised quotient, or `nil` if the operands are not such integers.
    /// - Throws: `zeroDivisor` if the divisor is zero.
    static func integerQuotient(
        _ left: any EcoreValue, _ right: any EcoreValue, zeroDivisor: @autoclosure () -> AQLExecutionError
    ) throws -> (any EcoreValue)? {
        guard involveArbitraryPrecisionIntegers(left, right) else { return nil }
        return try compute(.division, left, right, zeroDivisor: zeroDivisor())
    }

    /// The exact negation of a number that an `Int` or a `Double` negation does not compute.
    ///
    /// - Parameter value: The number: the smallest `Int`, or an arbitrary precision number.
    /// - Returns: The normalised negation, or `nil` if the value is neither.
    static func negation(_ value: any EcoreValue) -> (any EcoreValue)? {
        guard value is Int || EcoreNumber.isArbitraryPrecision(value) else { return nil }
        return (try? OCL.negate(value)).map(EcoreNumber.normalised)
    }

    /// The exact absolute value of a number that the absolute value of an `Int` or a `Double`
    /// does not compute.
    ///
    /// - Parameter value: The number: the smallest integer of a fixed-width type, or an
    ///   arbitrary precision number.
    /// - Returns: The normalised absolute value, or `nil` if the value is not an integer or an
    ///   arbitrary precision number.
    static func magnitude(_ value: any EcoreValue) -> (any EcoreValue)? {
        guard EcoreNumber.kind(of: value) == .integer || EcoreNumber.isArbitraryPrecision(value) else { return nil }
        return (try? OCL.abs(value)).map(EcoreNumber.normalised)
    }

    /// The sum of numbers, as the type describes it.
    ///
    /// The numbers are added from the first to the last, starting from the integer zero, so
    /// that the sum of integers is an integer and a sum that involves a real number is a real
    /// number of the kind that addition gives.
    ///
    /// - Parameter values: The numbers.
    /// - Returns: The normalised sum.
    /// - Throws: ``AQLExecutionError/invalidOperation(_:)`` if a partial sum of integers and
    ///   decimal numbers is not a number that an `EBigDecimal` holds.
    static func sum(_ values: [any EcoreValue]) throws -> any EcoreValue {
        var total: any EcoreValue = 0
        do {
            for value in values { total = try OCL.add(total, value) }
        } catch let error as OCLError {
            throw AQLExecutionError.invalidOperation(message(of: error))
        }
        return EcoreNumber.normalised(total)
    }

    // MARK: Ordering

    /// The exact order of two numbers, at least one of which is an arbitrary precision number.
    ///
    /// - Parameters:
    ///   - left: The left value.
    ///   - right: The right value.
    /// - Returns: The order that `EcoreNumber` gives the values, or `nil` if neither value is
    ///   an arbitrary precision number, either value is not a number, or a value is not a
    ///   number value (NaN).
    static func order(_ left: (any EcoreValue)?, _ right: (any EcoreValue)?) -> ComparisonResult? {
        guard let left, let right, EcoreNumber.isArbitraryPrecision(left) || EcoreNumber.isArbitraryPrecision(right)
        else { return nil }
        return EcoreNumber.compare(left, right)
    }

    /// Whether two numbers, at least one of which is an arbitrary precision number, are in an
    /// order that a comparison accepts.
    ///
    /// The numbers compare exactly, as ``order(_:_:)`` orders them. A comparison with a value
    /// that is not a number value (NaN) is `false`, as IEEE floating point comparisons are.
    ///
    /// - Parameters:
    ///   - left: The left value.
    ///   - right: The right value.
    ///   - accepts: Whether the comparison accepts an order of the values.
    /// - Returns: The outcome of the comparison, or `nil` if neither value is an arbitrary
    ///   precision number or either value is not a number.
    static func satisfies(
        _ left: any EcoreValue, _ right: any EcoreValue, _ accepts: (ComparisonResult) -> Bool
    ) -> Bool? {
        guard involveArbitraryPrecision(left, right) else { return nil }
        return EcoreNumber.compare(left, right).map(accepts) ?? false
    }

    /// The larger or the smaller of two numbers, at least one of which is an arbitrary
    /// precision number.
    ///
    /// The numbers are chosen by their exact values. Two integers give the integer chosen; an
    /// integer and a real number give what the OCL `max` or `min` operation gives: the number
    /// chosen, converted to the type that the types of the numbers give if that type holds it
    /// exactly, and the first number if either number is not a number value (NaN).
    ///
    /// - Parameters:
    ///   - left: The first number.
    ///   - right: The second number.
    ///   - wantsMax: Whether the larger number is chosen.
    /// - Returns: The normalised number chosen, or `nil` if neither number is an arbitrary
    ///   precision number or either value is not a number.
    /// - Throws: ``AQLExecutionError/typeError(_:)`` if the numbers cannot be compared.
    static func extreme(_ left: any EcoreValue, _ right: any EcoreValue, wantsMax: Bool) throws -> (any EcoreValue)? {
        guard involveArbitraryPrecision(left, right) else { return nil }
        return try extreme(of: [left, right], wantsMax: wantsMax)
    }

    /// The largest or the smallest of numbers, at least one of which is an arbitrary precision
    /// number.
    ///
    /// Integers give the integer chosen, by exact values; integers and real numbers give what
    /// the OCL `max` or `min` operation gives for the number chosen so far and the next number,
    /// taking the numbers from the first to the last, as ``extreme(_:_:wantsMax:)`` describes.
    ///
    /// - Parameters:
    ///   - values: The numbers, of which there is at least one.
    ///   - wantsMax: Whether the largest number is chosen.
    /// - Returns: The normalised number chosen.
    /// - Throws: ``AQLExecutionError/typeError(_:)`` if the numbers cannot be compared.
    static func extreme(of values: [any EcoreValue], wantsMax: Bool) throws -> any EcoreValue {
        guard var result = values.first else { return 0 }
        do {
            for value in values.dropFirst() {
                if EcoreNumber.kind(of: result) == .integer, EcoreNumber.kind(of: value) == .integer {
                    guard let order = EcoreNumber.compare(value, result) else {
                        throw OCLError.invalidArguments("Cannot compare \(result) and \(value)")
                    }
                    if order == (wantsMax ? .orderedDescending : .orderedAscending) { result = value }
                } else {
                    result = try wantsMax ? OCL.max(result, value) : OCL.min(result, value)
                }
            }
        } catch let error as OCLError {
            throw AQLExecutionError.typeError(message(of: error))
        }
        return EcoreNumber.normalised(result)
    }

    // MARK: Support

    /// The result of the OCL operation on two numbers, as the type describes it.
    ///
    /// - Parameters:
    ///   - operation: The operation.
    ///   - left: The left operand.
    ///   - right: The right operand.
    ///   - zeroDivisor: The error that a division or remainder by zero throws.
    /// - Returns: The normalised result.
    /// - Throws: `zeroDivisor` if the operation divides by zero, or
    ///   ``AQLExecutionError/invalidOperation(_:)`` if the OCL operation has no result for the
    ///   operands.
    private static func compute(
        _ operation: Operation, _ left: any EcoreValue, _ right: any EcoreValue,
        zeroDivisor: @autoclosure () -> AQLExecutionError
    ) throws -> any EcoreValue {
        do {
            return EcoreNumber.normalised(try operation.apply(left, right))
        } catch OCLError.divisionByZero {
            throw zeroDivisor()
        } catch let error as OCLError {
            throw AQLExecutionError.invalidOperation(message(of: error))
        }
    }

    /// The message of an OCL error, without the prefix that its description adds.
    ///
    /// - Parameter error: The error.
    /// - Returns: The message that the error carries, or its description if it carries none.
    private static func message(of error: OCLError) -> String {
        switch error {
        case .invalidArguments(let message), .invalidOperation(let message), .typeError(let message):
            return message
        default:
            return error.description
        }
    }
}
