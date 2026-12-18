//
//  AQLEvaluationLimits.swift
//  AQL
//
//  Created by Rene Hexel on 17/12/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import EMFBase
import Foundation

/// Limits on the work that the evaluation of expressions in a context may do, and on how
/// deeply the values it produces may nest.
///
/// An ``AQLExecutionContext`` with limits charges the work of every evaluation to
/// ``AQLExecutionContext/workUsed`` and stops an evaluation that would exceed
/// ``maximumWork`` with ``AQLExecutionError/workLimitExceeded(maximumWork:)``. The work is:
///
/// - one unit for every expression node evaluated, counted again each time the body of an
///   iterator is evaluated for an element;
/// - the size of every value that an operator or a service returns: the UTF-8 bytes of a
///   string, the elements of a collection together with those of the collections nested in
///   it, the bytes of an arbitrary precision integer, and one for any other value;
/// - one unit for every element that a navigation returns;
/// - one unit for every pair of values compared by an operation that compares values with
///   each other, such as `includes`, `-`, `isUnique`, `closure` or `sortedBy`;
/// - the UTF-8 lengths of a text and of what is looked for, before a search such as `index`
///   or `contains` runs.
///
/// Operations whose result can be large check the work that remains before or while they
/// produce it. Every other operation is charged after it produces its result, which is at
/// most a fixed multiple of the size of its inputs, so while it runs it holds
/// O(``maximumWork`` + the size of its inputs) elements and bytes. With a limit of N, an
/// evaluation therefore allocates O(N) elements and bytes beyond the values it is given and the
/// values it reads from the models. The cost of running the regular expressions of `matches`,
/// `replace` and `replaceAll` is not covered (see ``AQLServiceTraits/usesRegularExpressions``).
/// An evaluation that produces a value nested more deeply than ``maximumValueDepth`` stops
/// with ``AQLExecutionError/valueDepthLimitExceeded(maximumValueDepth:)``.
/// <doc:EvaluationLimits> describes the limits, what ends every iteration, and the traits of
/// every service.
public struct AQLEvaluationLimits: Sendable, Hashable {
    /// The largest amount of work that evaluations in the context may do together.
    ///
    /// A value below one allows no work at all: the first evaluation stops with
    /// ``AQLExecutionError/workLimitExceeded(maximumWork:)``, which reports the value as given.
    /// Without limits a context measures no work; a limit of `Int.max` measures the work of
    /// evaluations without stopping them in practice.
    public let maximumWork: Int

    /// The deepest nesting of collections in a value that an operator or a service produces.
    ///
    /// A value that is not a collection has depth 0, and a collection has depth one more than
    /// the deepest of its elements, so a collection of strings has depth 1 and
    /// `Sequence{Sequence{1}}` depth 2. An evaluation that produces a deeper value stops with
    /// ``AQLExecutionError/valueDepthLimitExceeded(maximumValueDepth:)``. A value below one
    /// allows no collection at all. Values bound to variables by the caller and values read
    /// from the models are not checked.
    public let maximumValueDepth: Int

    /// The default of ``maximumValueDepth``.
    ///
    /// Comparing, describing, flattening and releasing a value recurse once for each level of
    /// nesting. At this depth, the deepest of them uses less than a tenth of the stack of a
    /// thread with a 512 KiB stack in a build without optimisation.
    public static let defaultMaximumValueDepth = 20

    /// Creates limits.
    ///
    /// Every value is accepted, so that a limit computed by the caller, such as the work that
    /// remains of a larger budget, needs no check.
    ///
    /// - Parameters:
    ///   - maximumWork: The largest amount of work; a value below one allows none.
    ///   - maximumValueDepth: The deepest nesting of collections in a produced value; a value
    ///     below one allows no collection (default: ``defaultMaximumValueDepth``).
    public init(maximumWork: Int, maximumValueDepth: Int = defaultMaximumValueDepth) {
        self.maximumWork = maximumWork
        self.maximumValueDepth = maximumValueDepth
    }
}

/// What a service or an operator of the standard library can do beyond computing a value
/// from the values it is given.
public struct AQLServiceTraits: OptionSet, Sendable, Hashable {
    /// The bits of the traits.
    public let rawValue: Int

    /// Creates traits from their bits.
    ///
    /// - Parameter rawValue: The bits.
    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The result can be larger than a fixed multiple of the size of the receiver and the
    /// arguments.
    public static let enlargesResult = AQLServiceTraits(rawValue: 1 << 0)

