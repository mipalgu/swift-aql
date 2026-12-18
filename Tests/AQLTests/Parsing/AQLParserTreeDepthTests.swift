//
//  AQLParserTreeDepthTests.swift
//  AQL
//
//  Created by Rene Hexel on 17/12/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import EMFBase
import Testing

@testable import AQL

/// A chain shape whose tree depth grows linearly with its length.
struct ChainShape: Sendable, CustomTestStringConvertible {
    /// The human-readable name of the chain shape.
    let name: String

    /// Builds AQL text whose expression tree has the given depth (at least 1).
    let text: @Sendable (Int) -> String

    /// The expected UTF-8 offset of the token that creates the node at `depth` (depth >= 2).
    let offendingOffset: @Sendable (Int) -> Int

    var testDescription: String { name }

    static let all: [ChainShape] = [
        ChainShape(
            name: "or",
            text: { Array(repeating: "x", count: $0).joined(separator: " or ") },
            offendingOffset: { ($0 - 2) * 5 + 2 }
        ),
        ChainShape(
            name: "xor",
            text: { Array(repeating: "x", count: $0).joined(separator: " xor ") },
            offendingOffset: { ($0 - 2) * 6 + 2 }
        ),
        ChainShape(
            name: "and",
            text: { Array(repeating: "x", count: $0).joined(separator: " and ") },
            offendingOffset: { ($0 - 2) * 6 + 2 }
        ),
        ChainShape(
            name: "comparison",
            text: { Array(repeating: "x", count: $0).joined(separator: "=") },
            offendingOffset: { ($0 - 2) * 2 + 1 }
        ),
        ChainShape(
            name: "addition",
            text: { Array(repeating: "x", count: $0).joined(separator: "+") },
            offendingOffset: { ($0 - 2) * 2 + 1 }
        ),
        ChainShape(
            name: "subtraction",
            text: { Array(repeating: "x", count: $0).joined(separator: "-") },
            offendingOffset: { ($0 - 2) * 2 + 1 }
        ),
        ChainShape(
            name: "multiplication",
            text: { Array(repeating: "x", count: $0).joined(separator: "*") },
            offendingOffset: { ($0 - 2) * 2 + 1 }
        ),
        ChainShape(
            name: "navigation",
            text: { "x" + String(repeating: ".y", count: $0 - 1) },
            offendingOffset: { ($0 - 2) * 2 + 1 }
        ),
        ChainShape(
            name: "dot call",
            text: { "x" + String(repeating: ".f()", count: $0 - 1) },
            offendingOffset: { ($0 - 2) * 4 + 1 }
        ),
        ChainShape(
            name: "arrow collection",
            text: { "x" + String(repeating: "->size()", count: $0 - 1) },
            offendingOffset: { ($0 - 2) * 8 + 1 }
        ),
        ChainShape(
            name: "arrow call",
            text: { "x" + String(repeating: "->asSequence()", count: $0 - 1) },
            offendingOffset: { ($0 - 2) * 14 + 1 }
        ),
        ChainShape(
            name: "negation",
            text: { String(repeating: "not ", count: $0 - 1) + "x" },
            offendingOffset: { ($0 - 2) * 4 }
        ),
        ChainShape(
            name: "unary minus",
            text: { String(repeating: "- ", count: $0 - 1) + "x" },
            offendingOffset: { ($0 - 2) * 2 }
        ),
        ChainShape(
            name: "implication",
            text: { Array(repeating: "x", count: $0).joined(separator: " implies ") },
            offendingOffset: { ($0 - 2) * 10 + 2 }
        ),
    ]
}

@Suite("AQL parser tree depth")
struct AQLParserTreeDepthTests {
    /// The tree depth limit that the documentation calls safe for releasing and describing a
    /// tree on a 512 KiB stack in a build without optimisation.
    static let documentedSafeTreeDepth = 64

    @Test("a parser has no tree depth limit unless given one")
    func noLimitByDefault() {
        #expect(AQLParser().maximumTreeDepth == nil)
        #expect(AQLParser(maximumTreeDepth: 12).maximumTreeDepth == 12)
        let both = AQLParser(maximumNestingDepth: 20, maximumTreeDepth: 64)
        #expect(both.maximumNestingDepth == 20)
        #expect(both.maximumTreeDepth == 64)
    }

