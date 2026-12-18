//
//  AQLTreePrinter.swift
//  AQL
//
//  Created by Rene Hexel on 5/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//

import ECore
import EMFBase

/// Prints an AQL expression tree as one deterministic line.
///
/// Every node prints as `kind(field, field, ...)` with children nested in the same form, so
/// two trees print identically exactly when they have the same shape, operators, names and
/// literal values. Host packages supply a hook for the node types that only they know.
public struct AQLTreePrinter: Sendable {

    /// Prints a node that the printer does not know itself.
    ///
    /// The hook receives the node and the printer (to print children) and returns `nil` for
    /// nodes it does not know either.
    public typealias Hook = @Sendable (any AQLExpression, AQLTreePrinter) -> String?

    /// The hook for host-specific node types.
    public let hook: Hook?

    /// Creates a printer.
    ///
    /// - Parameter hook: The hook for host-specific node types, if any.
    public init(hook: Hook? = nil) {
        self.hook = hook
    }

    /// Prints an optional child, using `-` for none.
    public func optional(_ expression: (any AQLExpression)?) -> String {
        expression.map { print($0) } ?? "-"
    }

    /// Prints a list of children.
    public func list(_ expressions: [any AQLExpression]) -> String {
        "[" + expressions.map { print($0) }.joined(separator: ", ") + "]"
    }

    /// Quotes a string with the characters that would hide structure escaped.
    public func quoted(_ text: String) -> String {
        var result = "\""
        for character in text {
            switch character {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default: result.append(character)
            }
        }
        return result + "\""
    }

    /// Prints a literal value with its type.
    public func literal(_ value: (any EcoreValue)?) -> String {
        switch value {
        case nil: return "null"
        case let text as String: return "string(\(quoted(text)))"
        case let flag as Bool: return "bool(\(flag))"
        case let number as Int: return "int(\(number))"
        case let number as Double: return "real(\(number))"
        case let other?: return "value(\(type(of: other)), \(other))"
        }
    }

    /// An item pending emission in ``print(_:)``.
    private enum WorkItem {
        /// Literal text to append directly to the output.
        case text(String)
        /// An expression node to expand.
        case expression(any AQLExpression)
    }

    /// Pushes an optional child expression onto the work list, or `-` when absent.
    private func pushOptional(_ expression: (any AQLExpression)?, onto stack: inout [WorkItem]) {
        if let expression {
            stack.append(.expression(expression))
        } else {
            stack.append(.text("-"))
        }
    }

    /// Pushes a bracketed comma-separated list of child expressions onto the work list.
    private func pushList(_ expressions: [any AQLExpression], onto stack: inout [WorkItem]) {
        stack.append(.text("]"))
        for index in expressions.indices.reversed() {
            stack.append(.expression(expressions[index]))
            if index > expressions.startIndex {
                stack.append(.text(", "))
            }
        }
        stack.append(.text("["))
    }

    /// Prints an expression tree.
    ///
    /// - Parameter expression: The root of the tree.
    /// - Returns: The tree on one line.
    public func print(_ expression: any AQLExpression) -> String {
        var output = ""
        var stack: [WorkItem] = [.expression(expression)]
        while let item = stack.popLast() {
            switch item {
            case .text(let piece):
                output += piece
            case .expression(let current):
                switch current {
                case let node as AQLVariableExpression:
                    output += "var(\(node.name))"
                case let node as AQLNavigationExpression:
                    output += "nav("
                    stack.append(.text(", \(node.property), nullSafe: \(node.isNullSafe))"))
                    stack.append(.expression(node.source))
                case let node as AQLLiteralExpression:
                    output += "lit(\(literal(node.value)))"
                case let node as AQLStringInterpolationExpression:
                    output += "interpolation(parts: \(node.parts.count))"
                case let node as AQLCallExpression:
                    output += "call("
                    stack.append(.text(")"))
                    pushList(node.arguments, onto: &stack)
                    stack.append(.text(", \(node.methodName), arrow: \(node.usesArrow), args: "))
                    pushOptional(node.source, onto: &stack)
                case let node as AQLCollectionExpression:
                    output += "collection(\(node.operation.rawValue), "
                    stack.append(.text(")"))
                    pushOptional(node.body, onto: &stack)
                    stack.append(.text(", iterator: \(node.iterator ?? "-"), body: "))
                    stack.append(.expression(node.source))
                case let node as AQLBinaryExpression:
                    output += "binary(\(node.op.rawValue), "
                    stack.append(.text(")"))
                    stack.append(.expression(node.right))
                    stack.append(.text(", "))
                    stack.append(.expression(node.left))
                case let node as AQLUnaryExpression:
                    output += "unary(\(node.op.rawValue), "
                    stack.append(.text(")"))
                    stack.append(.expression(node.operand))
                case let node as AQLConditionalExpression:
                    output += "if("
                    stack.append(.text(")"))
                    stack.append(.expression(node.elseExpression))
                    stack.append(.text(", "))
                    stack.append(.expression(node.thenExpression))
                    stack.append(.text(", "))
                    stack.append(.expression(node.condition))
                case let node as AQLLetExpression:
                    output += "let(["
                    stack.append(.text(")"))
                    stack.append(.expression(node.body))
                    stack.append(.text("], "))
                    for index in node.bindings.indices.reversed() {
                        stack.append(.expression(node.bindings[index].1))
                        stack.append(.text("\(node.bindings[index].0)="))
                        if index > node.bindings.startIndex {
                            stack.append(.text(", "))
                        }
                    }
                case let node as AQLLambdaExpression:
                    output += "lambda(\(node.iterators.joined(separator: ",")), "
                    stack.append(.text(")"))
                    stack.append(.expression(node.body))
                case let node as AQLCollectionLiteralExpression:
                    output += "literalCollection(\(node.kind.rawValue), "
                    stack.append(.text(")"))
                    pushList(node.elements, onto: &stack)
                case let node as AQLEnumLiteralExpression:
                    output += "enum(\(node.packageName ?? "-"), \(node.enumName), \(node.literal))"
                case let node as AQLTypeLiteralExpression:
                    output += "type(\(node.packageName ?? "-"), \(node.typeName))"
                default:
                    output += hook?(current, self) ?? "unknown(\(type(of: current)))"
                }
            }
        }
        return output
    }
}
