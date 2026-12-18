//
//  AQLCollectionServices.swift
//  AQL
//
//  Created by Rene Hexel on 1/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Foundation

/// The AQL collection library (sequences, ordered sets, sets and bags).
///
/// The `.` and `->` call forms reach the same implementations. Collections are held as
/// `EcoreValueArray` and carry their [`EcoreCollectionKind`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorecollectionkind/). Every kind keeps its elements in
/// order; ordered sets and sets hold each element at most once, sequences and bags may repeat
/// elements. An arrow call on a value that is not a collection sees a set holding that value
/// (an empty set for null). Positions are 1-based as in AQL (`at`, `insertAt`, `subSequence`,
/// `subOrderedSet`, `indexOf`, `lastIndexOf`); `indexOf` and `lastIndexOf` return 0 when the
/// element is absent. Clearing ``AQLExecutionContext/usesOneBasedIndexOf`` makes those two
/// 0-based (-1 if absent) instead.
///
/// Transformations yield a collection of the receiver's kind, so that, for example, selecting
/// from or collecting over an ordered set yields an ordered set. The exceptions are the
/// conversions (`asSequence`, `asOrderedSet`, `asSet`, `asBag`), which yield their named kind,
/// `sep`, which yields a sequence, and `closure`, which yields an ordered set for an ordered
/// receiver and a set otherwise.
///
/// `concat` (`addAll`) appends the elements of its argument to those of the receiver, so that
/// a sequence or a bag keeps repeated elements while an ordered set or a set leaves them out.
/// `add`, which the `+` operator also computes, does the same for a collection argument; with
/// a string argument it yields the text of the receiver's elements followed by the string
/// (`Sequence{'a', 'b'}.add('c')` is `'abc'`), and any other argument is an error. `union`
/// keeps the repeated elements of a sequence or a bag as `concat` does, and leaves them out
/// for an ordered set or a set; with ``AQLSequenceUnion/distinct`` as the
/// ``AQLOptions/sequenceUnion`` of the context, it leaves them out for every kind. `sub`
/// (`difference`, `removeAll`), which the `-` operator also computes for two collections,
/// removes every occurrence of the elements of its argument; `intersection` keeps every
/// occurrence of the receiver's elements that its argument holds; `excluding` removes every
/// occurrence of its argument. With a null argument, `add` yields the text of the receiver
/// (see ``AQLOptions/nullAddition``).
///
/// `union`, `concat` (`addAll`), `sub` (`difference`, `removeAll`), `intersection`,
/// `includesAll` and `excludesAll` take a collection argument; an argument that is not a
/// collection counts as a collection holding it, and null as an empty collection. A `union`
/// may combine collections of any kinds. With ``AQLOptions/strict`` on, these services raise
/// ``AQLExecutionError/typeError(_:)`` instead, as Eclipse AQL has no service for such
/// calls: for an argument that is not a collection, and for a `union` of a sequence or a bag
/// with an ordered set or a set.
///
/// `including`, `append`, `prepend` and `insertAt` add their argument as one element, so a
/// collection argument becomes a nested collection, and a null argument adds nothing. With
/// ``AQLCollectionArguments/firstElement`` as the ``AQLOptions/collectionArguments`` of the
/// context, `including`, `append` and `prepend` add only the first element of a collection
/// argument instead. A sequence
/// or bag gains the element even if it already holds an equal one. For an ordered set or a set,
/// `including` keeps an element already present where it is, while `append`, `prepend` and
/// `insertAt` move it to the end, the front or the given position, respectively.
///
/// While the ``AQLOptions/collectionKinds`` of the context are
/// ``AQLCollectionKinds/sequences``, every collection behaves as, and every result is, a
/// sequence; `asOrderedSet` and `asSet` still leave out repeated elements.
///
/// Queries: `size`, `isEmpty`, `notEmpty`, `first`, `last`, `at`, `indexOf`, `lastIndexOf`,
/// `includes` (`contains`), `excludes`, `includesAll`, `excludesAll`, `count`, `sum`, `min`, `max`,
/// `isUnique`, `one`, `exists`, `forAll`, `any`.
///
/// Transformations: `including`, `excluding`, `union`, `intersection`, `sub` (`difference`,
/// `removeAll`), `concat` (`addAll`, `+`), `add`, `append`, `prepend`, `insertAt`, `reverse`, `flatten`,
/// `asSet`, `asOrderedSet`, `asSequence`, `asBag`, `drop`, `dropRight`, `subSequence`,
/// `subOrderedSet`, `sep`, `filter`, `sortedBy`, `select`, `reject`, `collect`, `closure`.
public struct AQLCollectionServices: AQLServiceProvider {
    /// Creates the provider.
    public init() {}

