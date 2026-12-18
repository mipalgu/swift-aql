//
//  AQLValues.swift
//  AQL
//
//  Created by Rene Hexel on 1/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Foundation

/// Value helpers shared by the standard library and by client-written services.
///
/// The helpers implement the AQL value model on top of [`EcoreValue`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorevalue/):
/// collections are `EcoreValueArray` (or any array of values, which counts as
/// a sequence) and carry their [`EcoreCollectionKind`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorecollectionkind/), objects are compared
/// by identity, and numbers compare by value across integer and real
/// representations.
///
/// Numbers include the arbitrary precision [`EBigInteger`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ebiginteger/)
/// and [`EBigDecimal`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ebigdecimal/)
/// values that model attributes can hold. They equal and order exactly with any other
/// number, as [`EcoreNumber`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorenumber/)
/// orders them.
public enum AQLValues {

    // MARK: Collections

    /// The elements of a collection value.
    ///
    /// - Parameter value: The value to inspect.
    /// - Returns: The elements, or nil if the value is not a collection.
    public static func elements(of value: (any EcoreValue)?) -> [any EcoreValue]? {
        if let array = value as? EcoreValueArray { return array.values }
        if value is String { return nil }
        if let array = value as? [any EcoreValue] { return array }
        return nil
    }

    /// Coerces a value to a list of elements as `->` does.
    ///
    /// - Parameter value: The value to coerce.
    /// - Returns: The elements of a collection, an empty list for null, or a singleton.
    public static func coerceToCollection(_ value: (any EcoreValue)?) -> [any EcoreValue] {
        guard let value else { return [] }
        return elements(of: value) ?? [value]
    }

    /// Wraps elements as a sequence.
    ///
    /// - Parameter elements: The elements.
    /// - Returns: The collection value, a [`EcoreCollectionKind.sequence`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorecollectionkind/sequence/).
    public static func collection(_ elements: [any EcoreValue]) -> EcoreValueArray {
        EcoreValueArray(elements)
    }

    /// Wraps elements as a collection value of the given kind.
    ///
    /// For a unique kind (an ordered set or a set), an element equal to an earlier one
    /// (by ``areEqual(_:_:)``) is left out, so that the first occurrence keeps its position.
    ///
    /// - Parameters:
    ///   - elements: The elements.
    ///   - kind: The kind of collection to create.
    /// - Returns: The collection value.
    public static func collection(_ elements: [any EcoreValue], kind: EcoreCollectionKind) -> EcoreValueArray {
        EcoreValueArray(kind.isUnique ? distinct(elements) : elements, kind: kind)
    }

    /// The collection kind of a value.
    ///
    /// A native array of values counts as a sequence.
    ///
    /// - Parameter value: The value to inspect.
    /// - Returns: The kind, or nil if the value is not a collection.
    public static func kind(of value: (any EcoreValue)?) -> EcoreCollectionKind? {
        if let array = value as? EcoreValueArray { return array.kind }
        return elements(of: value) == nil ? nil : .sequence
    }

    /// Removes duplicates (by ``areEqual(_:_:)``), keeping the first occurrence.
    ///
    /// - Parameter elements: The elements.
    /// - Returns: The distinct elements in their original order.
    public static func distinct(_ elements: [any EcoreValue]) -> [any EcoreValue] {
        var meter = AQLWorkMeter.unlimited
        return distinct(elements, meter: &meter)
    }

    /// Removes duplicates (by ``areEqual(_:_:)``), keeping the first occurrence, counting the
    /// comparisons made.
    ///
    /// - Parameters:
    ///   - elements: The elements.
    ///   - meter: The meter that counts the comparisons; once it is exhausted, elements
    ///     compare unequal.
    /// - Returns: The distinct elements in their original order.
    static func distinct(_ elements: [any EcoreValue], meter: inout AQLWorkMeter) -> [any EcoreValue] {
        var result: [any EcoreValue] = []
        var buckets: [AnyHashable: [Int]] = [:]
        var unkeyed: [Int] = []
        for element in elements {
            let key = hashKey(element)
            let candidates = key.map { buckets[$0] ?? [] } ?? unkeyed
            if candidates.contains(where: { areEqual(result[$0], element, meter: &meter) }) { continue }
            if let key {
                buckets[key, default: []].append(result.count)
            } else {
                unkeyed.append(result.count)
            }
            result.append(element)
        }
        return result
    }