    @Test("the documented safe tree depth holds on a cooperative thread", arguments: ChainShape.all)
    func documentedSafeLimit(_ shape: ChainShape) async {
        let depth = Self.documentedSafeTreeDepth
        let withinText = shape.text(depth)
        let beyondText = shape.text(4 * depth)

        await Task.detached(priority: .userInitiated) {
            let parser = AQLParser(maximumTreeDepth: depth)
            let within = parser.parse(withinText)
            #expect(within.expression != nil, "\(within.diagnostics)")
            if let expression = within.expression {
                let described = String(describing: expression)
                #expect(!described.isEmpty)
                let printed = AQLTreePrinter().print(expression)
                #expect(!printed.isEmpty)
            }
            let beyond = parser.parse(beyondText)
            #expect(beyond.expression == nil)
            #expect(beyond.diagnostics.count == 1)
            #expect(beyond.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)
        }.value
    }

    @Test("every chain shape reports exactly when depth exceeds the limit", arguments: ChainShape.all)
    func exactChainBoundary(_ shape: ChainShape) {
        let depth = 12
        let source = shape.text(depth)

        let allowed = AQLParser(maximumTreeDepth: depth).parse(source)
        #expect(allowed.expression != nil, "\(allowed.diagnostics)")
        #expect(allowed.diagnostics.isEmpty)

        let rejected = AQLParser(maximumTreeDepth: depth - 1).parse(source)
        #expect(rejected.expression == nil)
        #expect(rejected.diagnostics.count == 1)
        let diagnostic = rejected.diagnostics.first
        #expect(diagnostic?.severity == .error)
        #expect(diagnostic?.code == AQLDiagnosticCode.treeTooDeep)
        #expect(diagnostic?.message.contains("\(depth - 1)") == true)
        #expect(diagnostic?.range?.start.utf8Offset == shape.offendingOffset(depth))
    }

    @Test("nested combinations report exactly when depth exceeds the limit")
    func nestedCombinationsBoundary() {
        // Call argument inside a navigation chain:
        // a + b has depth 2 -> f(a + b) has depth 3 -> .x has depth 4 -> .y has depth 5.
        let callInNav = "f(a + b).x.y"
        #expect(AQLParser(maximumTreeDepth: 5).parse(callInNav).expression != nil)
        let callInNavRejected = AQLParser(maximumTreeDepth: 4).parse(callInNav)
        #expect(callInNavRejected.expression == nil)
        #expect(callInNavRejected.diagnostics.count == 1)
        #expect(callInNavRejected.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)
        #expect(callInNavRejected.diagnostics.first?.range?.start.utf8Offset == 10)  // second '.'

        // Chain inside a lambda body inside an arrow call:
        // y + y + y has depth 3 -> select(y | ...) has depth 4 -> .z has depth 5.
        let lambdaInNav = "x->select(y | y + y + y).z"
        #expect(AQLParser(maximumTreeDepth: 5).parse(lambdaInNav).expression != nil)
        let lambdaInNavRejected = AQLParser(maximumTreeDepth: 4).parse(lambdaInNav)
        #expect(lambdaInNavRejected.expression == nil)
        #expect(lambdaInNavRejected.diagnostics.count == 1)
        #expect(lambdaInNavRejected.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)
        #expect(lambdaInNavRejected.diagnostics.first?.range?.start.utf8Offset == 24)  // '.' before z

        // Chain inside a let binding and body:
        // a + b + c has depth 3 -> let k = ... in k has depth 4.
        let letExpr = "let k = a + b + c in k"
        #expect(AQLParser(maximumTreeDepth: 4).parse(letExpr).expression != nil)
        let letRejected = AQLParser(maximumTreeDepth: 3).parse(letExpr)
        #expect(letRejected.expression == nil)
        #expect(letRejected.diagnostics.count == 1)
        #expect(letRejected.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)

        // Conditional with deep branch:
        // if x then (a.b.c) else y endif: a.b.c has depth 3 -> if has depth 4.
        let ifExpr = "if x then a.b.c else y endif"
        #expect(AQLParser(maximumTreeDepth: 4).parse(ifExpr).expression != nil)
        let ifRejected = AQLParser(maximumTreeDepth: 3).parse(ifExpr)
        #expect(ifRejected.expression == nil)
        #expect(ifRejected.diagnostics.count == 1)
        #expect(ifRejected.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)

        // Collection literal: Sequence{} has depth 1; Sequence{a + b} has depth 3.
        #expect(AQLParser(maximumTreeDepth: 1).parse("Sequence{}").expression != nil)
        #expect(AQLParser(maximumTreeDepth: 3).parse("Sequence{a + b}").expression != nil)
        let colRejected = AQLParser(maximumTreeDepth: 2).parse("Sequence{a + b}")
        #expect(colRejected.expression == nil)
        #expect(colRejected.diagnostics.count == 1)
        #expect(colRejected.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)

        // Bare call without arguments has depth 1; with one leaf argument has depth 2.
        #expect(AQLParser(maximumTreeDepth: 1).parse("f()").expression != nil)
        #expect(AQLParser(maximumTreeDepth: 2).parse("f(a)").expression != nil)
        let bareCallRejected = AQLParser(maximumTreeDepth: 1).parse("f(a)")
        #expect(bareCallRejected.expression == nil)
        #expect(bareCallRejected.diagnostics.count == 1)
        #expect(bareCallRejected.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)
    }