    // MARK: - Helpers

    private static func isTrue(_ value: (any EcoreValue)?) -> Bool { (value as? Bool) == true }

    /// Whether a list holds an element equal to a value, as AQL's `=` compares them.
    ///
    /// - Parameters:
    ///   - items: The list to search.
    ///   - value: The value to look for.
    ///   - call: The call whose context charges the comparisons.
    /// - Returns: Whether an equal element was found.
    @MainActor
    private static func contains(
        _ items: [any EcoreValue], _ value: (any EcoreValue)?, in call: AQLServiceCall
    ) throws -> Bool {
        try call.context.contains(items, value)
    }

    /// Checks that a collection of the given number of elements fits within the work that
    /// remains.
    @MainActor
    private static func ensureElements(_ count: Int, in call: AQLServiceCall) throws {
        try call.context.ensureWork(count)
    }

    @MainActor
    private static func evaluate(
        _ call: AQLServiceCall, _ element: any EcoreValue
    ) async throws -> (any EcoreValue)? {
        try await call.lambda(0).invoke(element, in: call.context)
    }

    /// The elements as a collection of the kind of the call's receiver.
    @MainActor
    private static func result(_ items: [any EcoreValue], of call: AQLServiceCall) throws -> EcoreValueArray {
        try call.context.collection(items, kind: call.receiverKind)
    }

    @MainActor
    private static func filter(_ call: AQLServiceCall, keeping: Bool) async throws -> EcoreValueArray {
        var result: [any EcoreValue] = []
        for element in call.receiverElements() {
            if isTrue(try await evaluate(call, element)) == keeping { result.append(element) }
        }
        return try Self.result(result, of: call)
    }

    /// The argument of an element-adding service as at most one element.
    ///
    /// A collection argument is kept whole (as a nested collection), or reduced to its first
    /// element, as the ``AQLOptions/collectionArguments`` of the context say; null adds
    /// nothing, as collections cannot hold null.
    @MainActor
    private static func single(_ call: AQLServiceCall) -> [any EcoreValue] {
        let value = call.argument(0)
        switch call.context.options.collectionArguments {
        case .whole: return value.map { [$0] } ?? []
        case .firstElement: return Array(AQLValues.coerceToCollection(value).prefix(1))
        }
    }

    /// The argument of a service that takes a collection, as the elements of that collection.
    ///
    /// An argument that is not a collection counts as a collection holding it, and null as an
    /// empty collection, unless the ``AQLOptions/strict`` option of the context is on.
    ///
    /// - Parameter call: The call whose first argument to inspect.
    /// - Returns: The elements of the argument.
    /// - Throws: ``AQLExecutionError/typeError(_:)`` in strict mode if the argument is not a
    ///   collection.
    @MainActor
    private static func collectionArgument(_ call: AQLServiceCall) throws -> [any EcoreValue] {
        if let items = AQLValues.elements(of: call.argument(0)) { return items }
        if call.context.options.strict {
            throw AQLExecutionError.typeError("\(call.name) requires a collection argument")
        }
        return call.elements(0)
    }

    @MainActor
    private static func position(
        of value: (any EcoreValue)?, in items: [any EcoreValue], last: Bool, context: AQLExecutionContext
    ) throws -> Int? {
        let indices = Array(items.indices)
        return try (last ? indices.reversed() : indices).first { try context.areEqual(items[$0], value) }
    }

