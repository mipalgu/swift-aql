//
//  AQLParser.swift
//  AQL
//
//  Created by Rene Hexel on 5/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//

import EMFBase

/// The outcome of parsing a piece of AQL text.
public struct AQLParseResult: Sendable {
    /// The parsed expression, or `nil` if the text has a syntax error.
    public var expression: (any AQLExpression)?

    /// The problems found, in order of position. Empty if and only if ``expression`` is not `nil`.
    public var diagnostics: [SourceDiagnostic]

    /// The tokens of the text, including comments and invalid tokens but not the end of input.
    public var tokens: [AQLToken]

    /// Creates a parse result.
    ///
    /// - Parameters:
    ///   - expression: The parsed expression, if any.
    ///   - diagnostics: The problems found.
    ///   - tokens: The tokens of the text.
    public init(expression: (any AQLExpression)?, diagnostics: [SourceDiagnostic], tokens: [AQLToken]) {
        self.expression = expression
        self.diagnostics = diagnostics
        self.tokens = tokens
    }
}

/// Parses AQL expressions.
///
/// A piece of AQL text holds exactly one expression. ``parse(_:)`` reads such text on its own.
/// Hosts that embed AQL expressions in a larger syntax read their tokens through an
/// ``AQLTokenCursor`` with ``parseExpression(_:delegate:)`` and shape the result through an
/// ``AQLParserDelegate``.
///
/// The grammar follows OCL: `implies` binds loosest, then `or` and `xor`, `and`, comparison,
/// addition, multiplication (including `mod` and `div`), unary `not` and `-`, and finally
/// navigation with `.` and `->`. Primary expressions are literals, names, qualified names,
/// calls, collection literals such as `Sequence{1, 2}`, parenthesised expressions,
/// `if ... then ... else ... endif`, and `let ... in ...`. Comments start with `--` and run to
/// the end of the line.
public struct AQLParser: Sendable {

    /// The deepest nesting of expressions that the parser reads, or `nil` (the default) for
    /// no limit.
    ///
    /// The whole expression is at depth 1. Every expression written inside another one is
    /// one level deeper: an expression in brackets, an element of a collection literal, an
    /// argument of a call, the body of an iterator, the parts of a conditional and of a let
    /// expression, the operand of `not` and of a unary minus, and the right operand of
    /// `implies`. A type name written inside the brackets of another type name is one level
    /// deeper as well. Operands of the other binary operators and navigation with `.` and `->`
    /// add no level: `a + b * c` and `a.b->size()` are at depth 1, and `(a + b) * c` reaches
    /// depth 2.
    ///
    /// Text nested more deeply is reported as a diagnostic with the code
    /// ``AQLDiagnosticCode/nestingTooDeep`` instead of being read further. Without a limit, the
    /// parser reads nesting as deep as its stack allows.
    ///
    /// This limit is independent of ``maximumTreeDepth``. A caller that takes expressions from
    /// untrusted text sets both: ``maximumNestingDepth`` bounds the parser's own recursion on
    /// brackets and other nested constructs (which may build no expression node), while
    /// ``maximumTreeDepth`` bounds everything that walks or releases the resulting tree.
    public var maximumNestingDepth: Int?

    /// The greatest depth of the expression tree that the parser returns, or `nil` (the default)
    /// for no limit.
    ///
    /// A node without child expressions (a literal, variable, type literal, enumeration literal,
    /// empty collection literal, or bare call without receiver or arguments) has depth 1. Every
    /// other node has depth 1 plus the greatest depth of its child expressions, where every
    /// contained expression counts: operands, the source of a navigation or call, call
    /// arguments, lambda bodies, `let` bindings and body, the three parts of `if`, elements of
    /// collection literals, and interpolated parts. Parentheses build no node and do not add to
    /// tree depth.
    ///
    /// At the point where a node deeper than this limit would be built, the parser stops and
    /// reports one diagnostic with the code ``AQLDiagnosticCode/treeTooDeep`` positioned at the
    /// token that would create the node, without constructing the deeper node. Any `Int` value
    /// is accepted and stored as given; a limit below one allows no node.
    ///
    /// This limit is independent of ``maximumNestingDepth``. A caller that takes expressions from
    /// untrusted text sets both: ``maximumNestingDepth`` bounds the parser's own recursion on
    /// brackets and other nested constructs, while ``maximumTreeDepth`` bounds everything that
    /// walks or releases the resulting tree. On a 512 KiB stack in a build without optimisation,
    /// a limit of 64 keeps both releasing and `String(describing:)` of any parsed tree within a
    /// safe margin.
    public var maximumTreeDepth: Int?

