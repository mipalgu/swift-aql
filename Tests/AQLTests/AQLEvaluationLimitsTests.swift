//
//  AQLEvaluationLimitsTests.swift
//  AQL
//
//  Created by Rene Hexel on 17/12/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Foundation
import Testing

@testable import AQL

/// A small work limit that every growing expression of these tests exceeds quickly.
private let smallLimit = 10_000

/// The longest time that an evaluation stopped by ``smallLimit`` may take.
private let quickly: Duration = .seconds(5)

/// An object of a class with a `name` attribute and a non-containment `peer` reference.
@MainActor
private struct PeerFixture {
    let nodeClass: EClass
    let objects: [DynamicEObject]
    let resource: Resource
    let engine: ECoreExecutionEngine

    /// Creates `count` objects whose `peer` references form a cycle, named `n0`, `n1`, ...
    ///
    /// - Parameter count: The number of objects in the cycle.
    init(cycleOf count: Int) async {
        let string = EDataType(name: "EString")
        var node = EClass(name: "Node")
        node.eStructuralFeatures.append(EAttribute(name: "name", eType: string))
        node.eStructuralFeatures.append(EReference(name: "peer", eType: node))
        node.eStructuralFeatures.append(EReference(name: "peers", eType: node, upperBound: -1))
        nodeClass = node
        var objects = (0..<count).map { index -> DynamicEObject in
            var object = DynamicEObject(eClass: node)
            object.eSet("name", value: "n\(index)")
            return object
        }
        for index in objects.indices {
            let next = objects[(index + 1) % count].id
            objects[index].eSet("peer", value: next)
            objects[index].eSet("peers", value: [next, objects[index].id])
        }
        self.objects = objects
        resource = Resource()
        for object in objects { await resource.add(object) }
        engine = ECoreExecutionEngine(models: [:])
        await engine.registerResource(resource, alias: "m")
    }

    /// A context over the cycle with the given limits.
    func context(limits: AQLEvaluationLimits?) -> AQLExecutionContext {
        let context = AQLExecutionContext(executionEngine: engine, options: .standard, limits: limits)
        context.addResource(resource)
        return context
    }

    /// The names of the objects in a value.
    func names(_ value: (any EcoreValue)?) -> [String] {
        AQLValues.coerceToCollection(value).compactMap { ($0 as? DynamicEObject)?.eGet("name") as? String }
    }
}

/// A context with the standard options and the given limits.
@MainActor
private func limitedContext(_ maximumWork: Int? = smallLimit) -> AQLExecutionContext {
    AQLExecutionContext(
        executionEngine: ECoreExecutionEngine(models: [:]), options: .standard,
        limits: maximumWork.map { AQLEvaluationLimits(maximumWork: $0) })
}

/// An object whose `name` is the given text, for expressions over `self.name`.
private func named(_ name: String) -> DynamicEObject {
    let string = EDataType(name: "EString")
    var named = EClass(name: "Named")
    named.eStructuralFeatures.append(EAttribute(name: "name", eType: string))
    var object = DynamicEObject(eClass: named)
    object.eSet("name", value: name)
    return object
}

/// Parses an expression, failing the test if it does not parse.
private func parsed(_ source: String) throws -> any AQLExpression {
    let result = AQLParser().parse(source)
    return try #require(result.expression, "\(result.diagnostics)")
}

/// Evaluates an expression text in a context.
@MainActor
private func value(of source: String, in context: AQLExecutionContext) async throws -> (any EcoreValue)? {
    try await parsed(source).evaluate(in: context)
}

/// Whether an error is the work limit error for the given limit.
private func isWorkLimit(_ error: any Error, _ limit: Int) -> Bool {
    guard case AQLExecutionError.workLimitExceeded(let maximumWork) = error else { return false }
    return maximumWork == limit
}

/// The size of a value as the work charges it: elements of collections counted through
/// nested collections, bytes of strings, one for any other value.
private func size(of value: (any EcoreValue)?) -> Int {
    guard let value else { return 0 }
    if let string = value as? String { return string.utf8.count }
    if let items = AQLValues.elements(of: value) {
        return items.count + items.reduce(0) { $0 + (AQLValues.elements(of: $1) == nil ? 0 : size(of: $1)) }
    }
    return 1
}