    private static func flattened(_ items: [any EcoreValue]) -> [any EcoreValue] {
        items.flatMap { element -> [any EcoreValue] in
            AQLValues.elements(of: element).map(flattened) ?? [element]
        }
    }

    /// The elements of nested collections, as ``flattened(_:)`` gives them, checking the
    /// elements against the work that remains while they are collected.
    ///
    /// - Parameters:
    ///   - items: The elements to flatten.
    ///   - context: The context whose work the elements are checked against.
    /// - Returns: The elements that are not collections, in order.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the elements exceed
    ///   the work that remains.
    @MainActor
    private static func flattened(_ items: [any EcoreValue], in context: AQLExecutionContext) throws
        -> [any EcoreValue]
    {
        guard context.limits != nil else { return flattened(items) }
        var result: [any EcoreValue] = []
        var visited = 0
        var pending: [IndexingIterator<[any EcoreValue]>] = [items.makeIterator()]
        while !pending.isEmpty {
            guard let element = pending[pending.count - 1].next() else {
                pending.removeLast()
                continue
            }
            visited = try context.addingWork(visited, 1)
            try context.ensureWork(visited)
            if let nested = AQLValues.elements(of: element) {
                pending.append(nested.makeIterator())
            } else {
                result.append(element)
            }
        }
        return result
    }

    private static func numbers(_ items: [any EcoreValue], _ name: String) throws -> [any EcoreValue] {
        guard items.allSatisfy({ AQLValues.isNumber($0) }) else {
            throw AQLExecutionError.typeError("\(name) requires numeric elements")
        }
        return items
    }

    /// The largest or the smallest element of a collection of numbers, as `max` and `min` give it.
    ///
    /// Integers give the integer chosen, and integers and real numbers give the real number
    /// chosen, as a `Double`. A collection that holds an arbitrary precision number gives the
    /// number that ``AQLNumbers/extreme(of:wantsMax:)`` chooses, by exact values.
    ///
    /// - Parameters:
    ///   - call: The call of `max` or `min`.
    ///   - wantsMax: Whether the largest element is chosen.
    /// - Returns: The element chosen, or null for an empty collection.
    /// - Throws: ``AQLExecutionError/typeError(_:)`` if an element is not a number.
    private static func extreme(_ call: AQLServiceCall, wantsMax: Bool) throws -> (any EcoreValue)? {
        let items = try numbers(call.receiverElements(), call.name)
        guard var best = items.first else { return nil }
        var allIntegers = AQLValues.integer(best) != nil
        for item in items.dropFirst() {
            allIntegers = allIntegers && AQLValues.integer(item) != nil
            if let order = AQLValues.compare(item, best),
                wantsMax ? order == .orderedDescending : order == .orderedAscending
            {
                best = item
            }
        }
        if allIntegers { return best }
        if items.contains(where: EcoreNumber.isArbitraryPrecision) {
            return try AQLNumbers.extreme(of: items, wantsMax: wantsMax)
        }
        return AQLValues.numericValue(best)
    }

    /// The sum of integers that ``AQLValues/integer(_:)`` converts.
    ///
    /// - Parameter values: The integers.
    /// - Returns: The `Int` sum, or the exact sum, as ``AQLNumbers/sum(_:)`` gives it, if a
    ///   partial sum is beyond the range of `Int`.
    /// - Throws: ``AQLExecutionError/typeError(_:)`` if a value is not a number that the sum adds.
    private static func integerSum(_ values: [any EcoreValue]) throws -> any EcoreValue {
        var total = 0
        for value in values.compactMap({ AQLValues.integer($0) }) {
            let (sum, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return try AQLNumbers.sum(values) }
            total = sum
        }
        return total
    }

    @MainActor
    private static func slice(_ call: AQLServiceCall) throws -> EcoreValueArray? {
        let items = call.receiverElements()
        let lower = try call.integer(0)
        let upper = try call.integer(1)
        guard lower >= 1, lower <= upper, upper <= items.count else { return nil }
        return try result(Array(items[(lower - 1)..<upper]), of: call)
    }

    // MARK: - Services