    /// Creates a parser.
    public init() {}

    /// Creates a parser that reads expressions nested at most to the given depth.
    ///
    /// - Parameter maximumNestingDepth: The deepest nesting to read, or `nil` for no limit.
    public init(maximumNestingDepth: Int?) {
        self.maximumNestingDepth = maximumNestingDepth
    }

    /// Creates a parser that builds expression trees of at most the given depth.
    ///
    /// - Parameter maximumTreeDepth: The greatest expression tree depth to build, or `nil` for
    ///   no limit.
    public init(maximumTreeDepth: Int?) {
        self.maximumTreeDepth = maximumTreeDepth
    }

    /// Creates a parser with both a nesting depth limit and a tree depth limit.
    ///
    /// - Parameters:
    ///   - maximumNestingDepth: The deepest nesting to read, or `nil` for no limit.
    ///   - maximumTreeDepth: The greatest expression tree depth to build, or `nil` for no limit.
    public init(maximumNestingDepth: Int?, maximumTreeDepth: Int?) {
        self.maximumNestingDepth = maximumNestingDepth
        self.maximumTreeDepth = maximumTreeDepth
    }

    /// Parses one expression from text.
    ///
    /// Parsing stops at the first syntax error, which is reported with the position of the
    /// offending token. Lexical problems (unterminated strings, unknown characters) are
    /// reported as well, so the diagnostics can hold several entries even though parsing
    /// stops at the first.
    ///
    /// - Parameter source: The AQL text.
    /// - Returns: The expression, or `nil` with diagnostics if the text is not a single valid
    ///   expression; and the tokens of the text.
    public func parse(_ source: String) -> AQLParseResult {
        var delegate = AQLDefaultParserDelegate()
        return parse(source, delegate: &delegate)
    }

    /// Parses one expression from text, shaping the result through a delegate.
    ///
    /// - Parameters:
    ///   - source: The AQL text.
    ///   - delegate: The host hooks.
    /// - Returns: The expression, or `nil` with diagnostics if the text is not a single valid
    ///   expression; and the tokens of the text.
    public func parse(_ source: String, delegate: inout some AQLParserDelegate) -> AQLParseResult {
        let tokenisation = AQLTokeniser.tokenise(source)
        var diagnostics = tokenisation.diagnostics
        let endToken = AQLToken(kind: .eof, range: Self.endRange(of: source))
        var cursor = AQLTokenCursor(
            tokens: tokenisation.tokens.filter { !$0.isComment } + [endToken])
        cursor.maximumNestingDepth = maximumNestingDepth
        cursor.maximumTreeDepth = maximumTreeDepth

        var expression: (any AQLExpression)?
        do {
            let parsed = try Self.parseExpression(&cursor, delegate: &delegate)
            if cursor.currentKind == .eof {
                expression = parsed
            } else {
                throw AQLSyntaxError(
                    SourceDiagnostic(
                        severity: .error,
                        code: AQLDiagnosticCode.trailingTokens,
                        message: "Unexpected \(cursor.currentKind) after the expression",
                        range: cursor.errorRange))
            }
        } catch let error as AQLSyntaxError {
            let alreadyReported = diagnostics.contains { $0.range?.start.utf8Offset == error.diagnostic.range?.start.utf8Offset }
            if !alreadyReported { diagnostics.append(error.diagnostic) }
        } catch {
            // The grammar only throws syntax errors.
        }
        if expression != nil && !diagnostics.isEmpty { expression = nil }
        diagnostics.sort { ($0.range?.start.utf8Offset ?? 0) < ($1.range?.start.utf8Offset ?? 0) }
        return AQLParseResult(expression: expression, diagnostics: diagnostics, tokens: tokenisation.tokens)
    }

    /// The empty range at the end of the text.
    private static func endRange(of source: String) -> SourceRange {
        let table = LineTable(source)
        return table.range(fromUTF8Offset: table.utf8Count, to: table.utf8Count)
    }

    // MARK: - Reading from a host's tokens