    /// The service runs a regular expression given by the caller.
    public static let usesRegularExpressions = AQLServiceTraits(rawValue: 1 << 1)

    /// The service reads beyond the values it is given.
    public static let reflects = AQLServiceTraits(rawValue: 1 << 2)

    /// The service evaluates an iterator expression for elements of its receiver.
    public static let iterates = AQLServiceTraits(rawValue: 1 << 3)

    /// The service was registered without traits, so nothing is known about what it does.
    ///
    /// This is the default of every ``AQLService`` initialiser. A caller that restricts what
    /// untrusted expressions may call treats a service with this trait as not allowed.
    public static let unclassified = AQLServiceTraits(rawValue: 1 << 4)
}

extension AQLStandardLibrary {
    /// The traits of every service of the standard library, by name.
    ///
    /// Every name under which a provider of ``providers`` offers a service is listed with the
    /// union of the ``AQLService/traits`` of all the services of that name (for example `size`
    /// for strings and for collections). A name with no traits only computes its result from
    /// its receiver and arguments, in time and space proportional to their sizes and the size
    /// of the result. <doc:EvaluationLimits> presents the same table.
    public static let serviceTraits: [String: AQLServiceTraits] = {
        var traits: [String: AQLServiceTraits] = [:]
        for provider in providers {
            for service in provider.services { traits[service.name, default: []].formUnion(service.traits) }
        }
        return traits
    }()

    /// The traits of every binary operator.
    ///
    /// Only `+` has a trait: joined to a string, the text of a collection holds the text of
    /// every element, which can be much longer than the collection.
    public static let binaryOperatorTraits: [AQLBinaryExpression.Operator: AQLServiceTraits] = {
        var traits = Dictionary(
            uniqueKeysWithValues: AQLBinaryExpression.Operator.allCases.map { ($0, AQLServiceTraits()) })
        traits[.add] = .enlargesResult
        return traits
    }()

    /// The traits of every unary operator, none of which has a trait.
    public static let unaryOperatorTraits: [AQLUnaryExpression.Operator: AQLServiceTraits] = Dictionary(
        uniqueKeysWithValues: AQLUnaryExpression.Operator.allCases.map { ($0, AQLServiceTraits()) })
}

/// Counts the steps of an operation against the work that remains.
struct AQLWorkMeter {
    /// The steps that may still be taken.
    private(set) var remaining: Int

    /// The steps taken.
    private(set) var used = 0

    /// Whether a step was refused because no work remained.
    private(set) var isExhausted = false

    /// Whether the meter counts its steps against ``remaining``.
    private let isLimited: Bool

    /// A meter that never runs out and counts no steps.
    static var unlimited: AQLWorkMeter { AQLWorkMeter(remaining: .max, isLimited: false) }

    /// Creates a meter.
    ///
    /// - Parameter remaining: The steps that may be taken.
    init(remaining: Int) {
        self.init(remaining: remaining, isLimited: true)
    }

    /// Creates a meter that counts its steps or not.
    ///
    /// - Parameters:
    ///   - remaining: The steps that may be taken.
    ///   - isLimited: Whether steps are counted against the steps that remain.
    private init(remaining: Int, isLimited: Bool) {
        self.remaining = remaining
        self.isLimited = isLimited
    }

    /// Takes one step if work remains.
    ///
    /// A meter without a limit takes every step without counting it.
    ///
    /// - Returns: Whether the step was taken.
    @inline(__always)
    mutating func step() -> Bool {
        guard isLimited else { return true }
        guard remaining > 0 else {
            isExhausted = true
            return false
        }
        remaining -= 1
        used += 1
        return true
    }
}

/// The sizes of values as the work of an evaluation measures them.
///
/// A string counts its UTF-8 bytes, a collection its elements together with the elements of
/// the collections nested in it, an arbitrary precision integer its bytes, and any other
/// value one. Every size is computed only as far as a given limit, so that measuring a value
/// takes no longer than the work it is measured against.
enum AQLValueSize {
    /// The size of a value, or a number above the limit if it is larger.
    ///
    /// - Parameters:
    ///   - value: The value to measure.
    ///   - limit: The largest size of interest.
    /// - Returns: The size, or `limit + 1` if the size exceeds the limit.
    static func size(of value: (any EcoreValue)?, limit: Int) -> Int {
        guard let value else { return 0 }
        if let string = value as? String { return clamped(string.utf8.count, limit) }
        guard let items = AQLValues.elements(of: value) else { return clamped(scalarSize(of: value), limit) }
        var total = 0
        var pending = [items]
        while let next = pending.popLast() {
            total = saturatingSum(total, next.count)
            if total > limit { return limit + 1 }
            for item in next {
                if let nested = AQLValues.elements(of: item) { pending.append(nested) }
            }
        }
        return total
    }