/// Evaluates an expression that must exceed the limit, returning the context and the time
/// it took.
@MainActor
private func exceeding(
    _ source: String, limit: Int = smallLimit, prepare: (AQLExecutionContext) -> Void = { _ in }
) async throws -> (context: AQLExecutionContext, elapsed: Duration) {
    let context = limitedContext(limit)
    prepare(context)
    let expression = try parsed(source)
    let clock = ContinuousClock()
    let start = clock.now
    await #expect(throws: AQLExecutionError.self) {
        do {
            _ = try await expression.evaluate(in: context)
        } catch {
            #expect(isWorkLimit(error, limit), "\(error)")
            throw error
        }
    }
    return (context, clock.now - start)
}

/// `self.name` followed by the given call repeated the given number of times.
private func chain(_ call: String, times: Int) -> String {
    "self.name" + String(repeating: call, count: times)
}

/// `let b = a + a, c = b + b, ... in z` over the given first value, with `count` bindings.
private func doublingLet(_ first: String, bindings count: Int) -> String {
    let names = (0...count).map { "v\($0)" }
    let bindings = [names[0] + " = " + first]
        + (1...count).map { "\(names[$0]) = \(names[$0 - 1]) + \(names[$0 - 1])" }
    return "let " + bindings.joined(separator: ", ") + " in " + names[count]
}

@MainActor
@Suite("AQL evaluation limits")
struct AQLEvaluationLimitsTests {

    // MARK: - The limits value and the context

    @Test("limits hold the maximum work given")
    func limitsHoldMaximumWork() {
        let limits = AQLEvaluationLimits(maximumWork: 42)
        #expect(limits.maximumWork == 42)
        #expect(limits == AQLEvaluationLimits(maximumWork: 42))
        #expect(limits != AQLEvaluationLimits(maximumWork: 43))
    }