    private static func hashKey(_ value: any EcoreValue) -> AnyHashable? {
        if let object = value as? any EObject { return AnyHashable(object.id) }
        if let double = numericValue(value) { return AnyHashable(double) }
        if let string = value as? String { return AnyHashable(string) }
        if let bool = value as? Bool { return AnyHashable(bool) }
        if EcoreNumber.isArbitraryPrecision(value) { return EcoreNumber.double(value).map { AnyHashable($0) } }
        return nil
    }

    // MARK: Equality

    /// Compares two values the way AQL's `=` does.
    ///
    /// Objects are equal when their identifiers match, numbers are equal when
    /// their numeric values match, collections are equal when their elements
    /// are pairwise equal, and other values are equal when they have the same
    /// type and compare equal.
    ///
    /// Two integers that ``integer(_:)`` converts are equal when their `Int` values are, and
    /// two numbers that ``numericValue(_:)`` converts when their `Double` values are, so that
    /// an `Int` equals a `Double` when the `Double` nearest to the `Int` does. An arbitrary
    /// precision `EBigInteger` or `EBigDecimal` equals another number when their exact values
    /// are the same, as ``compare(_:_:)`` finds them: the `EBigDecimal` 0.1 does not equal the
    /// `Double` 0.1, whose exact value is slightly larger. A value that is not a number value
    /// (NaN) equals no number.
    ///
    /// - Parameters:
    ///   - lhs: The left value.
    ///   - rhs: The right value.
    /// - Returns: `true` if the values are equal.
    public static func areEqual(_ lhs: (any EcoreValue)?, _ rhs: (any EcoreValue)?) -> Bool {
        var meter = AQLWorkMeter.unlimited
        return areEqual(lhs, rhs, meter: &meter)
    }

    /// Compares two values the way AQL's `=` does, counting the comparisons made.
    ///
    /// Every pair of values compared, including the elements of collections, counts one step.
    ///
    /// - Parameters:
    ///   - lhs: The left value.
    ///   - rhs: The right value.
    ///   - meter: The meter that counts the comparisons; once it is exhausted, the values
    ///     compare unequal.
    /// - Returns: `true` if the values are equal and the meter was not exhausted.
    static func areEqual(_ lhs: (any EcoreValue)?, _ rhs: (any EcoreValue)?, meter: inout AQLWorkMeter) -> Bool {
        guard meter.step() else { return false }
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        let leftObject = lhs as? any EObject
        let rightObject = rhs as? any EObject
        if leftObject != nil || rightObject != nil {
            guard let leftObject, let rightObject else { return false }
            return leftObject.id == rightObject.id
        }
        if let left = elements(of: lhs), let right = elements(of: rhs) {
            return left.count == right.count && zip(left, right).allSatisfy { areEqual($0, $1, meter: &meter) }
        }
        if let left = integer(lhs), let right = integer(rhs) { return left == right }
        if let left = numericValue(lhs), let right = numericValue(rhs) { return left == right }
        return sameTypeEqual(lhs, rhs) ?? (AQLNumbers.order(lhs, rhs) == .orderedSame)
    }

    /// Compares two values of the same type.
    ///
    /// - Parameters:
    ///   - lhs: The left value.
    ///   - rhs: The right value.
    /// - Returns: Whether the values are equal, or nil if the right value has another type.
    private static func sameTypeEqual<T: EcoreValue>(_ lhs: T, _ rhs: any EcoreValue) -> Bool? {
        guard let rhs = rhs as? T else { return nil }
        return lhs == rhs
    }

    // MARK: Numbers

    /// Whether the value is an integer or real number.
    ///
    /// Integers and reals of every fixed-width type that ``integer(_:)`` and
    /// ``numericValue(_:)`` accept are numbers, and so are arbitrary precision
    /// `EBigInteger` and `EBigDecimal` values.
    ///
    /// - Parameter value: The value to inspect.
    /// - Returns: `true` if the value is a number.
    public static func isNumber(_ value: (any EcoreValue)?) -> Bool {
        if numericValue(value) != nil { return true }
        guard let value else { return false }
        return EcoreNumber.isArbitraryPrecision(value)
    }