    /// The size and the nesting depth of a value, each measured only as far as a limit.
    ///
    /// The depth is that of ``AQLEvaluationLimits/maximumValueDepth``.
    ///
    /// - Parameters:
    ///   - value: The value to measure.
    ///   - limit: The largest size of interest.
    ///   - depthLimit: The largest depth of interest.
    /// - Returns: The size, or `limit + 1` if it exceeds the limit, and the depth, or one more
    ///   than ``depthCap(_:)`` of the depth limit if it exceeds that; the walk stops at whichever
    ///   limit it exceeds first.
    static func measure(of value: (any EcoreValue)?, limit: Int, depthLimit: Int) -> (size: Int, depth: Int) {
        guard let value else { return (0, 0) }
        guard let items = AQLValues.elements(of: value) else { return (size(of: value, limit: limit), 0) }
        let cap = depthCap(depthLimit)
        let depthBeyond = cap + 1
        guard cap >= 1 else { return (0, depthBeyond) }
        var total = 0
        var deepest = 1
        var pending = [(items: items, depth: 1)]
        while let (next, depth) = pending.popLast() {
            total = saturatingSum(total, next.count)
            if total > limit { return (limit + 1, deepest) }
            for item in next {
                guard let nested = AQLValues.elements(of: item) else { continue }
                guard depth < cap else { return (total, depthBeyond) }
                deepest = Swift.max(deepest, depth + 1)
                pending.append((nested, depth + 1))
            }
        }
        return (total, deepest)
    }

    /// The depth that a depth limit allows: none below zero, and room to count one level
    /// beyond it.
    ///
    /// - Parameter depthLimit: The depth limit.
    /// - Returns: The limit, at least zero and less than `Int.max`.
    static func depthCap(_ depthLimit: Int) -> Int {
        Swift.min(Swift.max(0, depthLimit), Int.max - 1)
    }

    /// The number of elements of a collection, or one for any other value (none for null).
    ///
    /// - Parameter value: The value.
    /// - Returns: The number of elements.
    static func count(of value: (any EcoreValue)?) -> Int {
        guard let value else { return 0 }
        return AQLValues.elements(of: value)?.count ?? 1
    }

    /// The size of a value that is neither a string nor a collection.
    private static func scalarSize(of value: any EcoreValue) -> Int {
        guard let integer = value as? EBigInteger else { return 1 }
        return integerSize(wordCount: integer.magnitude.words.count) { integer.bitWidth }
    }

    /// The bytes of an arbitrary precision integer.
    ///
    /// The bytes are those of the integer's bit width, at least one. An integer whose bit width
    /// is beyond the range of `Int` counts the bytes of its words instead, or `Int.max` if those
    /// are beyond that range as well.
    ///
    /// - Parameters:
    ///   - wordCount: The number of words of the integer's magnitude.
    ///   - bitWidth: The bit width of the integer, read only if it is within the range of `Int`.
    /// - Returns: The number of bytes.
    static func integerSize(wordCount: Int, bitWidth: () -> Int) -> Int {
        guard wordCount <= Int.max / UInt.bitWidth else {
            return saturatingProduct(wordCount, MemoryLayout<UInt>.size)
        }
        return Swift.max(1, (bitWidth() + 7) / 8)
    }

    /// The sum of two sizes, neither of them negative, or `Int.max` if the sum is beyond the
    /// range of `Int`.
    ///
    /// - Parameters:
    ///   - first: The first size.
    ///   - second: The second size.
    /// - Returns: The sum, at most `Int.max`.
    static func saturatingSum(_ first: Int, _ second: Int) -> Int {
        let (sum, overflow) = first.addingReportingOverflow(second)
        return overflow ? .max : sum
    }

    /// The product of two sizes, neither of them negative, or `Int.max` if the product is beyond
    /// the range of `Int`.
    ///
    /// - Parameters:
    ///   - first: The first size.
    ///   - second: The second size.
    /// - Returns: The product, at most `Int.max`.
    static func saturatingProduct(_ first: Int, _ second: Int) -> Int {
        let (product, overflow) = first.multipliedReportingOverflow(by: second)
        return overflow ? .max : product
    }

