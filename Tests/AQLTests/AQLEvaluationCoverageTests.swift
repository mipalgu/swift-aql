//
//  AQLEvaluationCoverageTests.swift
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

/// A context with the standard options and, if given, a work limit.
@MainActor
private func context(maximumWork: Int?) -> AQLExecutionContext {
    AQLExecutionContext(
        executionEngine: ECoreExecutionEngine(models: [:]), options: .standard,
        limits: maximumWork.map { AQLEvaluationLimits(maximumWork: $0) })
}

/// Evaluates an expression text in a context.
@MainActor
private func evaluate(_ source: String, in context: AQLExecutionContext) async throws -> (any EcoreValue)? {
    let parsed = AQLParser().parse(source)
    let expression = try #require(parsed.expression, "\(parsed.diagnostics)")
    return try await expression.evaluate(in: context)
}

/// Whether evaluating an expression stops with the work limit error.
@MainActor
private func stopsAtWorkLimit(_ source: String, in context: AQLExecutionContext) async -> Bool {
    do {
        _ = try await evaluate(source, in: context)
        return false
    } catch AQLExecutionError.workLimitExceeded {
        return true
    } catch {
        return false
    }
}

/// An expression and the value it has when enough work is allowed.
struct ExpectedValue: Sendable, CustomTestStringConvertible {
    let source: String
    let expected: @Sendable () -> (any EcoreValue)?
    var testDescription: String { source }

    init(_ source: String, _ expected: @escaping @Sendable () -> (any EcoreValue)?) {
        self.source = source
        self.expected = expected
    }
}

@MainActor
@Suite("AQL evaluation limits: comparisons, searches and text")
struct AQLEvaluationCoverageTests {

    // MARK: - Comparisons never answer once the work is exhausted

    /// The number of elements of the two equal collections compared.
    nonisolated static let comparedCount = 2_000

    /// Comparisons of two equal collections in every position of an expression, each as its
    /// last step, with their values when enough work is allowed.
    nonisolated static let comparisons: [ExpectedValue] = [
        ExpectedValue("s = t") { true },
        ExpectedValue("s <> t") { false },
        ExpectedValue("not (s = t)") { false },
        ExpectedValue("x and s = t") { true },
        ExpectedValue("x implies s = t") { true },
        ExpectedValue("if s = t then 1 else 2 endif") { 1 },
        ExpectedValue("let u = s = t in u") { true },
        ExpectedValue("Sequence{1}->collect(i | s = t)") { EcoreValueArray([true]) },
        ExpectedValue("Sequence{1}->select(i | s = t)") { EcoreValueArray([1]) },
        ExpectedValue("Sequence{1}->exists(i | s = t)") { true },
        ExpectedValue("s->equals(t)") { true },
        ExpectedValue("s->includes(t->last())") { true },
        ExpectedValue("s->indexOf(t->last())") { comparedCount },
        ExpectedValue("s->count(t->last())") { 1 },
        ExpectedValue("s->excludesAll(Sequence{'absent'})") { true },
    ]

    /// Binds `s` and `t` to equal collections and `x` to true.
    private func bindComparands(in context: AQLExecutionContext) {
        let items = (0..<Self.comparedCount).map { "item\($0)" as any EcoreValue }
        context.setVariable("s", value: EcoreValueArray(items))
        context.setVariable("t", value: EcoreValueArray(items))
        context.setVariable("x", value: true)
    }

    @Test("a comparison that runs out of work stops the evaluation", arguments: comparisons)
    func comparisonStops(_ comparison: ExpectedValue) async throws {
        let limited = context(maximumWork: 500)
        bindComparands(in: limited)
        #expect(await stopsAtWorkLimit(comparison.source, in: limited))
        #expect(limited.workUsed <= 500)
    }

    @Test("a comparison with enough work gives the value it has without limits", arguments: comparisons)
    func comparisonWithEnoughWork(_ comparison: ExpectedValue) async throws {
        let unlimited = context(maximumWork: nil)
        bindComparands(in: unlimited)
        let plain = try await evaluate(comparison.source, in: unlimited)
        #expect(AQLValues.areEqual(plain, comparison.expected()), "\(AQLValues.description(of: plain))")
        let limited = context(maximumWork: 1_000_000)
        bindComparands(in: limited)
        let value = try await evaluate(comparison.source, in: limited)
        #expect(AQLValues.areEqual(value, comparison.expected()), "\(AQLValues.description(of: value))")
    }