    /// The services offered.
    public var services: [AQLService] {
        var list: [AQLService] = []
        func add(
            _ names: [String], arity: ClosedRange<Int> = 0...0, types: Bool = false,
            traits: AQLServiceTraits = [], _ body: @escaping AQLServiceImplementation
        ) {
            for name in names {
                list.append(
                    AQLService(
                        name, receiver: .collection, arity: arity, acceptsTypeArguments: types, traits: traits,
                        implementation: body))
            }
        }

        // Queries
        add(["size"]) { $0.receiverElements().count }
        add(["isEmpty"]) { $0.receiverElements().isEmpty }
        add(["notEmpty"]) { !$0.receiverElements().isEmpty }
        add(["first"]) { $0.receiverElements().first }
        add(["last"]) { $0.receiverElements().last }
        add(["at"], arity: 1...1) { call in
            let items = call.receiverElements()
            let position = try call.integer(0)
            return position >= 1 && position <= items.count ? items[position - 1] : nil
        }
        for (name, last) in [("indexOf", false), ("lastIndexOf", true)] {
            add([name], arity: 1...1, traits: .iterates) { call in
                let items = call.receiverElements()
                if let lambda = call.argument(0) as? AQLLambda {
                    for (offset, element) in items.enumerated()
                    where Self.isTrue(try await lambda.invoke(element, in: call.context)) {
                        return call.context.usesOneBasedIndexOf ? offset + 1 : offset
                    }
                    return call.context.usesOneBasedIndexOf ? 0 : -1
                }
                let found = try Self.position(of: call.argument(0), in: items, last: last, context: call.context)
                if call.context.usesOneBasedIndexOf { return (found ?? -1) + 1 }
                return found ?? -1
            }
        }
        add(["includes", "contains"], arity: 1...1) { try Self.contains($0.receiverElements(), $0.argument(0), in: $0) }
        add(["excludes"], arity: 1...1) { try !Self.contains($0.receiverElements(), $0.argument(0), in: $0) }
        add(["includesAll"], arity: 1...1) { call in
            let items = call.receiverElements()
            return try Self.collectionArgument(call).allSatisfy { try Self.contains(items, $0, in: call) }
        }
        add(["excludesAll"], arity: 1...1) { call in
            let items = call.receiverElements()
            return try !Self.collectionArgument(call).contains { try Self.contains(items, $0, in: call) }
        }
        add(["count"], arity: 1...1) { call in
            try call.receiverElements().filter { try call.context.areEqual($0, call.argument(0)) }.count
        }
        add(["sum"], traits: .enlargesResult) { call in
            let items = call.receiverElements()
            if !items.isEmpty, items.allSatisfy({ $0 is String }) {
                if call.context.limits != nil {
                    var bytes = 0
                    for case let text as String in items {
                        bytes = try call.context.addingWork(bytes, text.utf8.count)
                        try call.context.ensureWork(bytes)
                    }
                }
                return items.compactMap { $0 as? String }.joined()
            }
            let values = try Self.numbers(items, call.name)
            if values.allSatisfy({ AQLValues.integer($0) != nil }) {
                return try Self.integerSum(values)
            }
            if values.contains(where: EcoreNumber.isArbitraryPrecision) { return try AQLNumbers.sum(values) }
            return values.compactMap { AQLValues.numericValue($0) }.reduce(0, +)
        }
        add(["min"]) { try Self.extreme($0, wantsMax: false) }
        add(["max"]) { try Self.extreme($0, wantsMax: true) }

        // Iterators
        add(["select"], arity: 1...1, traits: .iterates) { try await Self.filter($0, keeping: true) }
        add(["reject"], arity: 1...1, traits: .iterates) { try await Self.filter($0, keeping: false) }
        add(["collect"], arity: 1...1, traits: [.iterates, .enlargesResult]) { call in
            var result: [any EcoreValue] = []
            var produced = 0
            for element in call.receiverElements() {
                guard let value = try await Self.evaluate(call, element) else { continue }
                let elements = AQLValues.elements(of: value) ?? [value]
                if let limit = call.context.sizeLimit {
                    for added in elements {
                        let nested = AQLValues.elements(of: added) == nil ? 0 : AQLValueSize.size(of: added, limit: limit)
                        produced = try call.context.addingWork(produced, 1 + nested)
                        try call.context.ensureWork(produced)
                    }
                }
                result.append(contentsOf: elements)
            }
            return try Self.result(result, of: call)
        }
        add(["any"], arity: 1...1, traits: .iterates) { call in
            for element in call.receiverElements() where Self.isTrue(try await Self.evaluate(call, element)) {
                return element
            }
            return nil
        }
        add(["exists"], arity: 1...1, traits: .iterates) { call in
            for element in call.receiverElements() where Self.isTrue(try await Self.evaluate(call, element)) {
                return true
            }
            return false
        }
        add(["forAll"], arity: 1...1, traits: .iterates) { call in
            for element in call.receiverElements() where !Self.isTrue(try await Self.evaluate(call, element)) {
                return false
            }
            return true
        }
        add(["one"], arity: 1...1, traits: .iterates) { call in
            var matches = 0
            for element in call.receiverElements() where Self.isTrue(try await Self.evaluate(call, element)) {
                matches += 1
            }
            return matches == 1
        }
        add(["isUnique"], arity: 1...1, traits: .iterates) { call in
            var keys: [any EcoreValue] = []
            for element in call.receiverElements() {
                let key = try await Self.evaluate(call, element)
                if let key {
                    if try Self.contains(keys, key, in: call) { return false }
                    keys.append(key)
                }
            }
            return true
        }
        add(["sortedBy"], arity: 1...1, traits: .iterates) { call in
            let items = call.receiverElements()
            var keyed: [(key: (any EcoreValue)?, element: any EcoreValue)] = []
            for element in items { keyed.append((try await Self.evaluate(call, element), element)) }
            let ordered = try call.context.metered { meter in
                keyed.enumerated().sorted { lhs, rhs in
                    _ = meter.step()
                    if let order = AQLValues.compare(lhs.element.key, rhs.element.key), order != .orderedSame {
                        return order == .orderedAscending
                    }
                    return lhs.offset < rhs.offset
                }
            }
            return try Self.result(ordered.map(\.element.element), of: call)
        }
        add(["closure"], arity: 1...1, traits: [.iterates, .enlargesResult]) { call in
            var result: [any EcoreValue] = []
            var pending = call.receiverElements()
            while !pending.isEmpty {
                let element = pending.removeFirst()
                guard let produced = try await Self.evaluate(call, element) else { continue }
                for next in AQLValues.coerceToCollection(produced) where try !Self.contains(result, next, in: call) {
                    try Self.ensureElements(result.count + 1, in: call)
                    result.append(next)
                    pending.append(next)
                }
            }
            let kind = EcoreCollectionKind(ordered: call.receiverKind.isOrdered, unique: true)
            return try call.context.collection(result, kind: kind)
        }
        add(["filter"], arity: 1...1, types: true, traits: .reflects) { call in
            let type = try call.type(0)
            return try Self.result(call.receiverElements().filter(type.isKind), of: call)
        }

        // Transformations
        add(["including"], arity: 1...1) { call in
            try Self.ensureElements(call.receiverElements().count + 1, in: call)
            return try Self.result(call.receiverElements() + Self.single(call), of: call)
        }
        add(["append"], arity: 1...1) { call in
            try Self.ensureElements(call.receiverElements().count + 1, in: call)
            let added = Self.single(call)
            var items = call.receiverElements()
            if call.receiverKind.isUnique { try items.removeAll { try Self.contains(added, $0, in: call) } }
            return try Self.result(items + added, of: call)
        }
        add(["prepend"], arity: 1...1) { call in
            try Self.ensureElements(call.receiverElements().count + 1, in: call)
            return try Self.result(Self.single(call) + call.receiverElements(), of: call)
        }
        add(["excluding"], arity: 1...1) { call in
            try Self.result(call.receiverElements().filter { try !call.context.areEqual($0, call.argument(0)) }, of: call)
        }
        add(["union"], arity: 1...1) { call in
            let other = try Self.collectionArgument(call)
            if call.context.options.strict,
                call.receiverKind.isUnique != call.context.collectionKind(of: call.argument(0)).isUnique
            {
                throw AQLExecutionError.typeError("union requires two sequences or two sets")
            }
            try Self.ensureElements(call.receiverElements().count + other.count, in: call)
            let items = call.receiverElements() + other
            let keepsRepeats = !call.receiverKind.isUnique && call.context.options.sequenceUnion == .concatenation
            return try Self.result(keepsRepeats ? items : call.context.distinct(items), of: call)
        }
        add(["concat", "addAll", "+"], arity: 1...1) { call in
            let other = try Self.collectionArgument(call)
            try Self.ensureElements(call.receiverElements().count + other.count, in: call)
            return try Self.result(call.receiverElements() + other, of: call)
        }
        add(["add"], arity: 1...1, traits: .enlargesResult) { call in
            try AQLBinaryExpression.addition(call.receiver, call.argument(0), in: call.context)
        }
        add(["intersection"], arity: 1...1) { call in
            let other = try Self.collectionArgument(call)
            return try Self.result(call.receiverElements().filter { try Self.contains(other, $0, in: call) }, of: call)
        }
        add(["sub", "difference", "removeAll"], arity: 1...1) { call in
            let other = try Self.collectionArgument(call)
            return try Self.result(call.receiverElements().filter { try !Self.contains(other, $0, in: call) }, of: call)
        }
        add(["insertAt"], arity: 2...2) { call in
            var items = call.receiverElements()
            let position = try call.integer(0)
            guard position >= 1, position <= items.count + 1, let value = call.argument(1) else { return nil }
            try Self.ensureElements(items.count + 1, in: call)
            if call.receiverKind.isUnique { try items.removeAll { try call.context.areEqual($0, value) } }
            items.insert(value, at: Swift.min(position - 1, items.count))
            return try Self.result(items, of: call)
        }
        add(["reverse"]) { try Self.result($0.receiverElements().reversed(), of: $0) }
        add(["flatten"]) { try Self.result(try Self.flattened($0.receiverElements(), in: $0.context), of: $0) }
        let conversions: [(String, EcoreCollectionKind)] = [
            ("asSequence", .sequence), ("asOrderedSet", .orderedSet), ("asSet", .set), ("asBag", .bag),
        ]
        for (name, kind) in conversions {
            add([name]) { try $0.context.collection($0.receiverElements(), kind: kind) }
        }
        add(["drop"], arity: 1...1) { call in
            try Self.result(Array(call.receiverElements().dropFirst(Swift.max(0, try call.integer(0)))), of: call)
        }
        add(["dropRight"], arity: 1...1) { call in
            try Self.result(Array(call.receiverElements().dropLast(Swift.max(0, try call.integer(0)))), of: call)
        }
        add(["subSequence", "subOrderedSet"], arity: 2...2) { try Self.slice($0) }
        add(["sep"], arity: 1...1) { call in
            try Self.ensureElements(2 * call.receiverElements().count, in: call)
            var result: [any EcoreValue] = []
            for (offset, element) in call.receiverElements().enumerated() {
                if offset > 0, let separator = call.argument(0) { result.append(separator) }
                result.append(element)
            }
            return EcoreValueArray(result)
        }
        add(["sep"], arity: 3...4) { call in
            let items = call.receiverElements()
            if items.isEmpty, call.arguments.count == 4, call.argument(3) as? Bool == false {
                return EcoreValueArray([])
            }
            try Self.ensureElements(2 * items.count + 1, in: call)
            var result: [any EcoreValue] = []
            if let prefix = call.argument(0) { result.append(prefix) }
            for (offset, element) in items.enumerated() {
                if offset > 0, let separator = call.argument(1) { result.append(separator) }
                result.append(element)
            }
            if let suffix = call.argument(2) { result.append(suffix) }
            return EcoreValueArray(result)
        }
        return list
    }
}