    /// The size, or `limit + 1` if it exceeds the limit.
    private static func clamped(_ size: Int, _ limit: Int) -> Int {
        size > limit ? limit + 1 : size
    }

    /// The number of UTF-8 bytes of the text of a value in a text form, or a number above the
    /// limit if the text is longer.
    ///
    /// - Parameters:
    ///   - value: The value.
    ///   - form: The text form.
    ///   - limit: The largest number of bytes of interest.
    /// - Returns: The number of bytes, or `limit + 1` if the text is longer than the limit.
    static func textSize(of value: (any EcoreValue)?, in form: AQLTextForm, limit: Int) -> Int {
        guard let value else { return clamped(form == .bracketed ? AQLSyntax.nullText.utf8.count : 0, limit) }
        let brackets = form == .bracketed ? bracketedOverhead : 0
        let separator = form == .bracketed ? bracketedSeparator : 0
        return walk(value, limit: limit) { leaf in
            if let string = leaf as? String { return string.utf8.count }
            return AQLValues.description(of: leaf).utf8.count
        } collection: { count in
            saturatingSum(brackets, saturatingProduct(separator, Swift.max(0, count - 1)))
        }
    }

    /// A number at least as large as the number of UTF-8 bytes of the text that string
    /// interpolation gives a value, or a number above the limit if that is larger.
    ///
    /// - Parameters:
    ///   - value: The value.
    ///   - limit: The largest number of bytes of interest.
    /// - Returns: The bound, or `limit + 1` if it exceeds the limit.
    static func interpolationBound(of value: any EcoreValue, limit: Int) -> Int {
        if let string = value as? String { return clamped(string.utf8.count, limit) }
        guard AQLValues.elements(of: value) != nil else { return clamped(String(describing: value).utf8.count, limit) }
        return walk(value, limit: limit) { leaf in
            if let string = leaf as? String {
                return saturatingSum(saturatingProduct(quotedStringFactor, string.utf8.count), quotes)
            }
            return String(reflecting: leaf).utf8.count
        } collection: { count in
            saturatingSum(describedCollectionOverhead, saturatingProduct(describedSeparator, count))
        }
    }

    /// The bytes that the brackets of a collection add to its bracketed text.
    private static let bracketedOverhead = 2

    /// The bytes that each separator adds to the bracketed text of a collection.
    private static let bracketedSeparator = 2

    /// The largest number of bytes that the description of a string element takes for each
    /// byte of the string, which an escape such as `\u{10FFFF}` reaches.
    private static let quotedStringFactor = 10

    /// The bytes of the quotes around a described string.
    private static let quotes = 2

    /// The bytes of the type name and brackets of a described collection, as the longest
    /// description of an empty collection gives them.
    ///
    /// String interpolation describes an `EcoreValueArray` through its mirror, with the type
    /// name qualified by its module when the collection is nested in another one.
    private static let describedCollectionOverhead = [
        String(describing: EcoreValueArray([])), String(reflecting: EcoreValueArray([])),
        String(describing: [any EcoreValue]()), String(reflecting: [any EcoreValue]()),
    ].map(\.utf8.count).max() ?? 0

    /// A number of bytes at least as large as each separator of a described collection.
    private static let describedSeparator = 2

    /// Adds up the sizes of the leaves and collections of a value, stopping above the limit.
    ///
    /// Every element visited counts towards the limit as well, so that the walk takes no more
    /// steps than the limit even where the text it measures is short. A total beyond the range
    /// of `Int` is held as `Int.max`.
    ///
    /// - Parameters:
    ///   - value: The value to walk.
    ///   - limit: The largest total of interest.
    ///   - leaf: The size of a value that is not a collection.
    ///   - collection: The size that a collection of the given number of elements adds.
    /// - Returns: The total, or `limit + 1` if it exceeds the limit.
    static func walk(
        _ value: any EcoreValue, limit: Int, leaf: (any EcoreValue) -> Int, collection: (Int) -> Int
    ) -> Int {
        var total = 0
        var steps = 0
        var pending: [[any EcoreValue]] = [[value]]
        while let next = pending.popLast() {
            steps = saturatingSum(steps, next.count)
            if steps > limit { return limit + 1 }
            for element in next {
                if let items = AQLValues.elements(of: element) {
                    total = saturatingSum(total, collection(items.count))
                    pending.append(items)
                } else {
                    total = saturatingSum(total, leaf(element))
                }
                if total > limit { return limit + 1 }
            }
        }
        return total
    }
}