    @Test("depth is cumulative across nested chains")
    func cumulativeDepthAcrossNesting() {
        let inner = Array(repeating: "x", count: 40).joined(separator: "+")
        let outerNav = "f(\(inner))" + String(repeating: ".y", count: 40)
        let parser = AQLParser(maximumTreeDepth: 64)

        #expect(parser.parse(inner).expression != nil)
        let result = parser.parse(outerNav)
        #expect(result.expression == nil)
        #expect(result.diagnostics.count == 1)
        #expect(result.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)

        let lambdaChain = "x->select(y | \(inner))" + String(repeating: ".z", count: 40)
        let lambdaResult = parser.parse(lambdaChain)
        #expect(lambdaResult.expression == nil)
        #expect(lambdaResult.diagnostics.count == 1)
        #expect(lambdaResult.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)
    }

    @Test("limits below one refuse the first node without trapping", arguments: [0, -1, Int.min])
    func nonPositiveLimits(_ limit: Int) {
        let parser = AQLParser(maximumTreeDepth: limit)
        #expect(parser.maximumTreeDepth == limit)

        for source in ["x", "1", "'a'", "Sequence{}", "f()", "not x", "if x then y else z endif", "let a = 1 in a"] {
            let result = parser.parse(source)
            #expect(result.expression == nil)
            #expect(result.diagnostics.count == 1)
            #expect(result.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)
            #expect(result.diagnostics.first?.range?.start.utf8Offset == 0)
        }
    }

    @Test("Int.max is stored as given and behaves as no limit")
    func intMaxLimit() {
        let parser = AQLParser(maximumTreeDepth: .max)
        #expect(parser.maximumTreeDepth == .max)
        let sum = Array(repeating: "x", count: 100).joined(separator: "+")
        #expect(parser.parse(sum).expression != nil)

        var cursor = AQLTokenCursor(tokens: [])
        cursor.maximumTreeDepth = .max
        #expect(cursor.maximumTreeDepth == .max)
        cursor.maximumTreeDepth = .min
        #expect(cursor.maximumTreeDepth == .min)
        cursor.maximumTreeDepth = -1
        #expect(cursor.maximumTreeDepth == -1)
        cursor.maximumTreeDepth = 0
        #expect(cursor.maximumTreeDepth == 0)
    }

    @Test("both limits work together independently")
    func bothLimitsTogether() {
        let parser = AQLParser(maximumNestingDepth: 8, maximumTreeDepth: 20)

        // Parentheses build no AST node, so nesting limit catches them.
        let deepParens = String(repeating: "(", count: 15) + "x" + String(repeating: ")", count: 15)
        let parensResult = parser.parse(deepParens)
        #expect(parensResult.expression == nil)
        #expect(parensResult.diagnostics.first?.code == AQLDiagnosticCode.nestingTooDeep)

        // A flat chain does not nest, so tree depth limit catches it.
        let longChain = Array(repeating: "x", count: 30).joined(separator: "+")
        let chainResult = parser.parse(longChain)
        #expect(chainResult.expression == nil)
        #expect(chainResult.diagnostics.first?.code == AQLDiagnosticCode.treeTooDeep)

        // Moderate nesting and moderate chain both succeed.
        let ok = "((" + Array(repeating: "x", count: 15).joined(separator: "+") + "))"
        #expect(parser.parse(ok).expression != nil)
    }

    @Test("hosts reading their own tokens get the tree depth limit through the cursor")
    func cursorCarriesTreeDepthLimit() throws {
        let tokens = AQLTokeniser.tokenise("a + b + c + d").tokens
        var cursor = AQLTokenCursor(tokens: tokens)
        #expect(cursor.maximumTreeDepth == nil)
        cursor.maximumTreeDepth = 3
        var delegate = AQLDefaultParserDelegate()
        do {
            _ = try AQLParser.parseExpression(&cursor, delegate: &delegate)
            Issue.record("Expected AQLSyntaxError with treeTooDeep")
        } catch let error as AQLSyntaxError {
            #expect(error.diagnostic.code == AQLDiagnosticCode.treeTooDeep)
        }

        var unlimited = AQLTokenCursor(tokens: tokens)
        let expression = try AQLParser.parseExpression(&unlimited, delegate: &delegate)
        #expect(expression is AQLBinaryExpression)
    }
}