    @Test("the context's comparisons throw once the work is exhausted")
    func contextComparisonsThrow() throws {
        let limited = context(maximumWork: 3)
        #expect(throws: AQLExecutionError.self) { _ = try limited.areEqual(seq(1, 2, 3), seq(1, 2, 3)) }
        #expect(throws: AQLExecutionError.self) { _ = try limited.contains([1, 2, 3, 4], 4) }
        #expect(throws: AQLExecutionError.self) { _ = try limited.distinct([seq(1), seq(2), seq(3)]) }
        let unlimited = context(maximumWork: nil)
        #expect(try unlimited.areEqual(seq(1, 2, 3), seq(1, 2, 3)))
        #expect(try unlimited.contains([1, 2, 3, 4], 4))
    }

    // MARK: - Searches are charged before they run

    /// Searches of a long text, with the needle each searches for.
    nonisolated static let searches: [(source: String, needle: String)] = [
        ("long.index('zz')", "zz"), ("long.index('zz', 3)", "zz"), ("long.lastIndex('zz')", "zz"),
        ("long.lastIndex('zz', 3)", "zz"), ("long.contains('zz')", "zz"), ("long.strstr('zz')", "zz"),
        ("long.substitute('zz', 'y')", "zz"), ("long.substituteFirst('zz', 'y')", "zz"),
        ("long.substituteAll('zz', 'y')", "zz"), ("long.tokenize('zz')", "zz"),
    ]

    /// The length of the text searched.
    nonisolated static let longLength = 50_000

    @Test("a search is charged the lengths of the text and of what it looks for before it runs")
    func searchesCharged() async throws {
        let long = String(repeating: "a", count: Self.longLength)
        for search in Self.searches {
            let small = context(maximumWork: 1_000)
            small.setVariable("long", value: long)
            #expect(await stopsAtWorkLimit(search.source, in: small), "\(search.source)")
            let large = context(maximumWork: 1_000_000)
            large.setVariable("long", value: long)
            _ = try await evaluate(search.source, in: large)
            #expect(large.workUsed >= Self.longLength + search.needle.utf8.count, "\(search.source)")
        }
    }

    // MARK: - Interpolation

    /// Values whose interpolated text the bound must cover.
    nonisolated static let interpolated: [any EcoreValue] = {
        let escapes = "a\"b\\c\n\t\u{0}\u{1}\u{7F}\u{200B}\u{FEFF}é"
        var values: [any EcoreValue] = ["", "plain", escapes, 42, 2.5, true]
        for kind in EcoreCollectionKind.allCases {
            values.append(EcoreValueArray([], kind: kind))
            values.append(EcoreValueArray(["a", "b", escapes], kind: kind))
            values.append(EcoreValueArray([EcoreValueArray(["x", 1], kind: kind), "y", 2.5, true], kind: kind))
            values.append(
                EcoreValueArray([EcoreValueArray([EcoreValueArray([escapes], kind: kind)], kind: kind)], kind: kind))
        }
        values.append(EcoreValueArray(Array(repeating: EcoreValueArray([]), count: 50)))
        var nestedEmpty: any EcoreValue = EcoreValueArray([])
        for _ in 0..<10 { nestedEmpty = EcoreValueArray([nestedEmpty]) }
        values.append(nestedEmpty)
        return values
    }()

    @Test("the bound of interpolated text is at least its length")
    func interpolationBound() {
        for value in Self.interpolated {
            let actual = "\(value)".utf8.count
            let bound = AQLValueSize.interpolationBound(of: value, limit: .max / 4)
            #expect(bound >= actual, "\("\(value)")")
        }
    }

    // MARK: - Implicit self and contents

