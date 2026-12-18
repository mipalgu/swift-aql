//
//  AQLParserNestingTests.swift
//  AQL
//
//  Created by Rene Hexel on 17/12/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import EMFBase
import Testing

@testable import AQL

/// A way of nesting one expression inside another.
struct NestingShape: Sendable, CustomTestStringConvertible {
    /// What the shape nests.
    let name: String

    /// Wraps an expression in one more level of nesting.
    let wrap: @Sendable (String) -> String

    var testDescription: String { name }

    /// The text of an expression nested to the given depth (depth 1 is the innermost `x`).
    func text(depth: Int) -> String {
        var text = "x"
        for _ in 1..<depth { text = wrap(text) }
        return text
    }

    static let all: [NestingShape] = [
        NestingShape(name: "brackets") { "(\($0))" },
        NestingShape(name: "collection literals") { "Sequence{\($0)}" },
        NestingShape(name: "call arguments") { "f(\($0))" },
        NestingShape(name: "arrow arguments") { "x->including(\($0))" },
        NestingShape(name: "lambdas") { "x->select(y | \($0))" },
        NestingShape(name: "implicit lambdas") { "x->sortedBy(\($0))" },
        NestingShape(name: "conditionals") { "if \($0) then x else x endif" },
        NestingShape(name: "let expressions") { "let y = \($0) in y" },
        NestingShape(name: "negations") { "not \($0)" },
        NestingShape(name: "unary minus") { "- \($0)" },
        NestingShape(name: "implications") { "x implies \($0)" },
        NestingShape(name: "index arguments") { "x->indexOf(\($0))" },
    ]
}

@Suite("AQL parser nesting")
struct AQLParserNestingTests {
    /// The depth that a parser without a limit must handle in every shape.
    static let moderateDepth = 20

    @Test("the parser without a limit handles moderately deep nesting", arguments: NestingShape.all)
    func moderateNesting(_ shape: NestingShape) {
        let result = AQLParser().parse(shape.text(depth: Self.moderateDepth))
        #expect(result.expression != nil, "\(result.diagnostics)")
    }

    /// The nesting limit that the documentation calls safe on a 512 KiB stack in a build
    /// without optimisation.
    static let documentedSafeDepth = 20

    @Test("the documented safe limit holds on a test thread", arguments: NestingShape.all)
    func documentedSafeLimit(_ shape: NestingShape) {
        let parser = AQLParser(maximumNestingDepth: Self.documentedSafeDepth)
        let within = parser.parse(shape.text(depth: Self.documentedSafeDepth))
        #expect(within.expression != nil, "\(within.diagnostics)")
        let beyond = parser.parse(shape.text(depth: 4 * Self.documentedSafeDepth))
        #expect(beyond.diagnostics.contains { $0.code == AQLDiagnosticCode.nestingTooDeep })
    }

    @Test("a chain within the documented length is released safely")
    func documentedSafeChain() {
        let documentedLength = 4_000
        let longestChain = Array(repeating: "x", count: documentedLength / 2).joined(separator: "+")
        #expect(longestChain.utf8.count < documentedLength)
        #expect(AQLParser().parse(longestChain).expression != nil)
    }

    @Test("a parser has no nesting limit unless given one")
    func noLimitByDefault() {
        #expect(AQLParser().maximumNestingDepth == nil)
        #expect(AQLParser(maximumNestingDepth: 5).maximumNestingDepth == 5)
    }

    @Test("nesting up to the limit parses", arguments: NestingShape.all)
    func nestingWithinLimit(_ shape: NestingShape) {
        let parser = AQLParser(maximumNestingDepth: 12)
        let result = parser.parse(shape.text(depth: 4))
        #expect(result.expression != nil, "\(result.diagnostics)")
    }