    /// The value as an `Int`, if it is an integral number type.
    ///
    /// An `Int`, `Int16` or `Int8` is converted, and so is an `Int64` within the range of
    /// `Int`. An integer beyond the range of `Int`, such as an `Int64` where `Int` has 32 bits,
    /// is not, and neither is an arbitrary precision `EBigInteger`, although ``isNumber(_:)``
    /// counts it as a number; [`EcoreNumber.int(_:)`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorenumber/int(_:))
    /// converts an integer if it is within the range of `Int`.
    ///
    /// - Parameter value: The value to convert.
    /// - Returns: The integer, or nil for non-integers and for integers that are not converted.
    public static func integer(_ value: (any EcoreValue)?) -> Int? {
        switch value {
        case let value as Int: return value
        case let value as Int64: return Int(exactly: value)
        case let value as Int16: return Int(value)
        case let value as Int8: return Int(value)
        default: return nil
        }
    }

    /// The value as a `Double`, if it is a numeric type.
    ///
    /// An integer of a type that ``integer(_:)`` converts, a `Double` and a `Float` are
    /// converted. Where `Int` has 32 bits, an `Int64` beyond the range of `Int` converts to
    /// the `Double` nearest to it. An arbitrary precision `EBigInteger` or `EBigDecimal` is
    /// not, although ``isNumber(_:)`` counts it as a number; [`EcoreNumber.double(_:)`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorenumber/double(_:))
    /// gives the `Double` nearest to it, and ``compare(_:_:)`` and ``areEqual(_:_:)`` compare
    /// it exactly.
    ///
    /// - Parameter value: The value to convert.
    /// - Returns: The real, or nil for non-numbers and for arbitrary precision numbers.
    public static func numericValue(_ value: (any EcoreValue)?) -> Double? {
        if let int = integer(value) { return Double(int) }
        switch value {
        case let value as Double: return value
        case let value as Float: return Double(value)
        #if _pointerBitWidth(_32)
            case let value as Int64: return Double(value)
        #endif
        default: return nil
        }
    }

    // MARK: Ordering

    /// Orders two values of the same comparable kind (numbers, strings, booleans).
    ///
    /// Two integers that ``integer(_:)`` converts order as their `Int` values do, and two
    /// numbers that ``numericValue(_:)`` converts as their `Double` values do, so that an
    /// `Int` orders with a `Double` as the `Double` nearest to the `Int` does; a value that is
    /// not a number value (NaN) gives `ComparisonResult.orderedDescending` beside such a
    /// number. An arbitrary precision `EBigInteger` or `EBigDecimal` orders exactly with any
    /// other number, as
    /// [`EcoreNumber.compare(_:_:)`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorenumber/compare(_:_:))
    /// orders them, and has no order beside a NaN.
    ///
    /// - Parameters:
    ///   - lhs: The left value.
    ///   - rhs: The right value.
    /// - Returns: The ordering, or nil if the values cannot be ordered.
    public static func compare(_ lhs: (any EcoreValue)?, _ rhs: (any EcoreValue)?) -> ComparisonResult? {
        if let left = integer(lhs), let right = integer(rhs) {
            return left < right ? .orderedAscending : (left == right ? .orderedSame : .orderedDescending)
        }
        if let left = numericValue(lhs), let right = numericValue(rhs) {
            return left < right ? .orderedAscending : (left == right ? .orderedSame : .orderedDescending)
        }
        if let left = lhs as? String, let right = rhs as? String {
            return left < right ? .orderedAscending : (left == right ? .orderedSame : .orderedDescending)
        }
        if let left = lhs as? Bool, let right = rhs as? Bool {
            return left == right ? .orderedSame : (!left ? .orderedAscending : .orderedDescending)
        }
        return AQLNumbers.order(lhs, rhs)
    }

    // MARK: Formatting

    /// Formats a value as text, as `toString()` does in the ``AQLTextForm/bracketed`` form.
    ///
    /// Null is `null`, collections are `[a, b]`, objects are `ClassName@identifier`. The
    /// ``AQLTextForm/joined`` form, the default, uses the same text for strings, numbers,
    /// booleans and objects, but joins the text of the elements of a collection without
    /// separators and gives null no text.
    ///
    /// - Parameter value: The value to format.
    /// - Returns: The textual form.
    public static func description(of value: (any EcoreValue)?) -> String {
        guard let value else { return AQLSyntax.nullText }
        if let string = value as? String { return string }
        if let items = elements(of: value) {
            return "[" + items.map { description(of: $0) }.joined(separator: ", ") + "]"
        }
        if let object = value as? any EObject {
            return "\(object.eClass.name)@\(object.id.uuidString)"
        }
        if let type = value as? AQLTypeDescriptor { return type.qualifiedName }
        return String(describing: value)
    }
}