    @Test("a limit below one allows no work", arguments: [0, -1, Int.min])
    func limitBelowOne(_ maximumWork: Int) async throws {
        let limits = AQLEvaluationLimits(maximumWork: maximumWork)
        #expect(limits.maximumWork == maximumWork)
        let context = limitedContext(maximumWork)
        await #expect(throws: AQLExecutionError.self) {
            do {
                _ = try await value(of: "1", in: context)
            } catch {
                #expect(isWorkLimit(error, maximumWork), "\(error)")
                throw error
            }
        }
        #expect(context.workUsed == 0)
        #expect(AQLExecutionError.workLimitExceeded(maximumWork: maximumWork).localizedDescription.contains("\(maximumWork)"))
    }

    @Test("the largest limit never overflows the work used")
    func largestLimit() async throws {
        let context = limitedContext(Int.max)
        _ = try await value(of: "Sequence{1, 2, 3}->collect(x | Sequence{x, 'ab'})->includes(3)", in: context)
        #expect(context.workUsed > 0)
        try context.charge(Int.max - context.workUsed - 2)
        #expect(context.workUsed == Int.max - 2)
        await #expect(throws: AQLExecutionError.self) {
            _ = try await value(of: "Sequence{1, 2, 3}->collect(x | x)", in: context)
        }
        #expect(context.workUsed <= Int.max)
        #expect(throws: AQLExecutionError.self) { _ = try context.areEqual(seq(1, 2, 3), seq(1, 2, 3)) }
        #expect(context.workUsed == Int.max)
        #expect(throws: AQLExecutionError.self) { try context.charge(1) }
        #expect(throws: AQLExecutionError.self) { try context.ensureWork(0) }
        #expect(context.workUsed == Int.max)
    }

    @Test("lowering the limit below the work used stops evaluation without overflow", arguments: [0, -1, Int.min])
    func limitLoweredBelowWorkUsed(_ maximumWork: Int) async throws {
        let context = limitedContext(Int.max)
        try context.charge(Int.max / 2)
        context.limits = AQLEvaluationLimits(maximumWork: maximumWork)
        await #expect(throws: AQLExecutionError.self) {
            _ = try await value(of: "Sequence{1, 2} = Sequence{1, 2}", in: context)
        }
        #expect(throws: AQLExecutionError.self) { _ = try context.areEqual(seq(1), seq(1)) }
        #expect(throws: AQLExecutionError.self) { _ = try context.contains([1, 2], 2) }
        #expect(throws: AQLExecutionError.self) { try context.chargeSize(of: "abc") }
        #expect(context.workUsed == Int.max / 2)
    }

    @Test("a context has no limits and no work used unless given limits")
    func contextDefaults() async throws {
        let context = makeContext(options: .standard)
        #expect(context.limits == nil)
        #expect(context.workUsed == 0)
        _ = try await value(of: "Sequence{1, 2, 3}->collect(x | x * 2)", in: context)
        #expect(context.workUsed == 0)
        let convenience = AQLExecutionContext(options: .standard, limits: AQLEvaluationLimits(maximumWork: 7))
        #expect(convenience.limits?.maximumWork == 7)
        #expect(convenience.workUsed == 0)
    }

    @Test("limits can be set on an existing context")
    func limitsSetLater() async throws {
        let context = makeContext(options: .standard)
        context.limits = AQLEvaluationLimits(maximumWork: 1_000)
        _ = try await value(of: "Sequence{1, 2, 3}->collect(x | x * 2)", in: context)
        #expect(context.workUsed > 0)
        #expect(context.workUsed <= 1_000)
    }

    @Test("work accumulates across evaluations in one context and a fresh context starts at zero")
    func workAccumulates() async throws {
        let context = limitedContext(1_000_000)
        _ = try await value(of: "'ab' + 'cd'", in: context)
        let first = context.workUsed
        #expect(first > 0)
        _ = try await value(of: "'ab' + 'cd'", in: context)
        #expect(context.workUsed == 2 * first)
        let fresh = limitedContext(1_000_000)
        #expect(fresh.workUsed == 0)
        _ = try await value(of: "'ab' + 'cd'", in: fresh)
        #expect(fresh.workUsed == first)
        context.resetWorkUsed()
        #expect(context.workUsed == 0)
    }

    @Test("several evaluations share one budget")
    func sharedBudget() async throws {
        let context = limitedContext(60)
        var completed = 0
        await #expect(throws: AQLExecutionError.self) {
            for _ in 0..<100 {
                _ = try await value(of: "'abcdefgh' + 'ijklmnop'", in: context)
                completed += 1
            }
        }
        #expect(completed >= 1)
        #expect(completed < 100)
    }

    @Test("the error names the limit")
    func errorNamesLimit() {
        let error = AQLExecutionError.workLimitExceeded(maximumWork: 1234)
        let message = error.localizedDescription
        #expect(message.contains("maximumWork"))
        #expect(message.contains("1234"))
    }

    @Test("every expression node is charged one unit")
    func nodesCharged() async throws {
        let context = limitedContext(1_000)
        context.setVariable("x", value: true)
        _ = try await value(of: "if x then not x else x endif", in: context)
        // the conditional, the condition, the negation and its operand
        #expect(context.workUsed >= 4)
    }

    // MARK: - The three growing shapes

    @Test(
        "a chain of text replacements stops at the limit",
        arguments: [
            ".substituteAll('a', 'aaaaaaaaaaaaaaaa')", ".replaceAll('a', 'aaaaaaaaaaaaaaaa')",
            ".replaceAll('(a)', '$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1')", ".replace('(a+)', '$1$1$1$1$1$1$1$1$1$1$1$1')",
        ])
    func textChainStops(_ call: String) async throws {
        let (context, elapsed) = try await exceeding(chain(call, times: 40)) { context in
            context.setVariable("self", value: named("aaaaaaaa"))
        }
        #expect(context.workUsed <= smallLimit)
        #expect(context.largestCharge <= smallLimit)
        #expect(elapsed < quickly)
    }

    @Test("a chain of text replacements without limits gives the same text")
    func textChainUnlimited() async throws {
        let context = makeContext(options: .standard)
        context.setVariable("self", value: named("a"))
        let substituted = try await value(of: chain(".substituteAll('a', 'aaaa')", times: 2), in: context)
        #expect(substituted as? String == String(repeating: "a", count: 16))
        let replaced = try await value(of: chain(".replaceAll('(a)', '$1$1$1')", times: 2), in: context)
        #expect(replaced as? String == String(repeating: "a", count: 9))
        #expect(context.workUsed == 0)
    }

    @Test(
        "a chain of doubling collections stops at the limit",
        arguments: [
            "->collect(x | Sequence{x, x})", "->collect(x | Sequence{x, x})->flatten()",
            "->collect(x | Sequence{Sequence{x}, Sequence{x}})->flatten()",
            "->including(Sequence{1})->collect(x | Sequence{x, x})",
        ])
    func collectionChainStops(_ link: String) async throws {
        let source = "Sequence{'x'}" + String(repeating: link, count: 40)
        let (context, elapsed) = try await exceeding(source)
        #expect(context.workUsed <= smallLimit + 1)
        #expect(context.largestCharge <= smallLimit)
        #expect(elapsed < quickly)
    }

    @Test("a chain of doubling collections without limits gives the same collection")
    func collectionChainUnlimited() async throws {
        let context = makeContext(options: .standard)
        let result = try await value(
            of: "Sequence{'x', 'y'}->collect(x | Sequence{x, x})->flatten()->collect(x | Sequence{x, x})",
            in: context)
        #expect(AQLValues.areEqual(result, seq("x", "x", "x", "x", "y", "y", "y", "y")))
    }

    @Test(
        "a let with doubling bindings stops at the limit",
        arguments: ["'aaaaaaaa'", "Sequence{1, 2}", "Sequence{Sequence{1}, 'a'}", "OrderedSet{'a'}->asSequence()"])
    func doublingLetStops(_ first: String) async throws {
        let (context, elapsed) = try await exceeding(doublingLet(first, bindings: 60))
        #expect(context.workUsed <= smallLimit)
        #expect(context.largestCharge <= smallLimit)
        #expect(elapsed < quickly)
    }

    @Test("a let with doubling bindings without limits gives the same value")
    func doublingLetUnlimited() async throws {
        let context = makeContext(options: .standard)
        let text = try await value(of: doublingLet("'ab'", bindings: 3), in: context)
        #expect(text as? String == String(repeating: "ab", count: 8))
        let collection = try await value(of: doublingLet("Sequence{1}", bindings: 2), in: context)
        #expect(AQLValues.areEqual(collection, seq(1, 1, 1, 1)))
    }

    /// Expressions that build text from a value which shares one long string many times.
    nonisolated static let sharedText: [String] = {
        let shared = "let s = '" + String(repeating: "a", count: 200) + "', c = Sequence{s, s, s, s, s, s, s, s, s, s} in "
            + "let d = c->collect(x | c) in "
        return ["d->toString()", "'' + d", "d->sum()", "d.add('')", "'x'.add(d)"].map { shared + $0 }
    }()

    @Test("text built from shared values stops at the limit", arguments: sharedText)
    func sharedTextStops(_ source: String) async throws {
        let (context, elapsed) = try await exceeding(source)
        #expect(context.largestCharge <= smallLimit)
        #expect(elapsed < quickly)
    }

    @Test("an interpolation of shared values stops at the limit")
    func sharedInterpolationStops() async throws {
        let shared = String(repeating: "a", count: 200)
        let collection = EcoreValueArray(Array(repeating: EcoreValueArray(Array(repeating: shared, count: 10)), count: 10))
        let context = limitedContext()
        context.setVariable("d", value: collection)
        let interpolation = AQLStringInterpolationExpression(parts: [
            .init(literal: "x", expression: AQLVariableExpression(name: "d"))
        ])
        await #expect(throws: AQLExecutionError.self) {
            _ = try await interpolation.evaluate(in: context)
        }
        #expect(context.largestCharge <= smallLimit)
        let unlimited = makeContext(options: .standard)
        unlimited.setVariable("d", value: seq("a", seq(1)))
        let text = try await interpolation.evaluate(in: unlimited)
        let limited = limitedContext()
        limited.setVariable("d", value: seq("a", seq(1)))
        #expect(try await interpolation.evaluate(in: limited) as? String == text as? String)
    }

    @Test("a collection that is too large for the remaining work is not built")
    func collectionPreChecked() async throws {
        let context = limitedContext(1_000)
        context.setVariable("big", value: EcoreValueArray((0..<5_000).map { $0 as any EcoreValue }))
        await #expect(throws: AQLExecutionError.self) {
            _ = try await value(of: "big->including(1)", in: context)
        }
        #expect(context.largestCharge <= 1_000)
    }

    // MARK: - Iteration and comparison

    @Test("an iteration without end stops at the limit")
    func endlessClosureStops() async throws {
        let (context, elapsed) = try await exceeding("Sequence{1}->closure(i | i + 1)")
        #expect(context.workUsed <= smallLimit + 1)
        #expect(elapsed < quickly)
    }

    @Test(
        "comparing every element with every other element is charged",
        arguments: [
            "s - s", "s->sub(s)", "s->intersection(t)", "s->includesAll(s)", "s->excludesAll(t)",
            "s->isUnique(x | x)", "u->asOrderedSet()", "s->closure(x | s)",
        ])
    func quadraticComparisonsCharged(_ source: String) async throws {
        let count = 2_000
        let limit = 50_000
        let (_, elapsed) = try await exceeding(source, limit: limit) { context in
            context.setVariable("s", value: EcoreValueArray((0..<count).map { "s\($0)" as any EcoreValue }))
            context.setVariable("t", value: EcoreValueArray((0..<count).map { "t\($0)" as any EcoreValue }))
            context.setVariable(
                "u", value: EcoreValueArray((0..<count).map { EcoreValueArray(["u\($0)"]) as any EcoreValue }))
        }
        #expect(elapsed < quickly)
    }

    @Test("closure terminates on a cycle of non-containment references without limits")
    func closureOnCycle() async throws {
        let fixture = await PeerFixture(cycleOf: 5)
        let context = fixture.context(limits: nil)
        context.setVariable("start", value: fixture.objects[0])
        let single = try await value(of: "Sequence{start}->closure(o | o.peer)", in: context)
        #expect(fixture.names(single) == ["n1", "n2", "n3", "n4", "n0"])
        let many = try await value(of: "Sequence{start}->closure(o | o.peers)", in: context)
        #expect(fixture.names(many) == ["n1", "n0", "n2", "n3", "n4"])
        let limited = fixture.context(limits: AQLEvaluationLimits(maximumWork: 1_000))
        limited.setVariable("start", value: fixture.objects[0])
        let bounded = try await value(of: "Sequence{start}->closure(o | o.peer)", in: limited)
        #expect(fixture.names(bounded) == ["n1", "n2", "n3", "n4", "n0"])
        #expect(limited.workUsed > 0)
    }

    @Test("navigation over many objects stops at the limit")
    func navigationStops() async throws {
        let fixture = await PeerFixture(cycleOf: 200)
        let context = fixture.context(limits: AQLEvaluationLimits(maximumWork: 300))
        context.setVariable("all", value: EcoreValueArray(fixture.objects))
        await #expect(throws: AQLExecutionError.self) {
            do {
                _ = try await value(of: "all.peer.peer.name", in: context)
            } catch {
                #expect(isWorkLimit(error, 300), "\(error)")
                throw error
            }
        }
    }

    @Test("navigation charges one unit per element returned")
    func navigationCharged() async throws {
        let fixture = await PeerFixture(cycleOf: 3)
        let context = fixture.context(limits: AQLEvaluationLimits(maximumWork: 1_000))
        context.setVariable("start", value: fixture.objects[0])
        _ = try await value(of: "start", in: context)
        let variableOnly = context.workUsed
        context.resetWorkUsed()
        _ = try await value(of: "start.peers", in: context)
        #expect(context.workUsed >= variableOnly + 1 + 2)
    }

    // MARK: - Every service and operator is charged

    /// Candidate receivers for a receiver requirement.
    private static func receivers(for requirement: AQLReceiver, object: DynamicEObject) -> [(any EcoreValue)?] {
        switch requirement {
        case .standalone: return [nil]
        case .string: return ["a,b c"]
        case .collection: return [seq("a", "b", "a"), seq(1, 2, 3), seq(seq("a"), seq("b"))]
        case .object: return [object]
        case .number: return [2, 2.5]
        case .boolean: return [true]
        case .type: return [AQLTypeDescriptor(typeName: "Named")]
        case .any, .nonNull, .custom: return ["a,b c", seq("a", "b"), 2, object]
        }
    }

    /// Candidate argument lists for a number of arguments.
    private static func argumentLists(count: Int) -> [[(any EcoreValue)?]] {
        let identity = AQLLambda(iterators: ["x"], body: AQLVariableExpression(name: "x"))
        let candidates: [(any EcoreValue)?] = [
            identity, "a", 1, seq("a", "c"), "name", AQLTypeDescriptor(typeName: "Named"), true, 2.5,
        ]
        guard count > 0 else { return [[]] }
        return candidates.map { candidate in
            [candidate] + Array(repeating: candidate is AQLLambda ? "a" : candidate, count: count - 1)
        } + [[1] + Array(repeating: "a", count: count - 1)] + [Array(repeating: 1, count: count)]
    }

    @Test("every service of the standard library is charged at least the size of its result")
    func everyServiceCharged() async throws {
        let object = named("a,b c")
        for provider in AQLStandardLibrary.providers {
            for service in provider.services {
                var charged = false
                var lastError: (any Error)?
                search: for receiver in Self.receivers(for: service.receiver, object: object)
                where service.receiver.matches(receiver, hasReceiver: service.receiver.isStandalone ? false : true) {
                    for count in service.arity {
                        for arguments in Self.argumentLists(count: count) {
                            let context = limitedContext(1_000_000)
                            let call = AQLServiceCall(
                                name: service.name, receiver: receiver, arguments: arguments, context: context)
                            do {
                                let result = try await service.invoke(call)
                                #expect(
                                    context.workUsed >= size(of: result),
                                    "\(service.name) charged \(context.workUsed) for a result of size \(size(of: result))")
                                charged = true
                                break search
                            } catch {
                                lastError = error
                            }
                        }
                    }
                }
                #expect(charged, "no sample call of \(service.name) succeeded: \(String(describing: lastError))")
            }
        }
    }

    @Test("every binary operator is charged at least the size of its result", arguments: AQLBinaryExpression.Operator.allCases)
    func everyOperatorCharged(_ op: AQLBinaryExpression.Operator) async throws {
        let operands: [((any EcoreValue)?, (any EcoreValue)?)] = [
            ("abc", "def"), (seq(1, 2), seq(2, 3)), (6, 4), (true, false), ("abc", seq("x", "y")),
        ]
        var evaluated = false
        for (left, right) in operands {
            let context = limitedContext(1_000_000)
            let expression = AQLBinaryExpression(left: lit(left), op: op, right: lit(right))
            guard let result = try? await expression.evaluate(in: context) else { continue }
            evaluated = true
            let nodes = [.and, .or, .implies].contains(op) ? 2 : 3
            #expect(context.workUsed >= nodes + (result is Bool ? 0 : size(of: result)), "\(op) on \(String(describing: left))")
        }
        #expect(evaluated)
    }

    // MARK: - Sizes and work at the end of the range of Int

    @Test("sizes beyond the range of Int are held as Int.max")
    func saturatingSizes() {
        #expect(AQLValueSize.saturatingSum(2, 3) == 5)
        #expect(AQLValueSize.saturatingSum(.max, 1) == .max)
        #expect(AQLValueSize.saturatingSum(.max - 1, .max) == .max)
        #expect(AQLValueSize.saturatingProduct(4, 5) == 20)
        #expect(AQLValueSize.saturatingProduct(.max / 2 + 1, 2) == .max)
        #expect(AQLValueSize.saturatingProduct(.max, .max) == .max)
    }

    @Test("text sizes of leaves beyond the range of Int stop the walk above the limit")
    func walkBeyondInt() {
        let value = EcoreValueArray(["a", "b"])
        let limit = Int.max / 4
        #expect(AQLValueSize.walk(value, limit: limit, leaf: { _ in .max }, collection: { _ in 0 }) == limit + 1)
        #expect(AQLValueSize.walk(value, limit: .max, leaf: { _ in .max }, collection: { _ in 0 }) == .max)
        #expect(AQLValueSize.walk(value, limit: .max, leaf: { _ in 1 }, collection: { _ in .max }) == .max)
        #expect(AQLValueSize.walk(value, limit: limit, leaf: { _ in 3 }, collection: { _ in 4 }) == 10)
    }

    @Test("the bytes of an integer too wide for its bit width in an Int are those of its words")
    func integerSizeBeyondInt() {
        let words = Int.max / UInt.bitWidth + 1
        let size = AQLValueSize.integerSize(wordCount: words) {
            Issue.record("the bit width of \(words) words is beyond the range of Int")
            return 0
        }
        #expect(size == AQLValueSize.saturatingProduct(words, MemoryLayout<UInt>.size))
        #expect(AQLValueSize.integerSize(wordCount: 2) { 65 } == 9)
        #expect(AQLValueSize.integerSize(wordCount: 0) { 0 } == 1)
        let largest = Int.max / UInt.bitWidth
        #expect(AQLValueSize.integerSize(wordCount: largest) { largest * UInt.bitWidth + 1 } == (largest * UInt.bitWidth + 8) / 8)
    }

    @Test("a meter without a limit never runs out, however many steps it takes")
    func unlimitedMeter() {
        var meter = AQLWorkMeter.unlimited
        let steps = 1_000
        #expect((0..<steps).allSatisfy { _ in meter.step() })
        #expect(meter.remaining == .max)
        #expect(meter.used == 0)
        #expect(!meter.isExhausted)
        var limited = AQLWorkMeter(remaining: .max)
        #expect((0..<steps).allSatisfy { _ in limited.step() })
        #expect(limited.remaining == .max - steps)
        #expect(limited.used == steps)
    }

    @Test("work beyond the range of Int exceeds every limit")
    @MainActor
    func workBeyondInt() throws {
        for maximumWork in [Int.max, smallLimit] {
            let context = limitedContext(maximumWork)
            #expect(try context.addingWork(2, 3) == 5)
            #expect(throws: AQLExecutionError.self) {
                do {
                    _ = try context.addingWork(.max, 1)
                } catch {
                    #expect(isWorkLimit(error, maximumWork), "\(error)")
                    throw error
                }
            }
            #expect(context.workUsed == 0)
        }
        let unlimited = limitedContext(nil)
        #expect(try unlimited.addingWork(.max, .max) == .max)
        #expect(try unlimited.addingWork(.max - 1, 1) == .max)
    }

    // MARK: - Results with and without limits

    /// Expressions whose values must not depend on whether limits are set.
    nonisolated static let differential: [String] = [
        "'a1b22c333'.replaceAll('[0-9]+', '<$0>')", "'john smith'.replaceAll('(\\\\w+) (\\\\w+)', '$2 $1')",
        "'aXbXc'.replace('X', '-')", "'a.b.c'.substituteAll('.', '/')", "'WorldWorld'.substitute('World', 'Hi')",
        "'abcabc'.substituteAll('bc', '')", "'aaa'.substituteAll('a', 'aa')", "'x'.substituteAll('', 'y')",
        "'e\u{301}e\u{301}'.substituteAll('\u{e9}', 'E')", "'  a  b\tc\n'.tokenize()", "'a, b,, c'.tokenize(', ')",
        "''.tokenize()", "'abc'.characters()", "'Straße'.toUpper()", "'İ'.toLower()",
        "Sequence{'a', Sequence{'b', 1}, 2.5, true, null}->toString()", "'x' + Sequence{'a', Sequence{'b'}}",
        "Sequence{'a', 'b'}->sum()", "Sequence{1, Sequence{2, Sequence{3}}}->flatten()",
        "Sequence{3, 1, 2}->sortedBy(x | x)", "Sequence{1, 2, 3}->collect(x | Sequence{x, x})",
        "Sequence{1, 2, 1}->asOrderedSet()", "Sequence{1, 2} - Sequence{2}", "Sequence{1, 2}->union(Set{2, 3})",
        "Sequence{'a', 'b'}->sep(', ')", "Sequence{'a', 'b'}->sep('[', ', ', ']')", "Sequence{1, 2}->insertAt(1, 0)",
        "Sequence{1}->closure(i | if i < 5 then i + 1 else null endif)", "Sequence{1, 2} = Sequence{1, 2}",
        "Sequence{Sequence{1}, Sequence{2}}->includes(Sequence{2})", "Sequence{1, 2, 3}->count(2)",
        "Sequence{3, 1}->max()", "Sequence{1, 2.5}->sum()", "\(Int.max) * \(Int.max)",
        "let a = 'ab', b = a + a in b + b", "'abc'.at(2)", "'Hello'.substring(2, 4)", "'abc'.prefix('x')",
    ]

    @Test("results are the same with and without limits", arguments: differential)
    func sameResults(_ source: String) async throws {
        let unlimited = try await value(of: source, in: makeContext(options: .standard))
        let context = limitedContext(1_000_000)
        let limited = try await value(of: source, in: context)
        #expect(AQLValues.areEqual(unlimited, limited), "\(AQLValues.description(of: unlimited)) and \(AQLValues.description(of: limited))")
        #expect(AQLValues.kind(of: unlimited) == AQLValues.kind(of: limited))
        #expect(context.workUsed > 0)
    }
}

extension AQLReceiver {
    /// Whether the requirement is for calls without a receiver.
    fileprivate var isStandalone: Bool {
        if case .standalone = self { return true }
        return false
    }
}