    @Test("nesting beyond the limit is reported as a diagnostic", arguments: NestingShape.all)
    func nestingBeyondLimit(_ shape: NestingShape) {
        let parser = AQLParser(maximumNestingDepth: 12)
        let result = parser.parse(shape.text(depth: 20))
        #expect(result.expression == nil)
        #expect(result.diagnostics.contains { $0.code == AQLDiagnosticCode.nestingTooDeep })
        #expect(result.diagnostics.allSatisfy { $0.severity == .error })
        #expect(result.diagnostics.first { $0.code == AQLDiagnosticCode.nestingTooDeep }?.message.contains("12") == true)
    }

    @Test("the depth counts the whole expression as one level")
    func depthCounting() {
        let parser = AQLParser(maximumNestingDepth: 2)
        #expect(parser.parse("a + b * c").expression != nil)
        #expect(parser.parse("(a + b) * c").expression != nil)
        #expect(parser.parse("((a))").expression == nil)
        #expect(AQLParser(maximumNestingDepth: 1).parse("a.b->size() + c").expression != nil)
        #expect(AQLParser(maximumNestingDepth: 1).parse("f(a)").expression == nil)
    }

    @Test("chains of binary operators and of navigations do not nest")
    func chainsDoNotNest() {
        let terms = 2_000
        let parser = AQLParser(maximumNestingDepth: 1)
        let sum = Array(repeating: "x", count: terms).joined(separator: "\n+ ")
        #expect(parser.parse(sum).expression != nil)
        let conjunction = Array(repeating: "x", count: terms).joined(separator: "\nand ")
        #expect(parser.parse(conjunction).expression != nil)
        let navigation = "x" + String(repeating: "\n.y", count: terms)
        #expect(parser.parse(navigation).expression != nil)
        let arrows = "x" + String(repeating: "\n->size()", count: terms)
        #expect(parser.parse(arrows).expression != nil)
    }

    @Test("nested type names count towards the limit")
    func nestedTypeNames() {
        let type = String(repeating: "Sequence(", count: 30) + "String" + String(repeating: ")", count: 30)
        let source = "x->select(y : \(type) | y)"
        #expect(AQLParser().parse(source).expression != nil)
        let result = AQLParser(maximumNestingDepth: 12).parse(source)
        #expect(result.diagnostics.contains { $0.code == AQLDiagnosticCode.nestingTooDeep })
    }

    @Test("very deep nesting beyond the limit is reported without exhausting the stack")
    func veryDeepNesting() {
        let depth = 1_000
        let source = String(repeating: "(", count: depth) + "x" + String(repeating: ")", count: depth)
        let result = AQLParser(maximumNestingDepth: 16).parse(source)
        #expect(result.expression == nil)
        #expect(result.diagnostics.contains { $0.code == AQLDiagnosticCode.nestingTooDeep })
    }

    @Test("an unclosed deep nesting is reported as too deep, not as an unexpected end")
    func unclosedDeepNesting() {
        let result = AQLParser(maximumNestingDepth: 10).parse(String(repeating: "(", count: 50))
        #expect(result.diagnostics.contains { $0.code == AQLDiagnosticCode.nestingTooDeep })
    }