    /// Parses an expression starting at the cursor.
    ///
    /// On return the cursor is positioned after the expression. On failure its position is
    /// where the problem was found.
    ///
    /// - Parameters:
    ///   - cursor: The tokens and position to read from.
    ///   - delegate: The host hooks.
    /// - Returns: The expression.
    /// - Throws: ``AQLSyntaxError`` if the tokens do not start with a valid expression.
    public static func parseExpression(
        _ cursor: inout AQLTokenCursor, delegate: inout some AQLParserDelegate
    ) throws -> any AQLExpression {
        try withGrammar(&cursor, &delegate) { try $0.parseExpression() }
    }

    /// Parses the argument list of a call, starting at the opening parenthesis.
    ///
    /// Arguments may be lambdas such as `x | body`; arguments of type operations denote types.
    ///
    /// - Parameters:
    ///   - cursor: The tokens and position to read from.
    ///   - delegate: The host hooks.
    ///   - operation: The name of the operation being called, if any.
    /// - Returns: The argument expressions.
    /// - Throws: ``AQLSyntaxError`` if the arguments are malformed.
    public static func parseCallArguments(
        _ cursor: inout AQLTokenCursor, delegate: inout some AQLParserDelegate,
        forOperation operation: String? = nil
    ) throws -> [any AQLExpression] {
        try withGrammar(&cursor, &delegate) { try $0.parseCallArguments(forOperation: operation) }
    }

    /// Parses a type name such as `String`, `ecore::EClass`, or `Sequence(EClass)`.
    ///
    /// - Parameter cursor: The tokens and position to read from.
    /// - Returns: The type as written, with qualification and element types.
    /// - Throws: ``AQLSyntaxError`` if the tokens do not start with a type name.
    public static func parseTypeName(_ cursor: inout AQLTokenCursor) throws -> String {
        var delegate = AQLDefaultParserDelegate()
        return try withGrammar(&cursor, &delegate) { try $0.parseTypeName() }
    }

    /// Parses a name made of segments separated by `::`, accepting keywords as segments.
    ///
    /// - Parameters:
    ///   - cursor: The tokens and position to read from.
    ///   - description: What the name denotes, for the error message.
    /// - Returns: The segments joined by `::`.
    /// - Throws: ``AQLSyntaxError`` if the tokens do not start with a name.
    public static func parseQualifiedName(
        _ cursor: inout AQLTokenCursor, describing description: String
    ) throws -> String {
        var delegate = AQLDefaultParserDelegate()
        return try withGrammar(&cursor, &delegate) { try $0.parseQualifiedName(describing: description) }
    }

    /// Parses one name, accepting a keyword as the name.
    ///
    /// - Parameters:
    ///   - cursor: The tokens and position to read from.
    ///   - description: What the name denotes, for the error message.
    /// - Returns: The name.
    /// - Throws: ``AQLSyntaxError`` if the current token is not a name.
    public static func parseNameSegment(
        _ cursor: inout AQLTokenCursor, describing description: String
    ) throws -> String {
        var delegate = AQLDefaultParserDelegate()
        return try withGrammar(&cursor, &delegate) { try $0.parseNameSegment(describing: description) }
    }

    /// Runs a grammar function over a cursor and delegate, writing both back afterwards.
    private static func withGrammar<Delegate: AQLParserDelegate, Result>(
        _ cursor: inout AQLTokenCursor, _ delegate: inout Delegate,
        _ body: (inout AQLGrammar<Delegate>) throws -> Result
    ) throws -> Result {
        let savedTreeDepth = cursor.enclosingTreeDepth
        var grammar = AQLGrammar(cursor: cursor, delegate: delegate)
        defer {
            grammar.cursor.enclosingTreeDepth = savedTreeDepth
            cursor = grammar.cursor
            delegate = grammar.delegate
        }
        return try body(&grammar)
    }
}

// MARK: - Syntax highlighting

extension AQLSyntax {
    /// Splits AQL text into tokens for syntax highlighting.
    ///
    /// This never fails and does not parse. Comments are included, and text that is not valid
    /// AQL (unterminated strings, unknown characters) comes back as
    /// [`SourceTokenKind.invalid`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/sourcetokenkind/invalid/) tokens, so every part of the text that is not blank is
    /// covered by exactly one token.
    ///
    /// - Parameter source: The AQL text.
    /// - Returns: The tokens in order, without an end-of-input token.
    public static func tokens(in source: String) -> [SourceToken] {
        AQLTokeniser.tokenise(source).tokens.map(\.sourceToken)
    }
}
