//
//  AQLGrammar.swift
//  AQL
//
//  Created by Rene Hexel on 5/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//

import EMFBase

/// The recursive descent grammar of AQL expressions.
///
/// From loosest to tightest binding the levels are `implies` (right associative), `or` and
/// `xor`, `and`, comparison, additive, multiplicative, unary `not` and `-`, and finally
/// navigation (`.`, `->`, calls) over primary expressions.
struct AQLGrammar<Delegate: AQLParserDelegate> {

    /// The tokens, the position in them, and the context of the expression.
    var cursor: AQLTokenCursor

    /// The host hooks.
    var delegate: Delegate

    /// The tree depth of the expression most recently returned by a grammar rule.
    var lastDepth = 0

    // MARK: - Errors and helpers

    /// Builds the error for a problem at the current token.
    ///
    /// - Parameter message: What is wrong.
    func error(_ message: String) -> AQLSyntaxError {
        cursor.syntaxError(message)
    }

    /// Enters one more level of nesting.
    ///
    /// Every call is paired with a call of ``leaveNesting()`` once the nested part is read.
    ///
    /// - Throws: ``AQLSyntaxError`` with the code ``AQLDiagnosticCode/nestingTooDeep`` if the
    ///   level would exceed the ``AQLTokenCursor/maximumNestingDepth`` of the cursor; the
    ///   level is then not entered.
    @inline(never)
    mutating func enterNesting() throws {
        guard let maximum = cursor.maximumNestingDepth, cursor.nestingDepth >= maximum else {
            cursor.nestingDepth += 1
            return
        }
        throw AQLSyntaxError(
            SourceDiagnostic(
                severity: .error, code: AQLDiagnosticCode.nestingTooDeep,
                message: "Expressions are nested more deeply than the limit of \(maximum)",
                range: cursor.errorRange))
    }

    /// Leaves a level of nesting entered with ``enterNesting()``.
    mutating func leaveNesting() {
        cursor.nestingDepth -= 1
    }

    /// Checks that a node whose deepest child has depth `childDepth` (0 for a leaf) stays within
    /// ``AQLTokenCursor/maximumTreeDepth``, and returns the depth of the new node.
    ///
    /// - Parameters:
    ///   - childDepth: The greatest depth among the node's child expressions, or 0 for a leaf.
    ///   - tokenPosition: The index of the token that would create the node.
    /// - Returns: The depth of the new node (`childDepth + 1`).
    /// - Throws: ``AQLSyntaxError`` with ``AQLDiagnosticCode/treeTooDeep`` if constructing the
    ///   node would exceed the limit.
    @inline(never)
    private func nodeDepth(maxChildDepth childDepth: Int, atPosition tokenPosition: Int) throws -> Int {
        if let maximum = cursor.maximumTreeDepth {
            let combined =
                cursor.enclosingTreeDepth > Int.max - childDepth
                ? Int.max
                : cursor.enclosingTreeDepth + childDepth
            if combined >= maximum {
                let range =
                    tokenPosition >= 0 && tokenPosition < cursor.tokens.count
                    ? cursor.tokens[tokenPosition].range
                    : cursor.errorRange
                throw AQLSyntaxError(
                    SourceDiagnostic(
                        severity: .error, code: AQLDiagnosticCode.treeTooDeep,
                        message: "Expression tree is deeper than the limit of \(maximum)",
                        range: range))
            }
        }
        return childDepth == Int.max ? Int.max : childDepth + 1
    }

    /// Consumes a token of the given kind.
    mutating func expect(_ kind: AQLTokenKind) throws {
        try cursor.expect(kind)
    }

    /// Consumes the given keyword.
    mutating func expectKeyword(_ keyword: String) throws {
        guard case .keyword(keyword) = cursor.currentKind else {
            throw error("Expected keyword '\(keyword)' but found \(cursor.currentKind)")
        }
        cursor.advance()
    }

    // MARK: - Names and types