    @Test("a name read from self is charged one unit per element")
    func implicitSelfCharged() async throws {
        let string = EDataType(name: "EString")
        var node = EClass(name: "Node")
        node.eStructuralFeatures.append(EAttribute(name: "name", eType: string))
        node.eStructuralFeatures.append(EReference(name: "peers", eType: node, upperBound: -1))
        var first = DynamicEObject(eClass: node)
        var second = DynamicEObject(eClass: node)
        first.eSet("name", value: "first")
        second.eSet("name", value: "second")
        first.eSet("peers", value: [first.id, second.id])
        let resource = Resource()
        await resource.add(first)
        await resource.add(second)
        let engine = ECoreExecutionEngine(models: [:])
        await engine.registerResource(resource, alias: "m")
        let limited = AQLExecutionContext(
            executionEngine: engine, options: .standard, limits: AQLEvaluationLimits(maximumWork: 1_000))
        limited.setVariable("self", value: first)
        _ = try await evaluate("peers", in: limited)
        #expect(limited.workUsed == 1 + 2)
        limited.resetWorkUsed()
        _ = try await evaluate("name", in: limited)
        #expect(limited.workUsed == 1 + 1)
    }

    @Test("the duplicate check of contents is charged")
    func contentsDuplicatesCharged() async throws {
        let count = 120
        var node = EClass(name: "Node")
        node.eStructuralFeatures.append(EReference(name: "children", eType: node, upperBound: -1, containment: true))
        var parent = DynamicEObject(eClass: node)
        let children = (0..<count).map { _ in DynamicEObject(eClass: node) }
        parent.eSet("children", value: children.map(\.id))
        let resource = Resource()
        for object in [parent] + children { await resource.add(object) }
        let engine = ECoreExecutionEngine(models: [:])
        await engine.registerResource(resource, alias: "m")
        let unlimited = AQLExecutionContext(executionEngine: engine, options: .standard)
        unlimited.setVariable("parent", value: parent)
        let contents = try await evaluate("parent.eContents()", in: unlimited)
        #expect(AQLValues.elements(of: contents)?.count == count)
        let limited = AQLExecutionContext(
            executionEngine: engine, options: .standard, limits: AQLEvaluationLimits(maximumWork: 2_000))
        limited.setVariable("parent", value: parent)
        #expect(await stopsAtWorkLimit("parent.eContents()", in: limited))
    }

    // MARK: - Substitution and replacement bounds

    @Test("substituting characters that match without advancing ends", arguments: ["\u{AD}", "\u{200B}", "\u{301}", "\u{FEFF}"])
    func substitutionEnds(_ needle: String) async throws {
        let source = "text.substituteAll(needle, 'y')"
        let unlimited = context(maximumWork: nil)
        unlimited.setVariable("text", value: "a\u{AD}b\u{200B}ce\u{301}\u{FEFF}d")
        unlimited.setVariable("needle", value: needle)
        let plain = try await evaluate(source, in: unlimited)
        let limited = context(maximumWork: 10_000)
        limited.setVariable("text", value: "a\u{AD}b\u{200B}ce\u{301}\u{FEFF}d")
        limited.setVariable("needle", value: needle)
        let value = try await evaluate(source, in: limited)
        #expect(value as? String == plain as? String)
    }

    @Test("the replacement bound saturates instead of overflowing")
    func replacementBoundSaturates() {
        let bound = AQLStringServices.replacementBytes(
            templateBytes: 10, references: .max / 2, longestGroup: .max / 2)
        #expect(bound == .max)
        #expect(AQLStringServices.replacementBytes(templateBytes: 4, references: 2, longestGroup: 5) == 4 + 2 * 3 * 5)
    }

    // MARK: - Value depth

    /// An expression that builds a value one level deeper on every step of `closure`, up to
    /// the given depth of its deepest element, which makes the depth of the whole value one
    /// more.
    nonisolated static func deepening(to depth: Int) -> String {
        "Sequence{Sequence{0}}->closure(x | if x->first() < \(depth - 1) then Sequence{Sequence{x->first() + 1, x}} else null endif)"
    }

    /// Whether evaluating an expression stops with the value depth error for a limit.
    private func stopsAtValueDepth(_ source: String, in context: AQLExecutionContext, limit: Int) async -> Bool {
        do {
            _ = try await evaluate(source, in: context)
            return false
        } catch AQLExecutionError.valueDepthLimitExceeded(let maximumValueDepth) {
            return maximumValueDepth == limit
        } catch {
            return false
        }
    }

