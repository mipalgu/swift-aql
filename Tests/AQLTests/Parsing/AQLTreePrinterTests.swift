//
//  AQLTreePrinterTests.swift
//  AQL
//
//  Created by Rene Hexel on 17/12/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Testing

@testable import AQL

/// Defines the expected text of an AQL expression tree for comparison tests.
private struct ReferenceTreePrinter: Sendable {
    let hook: AQLTreePrinter.Hook?

    init(hook: AQLTreePrinter.Hook? = nil) {
        self.hook = hook
    }

    func optional(_ expression: (any AQLExpression)?) -> String {
        expression.map { print($0) } ?? "-"
    }

    func list(_ expressions: [any AQLExpression]) -> String {
        "[" + expressions.map { print($0) }.joined(separator: ", ") + "]"
    }

    func print(_ expression: any AQLExpression) -> String {
        let base = AQLTreePrinter(hook: hook)
        switch expression {
        case let node as AQLVariableExpression:
            return "var(\(node.name))"
        case let node as AQLNavigationExpression:
            return "nav(\(print(node.source)), \(node.property), nullSafe: \(node.isNullSafe))"
        case let node as AQLLiteralExpression:
            return "lit(\(base.literal(node.value)))"
        case let node as AQLStringInterpolationExpression:
            return "interpolation(parts: \(node.parts.count))"
        case let node as AQLCallExpression:
            return "call(\(optional(node.source)), \(node.methodName), arrow: \(node.usesArrow), "
                + "args: \(list(node.arguments)))"
        case let node as AQLCollectionExpression:
            return "collection(\(node.operation.rawValue), \(print(node.source)), "
                + "iterator: \(node.iterator ?? "-"), body: \(optional(node.body)))"
        case let node as AQLBinaryExpression:
            return "binary(\(node.op.rawValue), \(print(node.left)), \(print(node.right)))"
        case let node as AQLUnaryExpression:
            return "unary(\(node.op.rawValue), \(print(node.operand)))"
        case let node as AQLConditionalExpression:
            return "if(\(print(node.condition)), \(print(node.thenExpression)), "
                + "\(print(node.elseExpression)))"
        case let node as AQLLetExpression:
            let bindings = node.bindings.map { "\($0.0)=\(print($0.1))" }.joined(separator: ", ")
            return "let([\(bindings)], \(print(node.body)))"
        case let node as AQLLambdaExpression:
            return "lambda(\(node.iterators.joined(separator: ",")), \(print(node.body)))"
        case let node as AQLCollectionLiteralExpression:
            return "literalCollection(\(node.kind.rawValue), \(list(node.elements)))"
        case let node as AQLEnumLiteralExpression:
            return "enum(\(node.packageName ?? "-"), \(node.enumName), \(node.literal))"
        case let node as AQLTypeLiteralExpression:
            return "type(\(node.packageName ?? "-"), \(node.typeName))"
        default:
            return hook?(expression, base) ?? "unknown(\(type(of: expression)))"
        }
    }
}

/// A custom host expression used to verify printer hooks.
private struct CustomHostExpression: AQLExpression {
    let label: String
    let child: any AQLExpression

    @MainActor
    func evaluate(in context: AQLExecutionContext) async throws -> (any EcoreValue)? { nil }
}