    @Test("hosts reading their own tokens get the limit through the cursor")
    func cursorCarriesLimit() throws {
        let tokens = AQLTokeniser.tokenise("((((x))))").tokens
        var cursor = AQLTokenCursor(tokens: tokens)
        #expect(cursor.maximumNestingDepth == nil)
        cursor.maximumNestingDepth = 3
        var delegate = AQLDefaultParserDelegate()
        #expect(throws: AQLSyntaxError.self) {
            _ = try AQLParser.parseExpression(&cursor, delegate: &delegate)
        }
        var unlimited = AQLTokenCursor(tokens: tokens)
        let expression = try AQLParser.parseExpression(&unlimited, delegate: &delegate)
        #expect(expression is AQLVariableExpression)
    }

    @Test("the cursor keeps its depths and nesting limit apart, clamped to their ranges")
    func cursorDepthPacking() {
        var cursor = AQLTokenCursor(tokens: [], implicitReceiverDepth: -3)
        #expect(cursor.implicitReceiverDepth == -3)
        #expect(cursor.typeArgumentDepth == 0)
        #expect(cursor.maximumNestingDepth == nil)
        #expect(cursor.nestingDepth == 0)
        cursor.typeArgumentDepth = 7
        cursor.maximumNestingDepth = 11
        cursor.nestingDepth = 5
        #expect(cursor.implicitReceiverDepth == -3)
        #expect(cursor.typeArgumentDepth == 7)
        #expect(cursor.maximumNestingDepth == 11)
        #expect(cursor.nestingDepth == 5)
        cursor.implicitReceiverDepth = .max
        cursor.typeArgumentDepth = .min
        #expect(cursor.implicitReceiverDepth == Int(Int32.max))
        #expect(cursor.typeArgumentDepth == Int(Int32.min))
        #expect(cursor.maximumNestingDepth == 11)
        #expect(cursor.nestingDepth == 5)
        cursor.implicitReceiverDepth = .min
        cursor.typeArgumentDepth = .max
        #expect(cursor.implicitReceiverDepth == Int(Int32.min))
        #expect(cursor.typeArgumentDepth == Int(Int32.max))
        cursor.maximumNestingDepth = -4
        #expect(cursor.maximumNestingDepth == 0)
        cursor.maximumNestingDepth = .max
        #expect(cursor.maximumNestingDepth == Int(clamping: UInt32.max - 1))
        cursor.nestingDepth = .max
        #expect(cursor.nestingDepth == Int(clamping: UInt32.max))
        #expect(cursor.maximumNestingDepth == Int(clamping: UInt32.max - 1))
        cursor.maximumNestingDepth = nil
        #expect(cursor.maximumNestingDepth == nil)
        #expect(!cursor.limitsNesting)
        #expect(cursor.nestingDepth == Int(clamping: UInt32.max))
        #expect(cursor.implicitReceiverDepth == Int(Int32.min))
        #expect(cursor.typeArgumentDepth == Int(Int32.max))
        cursor.implicitReceiverDepth += 1
        #expect(cursor.implicitReceiverDepth == Int(Int32.min) + 1)
    }

    @Test("expressions parse with the most extreme depths a host can give the cursor", arguments: [Int.max, Int.min])
    func extremeCursorDepths(_ depth: Int) throws {
        let source = "x->select(y | y.oclIsKindOf(ecore::EClass))->sortedBy(name)->collect(oclAsType(ecore::EClass))"
        var cursor = AQLTokenCursor(tokens: AQLTokeniser.tokenise(source).tokens, implicitReceiverDepth: depth)
        cursor.typeArgumentDepth = depth
        cursor.maximumNestingDepth = .max
        var delegate = AQLDefaultParserDelegate()
        let expression = try AQLParser.parseExpression(&cursor, delegate: &delegate)
        #expect(expression is AQLCollectionExpression)
        #expect(cursor.currentKind == .eof)
        #expect((Int(Int32.min)...Int(Int32.max)).contains(cursor.implicitReceiverDepth))
        #expect((Int(Int32.min)...Int(Int32.max)).contains(cursor.typeArgumentDepth))
        #expect(cursor.nestingDepth == 0)
    }

    @Test("depths of the cursor change within the range of Int32 at its ends")
    func cursorDepthChangesAtTheEnds() {
        var cursor = AQLTokenCursor(tokens: [], implicitReceiverDepth: .max)
        cursor.typeArgumentDepth = .min
        cursor.changeImplicitReceiverDepth(by: 1)
        cursor.changeTypeArgumentDepth(by: -1)
        #expect(cursor.implicitReceiverDepth == Int(Int32.max))
        #expect(cursor.typeArgumentDepth == Int(Int32.min))
        cursor.changeImplicitReceiverDepth(by: -1)
        cursor.changeTypeArgumentDepth(by: 1)
        #expect(cursor.implicitReceiverDepth == Int(Int32.max) - 1)
        #expect(cursor.typeArgumentDepth == Int(Int32.min) + 1)
        cursor.implicitReceiverDepth = .min
        cursor.changeImplicitReceiverDepth(by: -1)
        #expect(cursor.implicitReceiverDepth == Int(Int32.min))
    }
}