    @Test("limits have a default value depth")
    func defaultValueDepth() {
        let limits = AQLEvaluationLimits(maximumWork: 10)
        #expect(limits.maximumValueDepth == AQLEvaluationLimits.defaultMaximumValueDepth)
        #expect(AQLEvaluationLimits(maximumWork: 10, maximumValueDepth: 3).maximumValueDepth == 3)
        #expect(limits != AQLEvaluationLimits(maximumWork: 10, maximumValueDepth: 3))
        let message = AQLExecutionError.valueDepthLimitExceeded(maximumValueDepth: 7).localizedDescription
        #expect(message.contains("maximumValueDepth"))
        #expect(message.contains("7"))
    }

    @Test("a value nested more deeply than the limit stops the evaluation")
    func deepValueStops() async throws {
        let depth = AQLEvaluationLimits.defaultMaximumValueDepth
        let within = context(maximumWork: 10_000_000)
        let value = try await evaluate(Self.deepening(to: depth - 1), in: within)
        #expect(AQLValues.elements(of: value)?.count == depth - 2)
        let beyond = context(maximumWork: 10_000_000)
        #expect(await stopsAtValueDepth(Self.deepening(to: depth + 5), in: beyond, limit: depth))
        let unlimited = context(maximumWork: nil)
        let deep = try await evaluate(Self.deepening(to: depth + 5), in: unlimited)
        #expect(AQLValues.elements(of: deep)?.count == depth + 4)
    }

    @Test("each producing operation checks the depth", arguments: [
        "Sequence{Sequence{Sequence{1}}}", "Sequence{Sequence{1}}->including(Sequence{Sequence{1}})",
        "Sequence{1}->collect(i | Sequence{Sequence{Sequence{i}}})", "Sequence{Sequence{1}} + Sequence{Sequence{Sequence{1}}}",
        "Sequence{Sequence{1}}->append(Sequence{Sequence{1}})", "Sequence{Sequence{1}}->prepend(Sequence{Sequence{1}})",
    ])
    func producingOperationsChecked(_ source: String) async throws {
        let limited = AQLExecutionContext(
            options: .standard, limits: AQLEvaluationLimits(maximumWork: 1_000, maximumValueDepth: 2))
        #expect(await stopsAtValueDepth(source, in: limited, limit: 2))
        let unlimited = context(maximumWork: nil)
        _ = try await evaluate(source, in: unlimited)
    }

    @Test("a value depth below one allows no collection", arguments: [0, -1, Int.min])
    func depthBelowOne(_ maximumValueDepth: Int) async throws {
        let limited = AQLExecutionContext(
            options: .standard, limits: AQLEvaluationLimits(maximumWork: 1_000, maximumValueDepth: maximumValueDepth))
        #expect(try await evaluate("'abc'.size() + 1", in: limited) as? Int == 4)
        #expect(await stopsAtValueDepth("Sequence{1}", in: limited, limit: maximumValueDepth))
        #expect(await stopsAtValueDepth("'a b'.tokenize()", in: limited, limit: maximumValueDepth))
    }

    @Test("the depth of a value is measured without recursion and as far as the limit")
    func depthMeasure() {
        var deep: any EcoreValue = "leaf"
        for _ in 0..<500 { deep = EcoreValueArray([deep]) }
        let measured = AQLValueSize.measure(of: deep, limit: .max / 4, depthLimit: 10)
        #expect(measured.depth == 11)
        #expect(AQLValueSize.measure(of: seq(1, seq(2, seq(3)), "x"), limit: 100, depthLimit: 10).depth == 3)
        #expect(AQLValueSize.measure(of: seq(), limit: 100, depthLimit: 10).depth == 1)
        #expect(AQLValueSize.measure(of: "abc", limit: 100, depthLimit: 0).depth == 0)
        #expect(AQLValueSize.measure(of: seq(), limit: 100, depthLimit: 0).depth == 1)
        #expect(AQLValueSize.measure(of: seq(), limit: 100, depthLimit: .max).depth == 1)
        withExtendedLifetime(deep) {}
    }
}