    /// Parses one identifier, accepting keywords as names.
    ///
    /// - Parameter description: What the name denotes, for error messages.
    mutating func parseNameSegment(describing description: String) throws -> String {
        switch cursor.currentKind {
        case .identifier(let name), .keyword(let name):
            cursor.advance()
            return name
        default:
            throw error("Expected \(description)")
        }
    }

    /// Parses a name made of segments separated by `::`.
    ///
    /// - Parameter description: What the name denotes, for error messages.
    mutating func parseQualifiedName(describing description: String) throws -> String {
        var segments = [try parseNameSegment(describing: description)]
        while cursor.currentKind == .doubleColon {
            cursor.advance()
            segments.append(try parseNameSegment(describing: description))
        }
        return segments.joined(separator: AQLSyntax.packageSeparator)
    }

    /// Parses a type name such as `String`, `ecore::EClass`, or `Sequence(EClass)`.
    mutating func parseTypeName() throws -> String {
        var name = try parseQualifiedName(describing: "type name")
        if cursor.currentKind == .leftParen {
            cursor.advance()
            var arguments = [!cursor.limitsNesting ? try parseTypeName() : try parseNestedTypeName()]
            while cursor.currentKind == .comma {
                cursor.advance()
                arguments.append(!cursor.limitsNesting ? try parseTypeName() : try parseNestedTypeName())
            }
            try expect(.rightParen)
            name += "(" + arguments.joined(separator: ", ") + ")"
        }
        return name
    }

    /// Parses a type name one level of nesting deeper.
    @inline(never)
    private mutating func parseNestedTypeName() throws -> String {
        try enterNesting()
        defer { leaveNesting() }
        return try parseTypeName()
    }

    // MARK: - Operators

    /// Parses an expression.
    ///
    /// The expression is one level of nesting deeper than the one that contains it.
    mutating func parseExpression() throws -> any AQLExpression {
        !cursor.limitsNesting ? try parseImplies() : try parseNestedExpression()
    }

    /// Parses an expression one level of nesting deeper.
    @inline(never)
    private mutating func parseNestedExpression() throws -> any AQLExpression {
        try enterNesting()
        defer { leaveNesting() }
        return try parseImplies()
    }

    /// Parses the right operand of `implies` one level of nesting deeper.
    @inline(never)
    private mutating func parseNestedImplies() throws -> any AQLExpression {
        try enterNesting()
        defer { leaveNesting() }
        return try parseImplies()
    }

    /// Parses the operand of a unary operator one level of nesting deeper.
    @inline(never)
    private mutating func parseNestedUnary() throws -> any AQLExpression {
        try enterNesting()
        defer { leaveNesting() }
        return try parseUnary()
    }