@Suite("AQL tree printer")
struct AQLTreePrinterTests {
    @Test("prints every node kind and operator identically to the reference")
    func matchesReferenceAcrossAllNodeKinds() {
        let leafX = AQLVariableExpression(name: "x")
        let leafY = AQLVariableExpression(name: "y")

        var trees: [any AQLExpression] = [
            leafX,
            AQLLiteralExpression(value: nil),
            AQLLiteralExpression(value: "hello \"world\"\n\t\r\\"),
            AQLLiteralExpression(value: true),
            AQLLiteralExpression(value: 42),
            AQLLiteralExpression(value: 3.5),
            AQLNavigationExpression(source: leafX, property: "name", isNullSafe: true),
            AQLNavigationExpression(source: leafX, property: "name", isNullSafe: false),
            AQLStringInterpolationExpression(parts: [
                .init(literal: "a", expression: leafX),
                .init(literal: "b"),
            ]),
            AQLCallExpression(source: nil, methodName: "f", arguments: [], usesArrow: false),
            AQLCallExpression(source: leafX, methodName: "g", arguments: [leafY], usesArrow: false),
            AQLCallExpression(source: leafX, methodName: "h", arguments: [leafX, leafY], usesArrow: true),
            AQLCollectionExpression(source: leafX, operation: .size),
            AQLCollectionExpression(source: leafX, operation: .indexOf, body: leafY),
            AQLCollectionExpression(source: leafX, operation: .select, iterator: "e", body: leafY),
            AQLConditionalExpression(condition: leafX, thenExpression: leafY, elseExpression: leafX),
            AQLLetExpression(bindings: [("a", leafX)], body: leafY),
            AQLLetExpression(bindings: [("a", leafX), ("b", leafY)], body: leafX),
            AQLLambdaExpression(iterator: "e", body: leafX),
            AQLLambdaExpression(iterators: ["a", "b"], body: leafY),
            AQLCollectionLiteralExpression(kind: .sequence, elements: []),
            AQLCollectionLiteralExpression(kind: .orderedSet, elements: [leafX, leafY]),
            AQLEnumLiteralExpression(packageName: nil, enumName: "Color", literal: "red"),
            AQLEnumLiteralExpression(packageName: "pkg", enumName: "Color", literal: "blue"),
            AQLTypeLiteralExpression(packageName: nil, typeName: "String"),
            AQLTypeLiteralExpression(packageName: "ecore", typeName: "EClass"),
            CustomHostExpression(label: "host", child: leafX),
        ]

        for op in AQLBinaryExpression.Operator.allCases {
            trees.append(AQLBinaryExpression(left: leafX, op: op, right: leafY))
        }
        for op in AQLUnaryExpression.Operator.allCases {
            trees.append(AQLUnaryExpression(op: op, operand: leafX))
        }

        // Nested combination of let, if, lambda, collection literal and calls.
        let nestedSource =
            "let a = Sequence{1, 2}->select(e | if e > 1 then e.toString() else '0' endif), b = a->size() in b + 1"
        if let parsed = AQLParser().parse(nestedSource).expression {
            trees.append(parsed)
        }

        let hook: AQLTreePrinter.Hook = { expr, printer in
            guard let custom = expr as? CustomHostExpression else { return nil }
            return "custom(\(custom.label), \(printer.print(custom.child)))"
        }

        let printer = AQLTreePrinter(hook: hook)
        let reference = ReferenceTreePrinter(hook: hook)
        for tree in trees {
            #expect(printer.print(tree) == reference.print(tree))
        }

        let plainPrinter = AQLTreePrinter()
        let plainReference = ReferenceTreePrinter()
        #expect(
            plainPrinter.print(CustomHostExpression(label: "host", child: leafX))
                == plainReference.print(CustomHostExpression(label: "host", child: leafX)))
    }

    @Test("matches the reference for every chain shape at lengths 1, 2, 3 and 50", arguments: ChainShape.all)
    func matchesReferenceForChains(_ shape: ChainShape) {
        let printer = AQLTreePrinter()
        let reference = ReferenceTreePrinter()
        for length in [1, 2, 3, 50] {
            let result = AQLParser().parse(shape.text(length))
            let expression = try? #require(result.expression, "\(result.diagnostics)")
            if let expression {
                #expect(printer.print(expression) == reference.print(expression))
            }
        }
    }

    @Test("prints chains of 1,000 terms on a cooperative thread without overflowing the stack")
    func deepChainsOnCooperativeThread() async {
        let terms = 1_000

        // Left-leaning chains are parsed directly with AQLParser.
        let parsedShapes: [(String, String, String)] = [
            (
                "or",
                Array(repeating: "x", count: terms).joined(separator: " or "),
                String(repeating: "binary(or, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", var(x))", count: terms - 1)
            ),
            (
                "xor",
                Array(repeating: "x", count: terms).joined(separator: " xor "),
                String(repeating: "binary(xor, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", var(x))", count: terms - 1)
            ),
            (
                "and",
                Array(repeating: "x", count: terms).joined(separator: " and "),
                String(repeating: "binary(and, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", var(x))", count: terms - 1)
            ),
            (
                "comparison",
                Array(repeating: "x", count: terms).joined(separator: "="),
                String(repeating: "binary(=, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", var(x))", count: terms - 1)
            ),
            (
                "addition",
                Array(repeating: "x", count: terms).joined(separator: "+"),
                String(repeating: "binary(+, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", var(x))", count: terms - 1)
            ),
            (
                "subtraction",
                Array(repeating: "x", count: terms).joined(separator: "-"),
                String(repeating: "binary(-, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", var(x))", count: terms - 1)
            ),
            (
                "multiplication",
                Array(repeating: "x", count: terms).joined(separator: "*"),
                String(repeating: "binary(*, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", var(x))", count: terms - 1)
            ),
            (
                "navigation",
                "x" + String(repeating: ".y", count: terms - 1),
                String(repeating: "nav(", count: terms - 1) + "var(x)"
                    + String(repeating: ", y, nullSafe: true)", count: terms - 1)
            ),
            (
                "dot call",
                "x" + String(repeating: ".f()", count: terms - 1),
                String(repeating: "call(", count: terms - 1) + "var(x)"
                    + String(repeating: ", f, arrow: false, args: [])", count: terms - 1)
            ),
            (
                "arrow collection",
                "x" + String(repeating: "->size()", count: terms - 1),
                String(repeating: "collection(size, ", count: terms - 1) + "var(x)"
                    + String(repeating: ", iterator: -, body: -)", count: terms - 1)
            ),
            (
                "arrow call",
                "x" + String(repeating: "->asSequence()", count: terms - 1),
                String(repeating: "call(", count: terms - 1) + "var(x)"
                    + String(repeating: ", asSequence, arrow: true, args: [])", count: terms - 1)
            ),
        ]

        // Right-leaning shapes (not, unary -, implies) recurse in the parser at depth ~350 in
        // debug builds, so construct their 1,000-term trees iteratively to test printing safely.
        let builtShapes: [(String, @Sendable (Int) -> any AQLExpression, String)] = [
            (
                "negation",
                { n in
                    var e: any AQLExpression = AQLVariableExpression(name: "x")
                    for _ in 1..<n { e = AQLUnaryExpression(op: .not, operand: e) }
                    return e
                },
                String(repeating: "unary(not, ", count: terms - 1) + "var(x)"
                    + String(repeating: ")", count: terms - 1)
            ),
            (
                "unary minus",
                { n in
                    var e: any AQLExpression = AQLVariableExpression(name: "x")
                    for _ in 1..<n { e = AQLUnaryExpression(op: .negate, operand: e) }
                    return e
                },
                String(repeating: "unary(-, ", count: terms - 1) + "var(x)"
                    + String(repeating: ")", count: terms - 1)
            ),
            (
                "implication",
                { n in
                    var e: any AQLExpression = AQLVariableExpression(name: "x")
                    for _ in 1..<n {
                        e = AQLBinaryExpression(left: AQLVariableExpression(name: "x"), op: .implies, right: e)
                    }
                    return e
                },
                String(repeating: "binary(implies, var(x), ", count: terms - 1) + "var(x)"
                    + String(repeating: ")", count: terms - 1)
            ),
        ]

        await Task.detached(priority: .userInitiated) {
            let parser = AQLParser()
            let printer = AQLTreePrinter()
            for (name, source, expected) in parsedShapes {
                let parsed = parser.parse(source)
                guard let tree = parsed.expression else {
                    Issue.record("Failed to parse \(name): \(parsed.diagnostics)")
                    continue
                }
                #expect(printer.print(tree) == expected, "mismatch for \(name)")
            }
            for (name, build, expected) in builtShapes {
                let tree = build(terms)
                #expect(printer.print(tree) == expected, "mismatch for \(name)")
            }
        }.value
    }
}