    /// Parses `implies`, the loosest binding operator, which associates to the right.
    private mutating func parseImplies() throws -> any AQLExpression {
        let start = cursor.startPosition
        let left = try parseLogicalOr()
        guard case .keyword(AQLSyntax.impliesKeyword) = cursor.currentKind else { return left }
        let leftDepth = lastDepth
        let opPos = cursor.position
        if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: leftDepth, atPosition: opPos) }
        cursor.advance()
        cursor.enclosingTreeDepth += 1
        let right = !cursor.limitsNesting ? try parseImplies() : try parseNestedImplies()
        cursor.enclosingTreeDepth -= 1
        lastDepth = try nodeDepth(maxChildDepth: Swift.max(leftDepth, lastDepth), atPosition: opPos)
        return AQLBinaryExpression(left: left, op: .implies, right: right, origin: cursor.origin(from: start))
    }

    private mutating func parseLogicalOr() throws -> any AQLExpression {
        let start = cursor.startPosition
        var left = try parseLogicalAnd()
        var leftDepth = lastDepth
        while true {
            let op: AQLBinaryExpression.Operator
            switch cursor.currentKind {
            case .keyword(AQLSyntax.orKeyword): op = .or
            case .keyword(AQLSyntax.xorKeyword): op = .xor
            default:
                lastDepth = leftDepth
                return left
            }
            let opPos = cursor.position
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: leftDepth, atPosition: opPos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let right = try parseLogicalAnd()
            cursor.enclosingTreeDepth -= 1
            leftDepth = try nodeDepth(maxChildDepth: Swift.max(leftDepth, lastDepth), atPosition: opPos)
            left = AQLBinaryExpression(left: left, op: op, right: right, origin: cursor.origin(from: start))
        }
    }

    private mutating func parseLogicalAnd() throws -> any AQLExpression {
        let start = cursor.startPosition
        var left = try parseComparison()
        var leftDepth = lastDepth
        while case .keyword(AQLSyntax.andKeyword) = cursor.currentKind {
            let opPos = cursor.position
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: leftDepth, atPosition: opPos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let right = try parseComparison()
            cursor.enclosingTreeDepth -= 1
            leftDepth = try nodeDepth(maxChildDepth: Swift.max(leftDepth, lastDepth), atPosition: opPos)
            left = AQLBinaryExpression(left: left, op: .and, right: right, origin: cursor.origin(from: start))
        }
        lastDepth = leftDepth
        return left
    }

    private mutating func parseComparison() throws -> any AQLExpression {
        let start = cursor.startPosition
        var left = try parseAdditive()
        var leftDepth = lastDepth
        while let op = comparisonOperator() {
            let opPos = cursor.position
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: leftDepth, atPosition: opPos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let right = try parseAdditive()
            cursor.enclosingTreeDepth -= 1
            leftDepth = try nodeDepth(maxChildDepth: Swift.max(leftDepth, lastDepth), atPosition: opPos)
            left = AQLBinaryExpression(left: left, op: op, right: right, origin: cursor.origin(from: start))
        }
        lastDepth = leftDepth
        return left
    }

    /// The comparison operator at the current token, if any.
    private func comparisonOperator() -> AQLBinaryExpression.Operator? {
        guard case .operator(let text) = cursor.currentKind else { return nil }
        switch text {
        case AQLSyntax.equals: return .equals
        case AQLSyntax.notEquals: return .notEquals
        case AQLSyntax.lessThan: return .lessThan
        case AQLSyntax.greaterThan: return .greaterThan
        case AQLSyntax.lessOrEqual: return .lessOrEqual
        case AQLSyntax.greaterOrEqual: return .greaterOrEqual
        default: return nil
        }
    }

    private mutating func parseAdditive() throws -> any AQLExpression {
        let start = cursor.startPosition
        var left = try parseMultiplicative()
        var leftDepth = lastDepth
        while true {
            let op: AQLBinaryExpression.Operator
            switch cursor.currentKind {
            case .operator(AQLSyntax.plus): op = .add
            case .operator(AQLSyntax.minus): op = .subtract
            default:
                lastDepth = leftDepth
                return left
            }
            let opPos = cursor.position
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: leftDepth, atPosition: opPos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let right = try parseMultiplicative()
            cursor.enclosingTreeDepth -= 1
            leftDepth = try nodeDepth(maxChildDepth: Swift.max(leftDepth, lastDepth), atPosition: opPos)
            left = AQLBinaryExpression(left: left, op: op, right: right, origin: cursor.origin(from: start))
        }
    }

    private mutating func parseMultiplicative() throws -> any AQLExpression {
        let start = cursor.startPosition
        var left = try parseUnary()
        var leftDepth = lastDepth
        while true {
            let op: AQLBinaryExpression.Operator
            switch cursor.currentKind {
            case .operator(AQLSyntax.times): op = .multiply
            case .slash where !cursor.atTerminator: op = .divide
            case .keyword(AQLSyntax.modKeyword): op = .mod
            case .keyword(AQLSyntax.divKeyword): op = .div
            default:
                lastDepth = leftDepth
                return left
            }
            let opPos = cursor.position
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: leftDepth, atPosition: opPos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let right = try parseUnary()
            cursor.enclosingTreeDepth -= 1
            leftDepth = try nodeDepth(maxChildDepth: Swift.max(leftDepth, lastDepth), atPosition: opPos)
            left = AQLBinaryExpression(left: left, op: op, right: right, origin: cursor.origin(from: start))
        }
    }

    /// Parses unary `not` and `-`, which associate to the right.
    private mutating func parseUnary() throws -> any AQLExpression {
        let start = cursor.startPosition
        switch cursor.currentKind {
        case .keyword(AQLSyntax.notKeyword):
            let opPos = cursor.position
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 1, atPosition: opPos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let operand = !cursor.limitsNesting ? try parseUnary() : try parseNestedUnary()
            cursor.enclosingTreeDepth -= 1
            lastDepth = try nodeDepth(maxChildDepth: lastDepth, atPosition: opPos)
            return AQLUnaryExpression(op: .not, operand: operand, origin: cursor.origin(from: start))
        case .operator(AQLSyntax.minus):
            let opPos = cursor.position
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 1, atPosition: opPos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let operand = !cursor.limitsNesting ? try parseUnary() : try parseNestedUnary()
            cursor.enclosingTreeDepth -= 1
            lastDepth = try nodeDepth(maxChildDepth: lastDepth, atPosition: opPos)
            return AQLUnaryExpression(op: .negate, operand: operand, origin: cursor.origin(from: start))
        default:
            return try parseNavigation()
        }
    }

    // MARK: - Navigation

    /// Parses `object.property`, `object.operation(arguments)`, and `collection->operation(...)`.
    private mutating func parseNavigation() throws -> any AQLExpression {
        let start = cursor.startPosition
        var expression = try parsePrimary()
        var currentDepth = lastDepth
        while true {
            switch cursor.currentKind {
            case .dot:
                let dotPos = cursor.position
                if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: currentDepth, atPosition: dotPos) }
                cursor.advance()
                let name: String
                switch cursor.currentKind {
                case .identifier(let text), .keyword(let text): name = text
                default: throw error("Expected property name after '.'")
                }
                cursor.advance()
                if cursor.currentKind == .leftParen {
                    cursor.enclosingTreeDepth += 1
                    let (arguments, maxArgDepth) = try parseCallArgumentsWithDepth(forOperation: name)
                    cursor.enclosingTreeDepth -= 1
                    currentDepth = try nodeDepth(maxChildDepth: Swift.max(currentDepth, maxArgDepth), atPosition: dotPos)
                    expression = delegate.makeCall(
                        name: name, receiver: expression, arguments: arguments,
                        origin: cursor.origin(from: start))
                } else {
                    currentDepth = try nodeDepth(maxChildDepth: currentDepth, atPosition: dotPos)
                    expression = AQLNavigationExpression(
                        source: expression, property: name, origin: cursor.origin(from: start))
                }
            case .operator(AQLSyntax.arrow):
                let arrowPos = cursor.position
                if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: currentDepth, atPosition: arrowPos) }
                cursor.advance()
                expression = try parseCollectionOperation(
                    source: expression, sourceDepth: currentDepth, from: start, atPosition: arrowPos)
                currentDepth = lastDepth
            default:
                lastDepth = currentDepth
                return expression
            }
        }
    }

    /// Parses the operation after `->`.
    private mutating func parseCollectionOperation(
        source: any AQLExpression, sourceDepth: Int, from start: SourcePosition?, atPosition arrowPos: Int
    ) throws -> any AQLExpression {
        let name: String
        switch cursor.currentKind {
        case .identifier(let text), .keyword(let text): name = text
        default: throw error("Expected collection operation name after '->'")
        }
        cursor.advance()

        let operation: AQLCollectionExpression.Operation
        switch name {
        case "select": operation = .select
        case "reject": operation = .reject
        case "collect": operation = .collect
        case "any": operation = .any
        case "exists": operation = .exists
        case "forAll": operation = .forAll
        case "size": operation = .size
        case "isEmpty": operation = .isEmpty
        case "notEmpty": operation = .notEmpty
        case "first": operation = .first
        case "last": operation = .last
        case "indexOf": operation = .indexOf
        default:
            return try parseGenericCollectionOperation(
                named: name, source: source, sourceDepth: sourceDepth, from: start, atPosition: arrowPos)
        }

        switch operation {
        case .size, .isEmpty, .notEmpty, .first, .last:
            if cursor.currentKind == .leftParen {
                cursor.advance()
                try expect(.rightParen)
            }
            lastDepth = try nodeDepth(maxChildDepth: sourceDepth, atPosition: arrowPos)
            return AQLCollectionExpression(
                source: source, operation: operation, origin: cursor.origin(from: start))
        case .indexOf:
            try expect(.leftParen)
            cursor.enclosingTreeDepth += 1
            let argument = try parseExpression()
            cursor.enclosingTreeDepth -= 1
            try expect(.rightParen)
            lastDepth = try nodeDepth(maxChildDepth: Swift.max(sourceDepth, lastDepth), atPosition: arrowPos)
            return AQLCollectionExpression(
                source: source, operation: operation, body: argument, origin: cursor.origin(from: start))
        default:
            break
        }

        try expect(.leftParen)
        let header = try parseLambdaHeader()
        let iterator = header?.name ?? AQLSyntax.selfVariable
        let usesImplicitIterator = header == nil
        if usesImplicitIterator { cursor.changeImplicitReceiverDepth(by: 1) }
        defer { if usesImplicitIterator { cursor.changeImplicitReceiverDepth(by: -1) } }
        cursor.enclosingTreeDepth += 1
        let body = try parseExpression()
        cursor.enclosingTreeDepth -= 1
        try expect(.rightParen)
        lastDepth = try nodeDepth(maxChildDepth: Swift.max(sourceDepth, lastDepth), atPosition: arrowPos)
        return AQLCollectionExpression(
            source: source, operation: operation, iterator: iterator, body: body,
            origin: cursor.origin(from: start))
    }

    /// Parses the arguments of a `->name(...)` operation that has no dedicated AQL node.
    private mutating func parseGenericCollectionOperation(
        named name: String, source: any AQLExpression, sourceDepth: Int, from start: SourcePosition?,
        atPosition arrowPos: Int
    ) throws -> any AQLExpression {
        var arguments: [any AQLExpression] = []
        var maxArgDepth = 0
        if cursor.currentKind == .leftParen {
            cursor.enclosingTreeDepth += 1
            (arguments, maxArgDepth) = try parseCallArgumentsWithDepth(forOperation: name, afterArrow: true)
            cursor.enclosingTreeDepth -= 1
        }
        lastDepth = try nodeDepth(maxChildDepth: Swift.max(sourceDepth, maxArgDepth), atPosition: arrowPos)
        return AQLCallExpression(
            source: source, methodName: name, arguments: arguments, usesArrow: true,
            origin: cursor.origin(from: start))
    }

    // MARK: - Primary expressions

    private mutating func parsePrimary() throws -> any AQLExpression {
        let start = cursor.startPosition
        let pos = cursor.position
        switch cursor.currentKind {
        case .stringLiteral(let value):
            lastDepth = try nodeDepth(maxChildDepth: 0, atPosition: pos)
            cursor.advance()
            return AQLLiteralExpression(value: value, origin: cursor.origin(from: start))
        case .integerLiteral(let value):
            lastDepth = try nodeDepth(maxChildDepth: 0, atPosition: pos)
            cursor.advance()
            return AQLLiteralExpression(value: value, origin: cursor.origin(from: start))
        case .realLiteral(let value):
            lastDepth = try nodeDepth(maxChildDepth: 0, atPosition: pos)
            cursor.advance()
            return AQLLiteralExpression(value: value, origin: cursor.origin(from: start))
        case .booleanLiteral(let value):
            lastDepth = try nodeDepth(maxChildDepth: 0, atPosition: pos)
            cursor.advance()
            return AQLLiteralExpression(value: value, origin: cursor.origin(from: start))
        case .keyword(AQLSyntax.nullKeyword):
            lastDepth = try nodeDepth(maxChildDepth: 0, atPosition: pos)
            cursor.advance()
            return AQLLiteralExpression(value: nil, origin: cursor.origin(from: start))
        case .keyword(AQLSyntax.ifKeyword):
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 1, atPosition: pos) }
            cursor.advance()
            return try parseConditional(from: start, atPosition: pos)
        case .keyword(AQLSyntax.letKeyword):
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 1, atPosition: pos) }
            cursor.advance()
            return try parseLet(from: start, atPosition: pos)
        case .identifier(let name), .keyword(let name):
            return try parseName(name)
        case .leftParen:
            cursor.advance()
            let expression = try parseExpression()
            try expect(.rightParen)
            return expression
        default:
            throw error("Expected expression but found \(cursor.currentKind)")
        }
    }

    /// Parses the rest of `if condition then a else b endif`; `if` is already consumed.
    private mutating func parseConditional(from start: SourcePosition?, atPosition ifPos: Int) throws -> any AQLExpression {
        cursor.enclosingTreeDepth += 1
        let condition = try parseExpression()
        var maxChild = lastDepth
        try expectKeyword(AQLSyntax.thenKeyword)
        let thenExpression = try parseExpression()
        maxChild = Swift.max(maxChild, lastDepth)
        try expectKeyword(AQLSyntax.elseKeyword)
        let elseExpression = try parseExpression()
        maxChild = Swift.max(maxChild, lastDepth)
        cursor.enclosingTreeDepth -= 1
        try expectKeyword(AQLSyntax.endifKeyword)
        lastDepth = try nodeDepth(maxChildDepth: maxChild, atPosition: ifPos)
        return AQLConditionalExpression(
            condition: condition, thenExpression: thenExpression, elseExpression: elseExpression,
            origin: cursor.origin(from: start))
    }

    /// Parses the rest of `let x : T = e, y = f in body`; `let` is already consumed.
    private mutating func parseLet(from start: SourcePosition?, atPosition letPos: Int) throws -> any AQLExpression {
        cursor.enclosingTreeDepth += 1
        var bindings: [(String, any AQLExpression)] = []
        var maxChild = 0
        while true {
            let name = try parseNameSegment(describing: "variable name")
            if cursor.currentKind == .colon {
                cursor.advance()
                _ = try parseTypeName()
            }
            try expect(.operator(AQLSyntax.equals))
            bindings.append((name, try parseExpression()))
            maxChild = Swift.max(maxChild, lastDepth)
            guard cursor.currentKind == .comma else { break }
            cursor.advance()
        }
        try expectKeyword(AQLSyntax.inKeyword)
        let body = try parseExpression()
        maxChild = Swift.max(maxChild, lastDepth)
        cursor.enclosingTreeDepth -= 1
        lastDepth = try nodeDepth(maxChildDepth: maxChild, atPosition: letPos)
        return AQLLetExpression(bindings: bindings, body: body, origin: cursor.origin(from: start))
    }

    /// Parses a name, a qualified name, a call, or a collection literal.
    ///
    /// The current token must be the identifier or keyword `first`.
    private mutating func parseName(_ first: String) throws -> any AQLExpression {
        let start = cursor.startPosition
        let namePos = cursor.position
        if AQLSyntax.collectionTypeNames.contains(first), cursor.peekKind() == .leftBrace {
            return try parseCollectionLiteral(kind: first, from: start, atPosition: namePos)
        }

        if let hosted = try delegate.parsePrimary(named: first, cursor: &cursor) {
            lastDepth = try nodeDepth(maxChildDepth: 0, atPosition: namePos)
            return hosted
        }

        if cursor.peekKind() == .leftParen {
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 0, atPosition: namePos) }
            cursor.advance()
            cursor.enclosingTreeDepth += 1
            let (arguments, maxArgDepth) = try parseCallArgumentsWithDepth(forOperation: first)
            cursor.enclosingTreeDepth -= 1
            return try makeBareCall(
                name: first, arguments: arguments, maxArgDepth: maxArgDepth, from: start, atPosition: namePos)
        }

        lastDepth = try nodeDepth(maxChildDepth: 0, atPosition: namePos)
        cursor.advance()
        var segments = [first]
        while cursor.currentKind == .doubleColon {
            cursor.advance()
            segments.append(try parseNameSegment(describing: "name after '::'"))
        }
        return qualifiedReference(segments, origin: cursor.origin(from: start))
    }

    /// Builds the node for a name written with `::` separators.
    ///
    /// A single segment is a variable. Inside the arguments of a type operation every
    /// qualified name is a type. Elsewhere `package::Type` is a type and
    /// `package::Enumeration::literal` is an enumeration literal.
    private func qualifiedReference(_ segments: [String], origin: SourceOrigin) -> any AQLExpression {
        guard segments.count > 1 else { return AQLVariableExpression(name: segments[0], origin: origin) }
        let last = segments[segments.count - 1]
        let separator = AQLSyntax.packageSeparator
        if cursor.typeArgumentDepth > 0 || segments.count == 2 {
            return AQLTypeLiteralExpression(
                packageName: segments.dropLast().joined(separator: separator), typeName: last,
                origin: origin)
        }
        return AQLEnumLiteralExpression(
            packageName: segments.dropLast(2).joined(separator: separator),
            enumName: segments[segments.count - 2], literal: last, origin: origin)
    }

    /// Parses `Kind{element, element}`.
    private mutating func parseCollectionLiteral(
        kind: String, from start: SourcePosition?, atPosition kindPos: Int
    ) throws -> any AQLExpression {
        if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 0, atPosition: kindPos) }
        cursor.advance()
        try expect(.leftBrace)
        var elements: [any AQLExpression] = []
        var maxChild = 0
        if cursor.currentKind != .rightBrace {
            cursor.enclosingTreeDepth += 1
            while true {
                elements.append(try parseExpression())
                maxChild = Swift.max(maxChild, lastDepth)
                guard cursor.currentKind == .comma else { break }
                cursor.advance()
            }
            cursor.enclosingTreeDepth -= 1
        }
        try expect(.rightBrace)
        lastDepth = try nodeDepth(maxChildDepth: maxChild, atPosition: kindPos)
        let literalKind = AQLCollectionLiteralExpression.Kind(rawValue: kind) ?? .sequence
        return AQLCollectionLiteralExpression(
            kind: literalKind, elements: elements, origin: cursor.origin(from: start))
    }

    // MARK: - Calls and lambdas

    /// Parses `(argument, argument)`, where an argument may be a lambda such as `x | body`.
    ///
    /// - Parameters:
    ///   - operation: The name of the operation being called, if any. Arguments of type
    ///     operations denote types.
    ///   - afterArrow: Whether the call follows `->`. Arguments of iterating operations may
    ///     then omit the iterator.
    mutating func parseCallArguments(
        forOperation operation: String? = nil, afterArrow: Bool = false
    ) throws -> [any AQLExpression] {
        try parseCallArgumentsWithDepth(forOperation: operation, afterArrow: afterArrow).0
    }

    /// Parses call arguments and returns them together with the greatest tree depth among them.
    private mutating func parseCallArgumentsWithDepth(
        forOperation operation: String? = nil, afterArrow: Bool = false
    ) throws -> ([any AQLExpression], Int) {
        try expect(.leftParen)
        let takesTypes = operation.map { AQLSyntax.typeArgumentOperationNames.contains($0) } ?? false
        let iterates = afterArrow && (operation.map { AQLSyntax.iteratorOperationNames.contains($0) } ?? false)
        if takesTypes { cursor.changeTypeArgumentDepth(by: 1) }
        defer { if takesTypes { cursor.changeTypeArgumentDepth(by: -1) } }
        var arguments: [any AQLExpression] = []
        var maxDepth = 0
        if cursor.currentKind != .rightParen {
            while true {
                arguments.append(try parseCallArgument(iterates: iterates))
                maxDepth = Swift.max(maxDepth, lastDepth)
                guard cursor.currentKind == .comma else { break }
                cursor.advance()
            }
        }
        try expect(.rightParen)
        return (arguments, maxDepth)
    }

    /// Parses one call argument, which is a lambda or an expression.
    private mutating func parseCallArgument(iterates: Bool) throws -> any AQLExpression {
        let start = cursor.startPosition
        let argPos = cursor.position
        if let header = try parseLambdaHeader() {
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 1, atPosition: argPos) }
            cursor.enclosingTreeDepth += 1
            let body = try parseExpression()
            cursor.enclosingTreeDepth -= 1
            lastDepth = try nodeDepth(maxChildDepth: lastDepth, atPosition: argPos)
            return AQLLambdaExpression(
                iterator: header.name, iteratorType: header.type, body: body, origin: cursor.origin(from: start))
        }
        if iterates {
            if cursor.maximumTreeDepth != nil { _ = try nodeDepth(maxChildDepth: 1, atPosition: argPos) }
            cursor.changeImplicitReceiverDepth(by: 1)
            defer { cursor.changeImplicitReceiverDepth(by: -1) }
            cursor.enclosingTreeDepth += 1
            let body = try parseExpression()
            cursor.enclosingTreeDepth -= 1
            lastDepth = try nodeDepth(maxChildDepth: lastDepth, atPosition: argPos)
            return AQLLambdaExpression(
                iterator: AQLSyntax.selfVariable, body: body, origin: cursor.origin(from: start))
        }
        return try parseExpression()
    }

    /// Parses the `x |` or `x : Type |` that starts a lambda, if one is present.
    ///
    /// - Returns: The iterator name and type, or `nil` (with nothing consumed) if there is no
    ///   lambda header.
    mutating func parseLambdaHeader() throws -> (name: String, type: String?)? {
        let saved = cursor.position
        let name: String
        switch cursor.currentKind {
        case .identifier(let text), .keyword(let text):
            name = text
            cursor.advance()
        default:
            return nil
        }

        var type: String?
        if cursor.currentKind == .colon {
            cursor.advance()
            do {
                type = try parseTypeName()
            } catch let error as AQLSyntaxError where error.diagnostic.code == AQLDiagnosticCode.nestingTooDeep {
                throw error
            } catch {
                cursor.position = saved
                return nil
            }
        }

        guard cursor.currentKind == .pipe else {
            cursor.position = saved
            return nil
        }
        cursor.advance()
        return (name, type)
    }

    /// Builds the node for a call without an explicit receiver: `name(arguments)`.
    ///
    /// Inside an iterator body, and for OCL type operations, the receiver is the implicit
    /// `self`.
    private mutating func makeBareCall(
        name: String, arguments: [any AQLExpression], maxArgDepth: Int, from start: SourcePosition?,
        atPosition namePos: Int
    ) throws -> any AQLExpression {
        let origin = cursor.origin(from: start)
        let implicitSelf = AQLVariableExpression(name: AQLSyntax.selfVariable)
        let hasImplicitReceiver =
            AQLSyntax.typeOperationNames.contains(name)
            || (cursor.implicitReceiverDepth > 0 && !AQLSyntax.standaloneFunctionNames.contains(name))
        let maxChild = hasImplicitReceiver ? Swift.max(1, maxArgDepth) : maxArgDepth
        lastDepth = try nodeDepth(maxChildDepth: maxChild, atPosition: namePos)
        return delegate.makeCall(
            name: name, receiver: hasImplicitReceiver ? implicitSelf : nil, arguments: arguments, origin: origin)
    }
}
