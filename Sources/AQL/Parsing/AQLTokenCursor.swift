//
//  AQLTokenCursor.swift
//  AQL
//
//  Created by Rene Hexel on 5/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//

import EMFBase

/// A position in a sequence of tokens, together with the context the expression grammar keeps.
///
/// A host that embeds AQL expressions in its own syntax creates a cursor over its tokens
/// (converted to ``AQLToken`` values), positions it at the start of an expression, calls
/// ``AQLParser/parseExpression(_:delegate:)``, and continues from the position the cursor
/// ends at.
public struct AQLTokenCursor: Sendable {
    /// The decision of a host about whether a token ends the expression.
    ///
    /// The closure receives the current token and the one after it. It is consulted where the
    /// grammar could take the token as part of the expression, which today is the `/` that
    /// divides: a host whose directives end in `/]` answers `true` for a slash followed by `]`.
    public typealias Terminator = @Sendable (_ token: AQLToken, _ next: AQLToken?) -> Bool

    /// The tokens being read.
    public let tokens: [AQLToken]

    /// The index of the current token.
    public var position: Int

    /// How many iterator bodies or postconditions enclose the expression being parsed.
    ///
    /// Inside them, calls without a receiver apply to the implicit `self`. A depth beyond the
    /// range of `Int32` is held as the nearest value in that range.
    public var implicitReceiverDepth: Int {
        get { Int(Int32(truncatingIfNeeded: scopeDepths)) }
        set {
            let depth = UInt32(bitPattern: Int32(clamping: newValue))
            scopeDepths = AQLPackedPair.replacingLow(of: scopeDepths, with: depth)
        }
    }

    /// How many argument lists of type operations enclose the expression being parsed.
    ///
    /// Inside them, qualified names denote types. A depth beyond the range of `Int32` is held
    /// as the nearest value in that range.
    public var typeArgumentDepth: Int {
        get { Int(Int32(truncatingIfNeeded: scopeDepths >> AQLPackedPair.highShift)) }
        set {
            let depth = UInt32(bitPattern: Int32(clamping: newValue))
            scopeDepths = AQLPackedPair.replacingHigh(of: scopeDepths, with: depth)
        }
    }

    /// Changes ``implicitReceiverDepth`` by an amount.
    ///
    /// A result beyond the range of `Int32` is held as the nearest value in that range.
    ///
    /// - Parameter change: The amount to add to the depth.
    mutating func changeImplicitReceiverDepth(by change: Int32) {
        implicitReceiverDepth = Int(clamping: Int64(implicitReceiverDepth) + Int64(change))
    }

    /// Changes ``typeArgumentDepth`` by an amount.
    ///
    /// A result beyond the range of `Int32` is held as the nearest value in that range.
    ///
    /// - Parameter change: The amount to add to the depth.
    mutating func changeTypeArgumentDepth(by change: Int32) {
        typeArgumentDepth = Int(clamping: Int64(typeArgumentDepth) + Int64(change))
    }

    /// The deepest nesting of expressions that the grammar reads, or `nil` (the default) for
    /// no limit.
    ///
    /// Deeper nesting is reported as an ``AQLSyntaxError`` with the code
    /// ``AQLDiagnosticCode/nestingTooDeep``. ``AQLParser/maximumNestingDepth`` describes how
    /// the depth is counted. A negative limit counts as zero, and a limit beyond the range of
    /// `UInt32` as the largest limit in that range.
    ///
    /// This limit is independent of ``maximumTreeDepth``. A caller that reads expressions from
    /// untrusted text sets both: ``maximumNestingDepth`` bounds the parser's own recursion on
    /// brackets and other nested constructs, while ``maximumTreeDepth`` bounds the depth of the
    /// resulting expression tree.
    public var maximumNestingDepth: Int? {
        get { limitsNesting ? Int(UInt32(truncatingIfNeeded: nesting)) : nil }
        set {
            let maximum = newValue.map {
                Swift.min(UInt32(clamping: Swift.max(0, $0)), AQLPackedPair.unlimited - 1)
            }
            nesting = AQLPackedPair.replacingLow(of: nesting, with: maximum ?? AQLPackedPair.unlimited)
        }
    }

    /// The greatest depth of the expression tree that the grammar builds, or `nil` (the default)
    /// for no limit.
    ///
    /// A node deeper than this limit is reported as an ``AQLSyntaxError`` with the code
    /// ``AQLDiagnosticCode/treeTooDeep`` instead of being constructed.
    /// ``AQLParser/maximumTreeDepth`` defines how tree depth is counted. Any `Int` value is
    /// stored as given; a limit below one allows no node.
    ///
    /// This limit is independent of ``maximumNestingDepth``. A caller that reads expressions from
    /// untrusted text sets both: ``maximumNestingDepth`` bounds the parser's own recursion on
    /// brackets and other nested constructs, while ``maximumTreeDepth`` bounds everything that
    /// walks or releases the resulting tree.
    public var maximumTreeDepth: Int?

    /// Whether the cursor has a ``maximumNestingDepth``.
    var limitsNesting: Bool { UInt32(truncatingIfNeeded: nesting) != AQLPackedPair.unlimited }

    /// How many expressions the grammar is reading inside one another.
    var nestingDepth: Int {
        get { Int(UInt32(truncatingIfNeeded: nesting >> AQLPackedPair.highShift)) }
        set { nesting = AQLPackedPair.replacingHigh(of: nesting, with: UInt32(clamping: newValue)) }
    }

    /// How many enclosing expression nodes are currently open above the subexpression being read.
    var enclosingTreeDepth = 0

    /// The implicit receiver depth (low half) and the type argument depth (high half), each
    /// as the bits of an `Int32`.
    ///
    /// The depths share one word, and so do the nesting limit and depth, so that the cursor
    /// stays as small as the grammar's recursion needs it to be.
    private var scopeDepths: UInt64 = 0

    /// The nesting limit (low half, ``AQLPackedPair/unlimited`` for none) and the nesting depth
    /// (high half).
    private var nesting = UInt64(AQLPackedPair.unlimited)

    /// Whether a token ends the expression, as decided by the host.
    private let terminator: Terminator

    /// Creates a cursor.
    ///
    /// - Parameters:
    ///   - tokens: The tokens to read, without comments.
    ///   - position: The index of the first token to read (default: 0).
    ///   - implicitReceiverDepth: The number of enclosing implicit receiver contexts (default: 0).
    ///   - terminator: Decides whether a token ends the expression (default: no token does).
    public init(
        tokens: [AQLToken],
        position: Int = 0,
        implicitReceiverDepth: Int = 0,
        terminator: @escaping Terminator = { _, _ in false }
    ) {
        self.tokens = tokens
        self.position = position
        self.terminator = terminator
        self.implicitReceiverDepth = implicitReceiverDepth
    }

    /// The current token, or `nil` after the last.
    public var current: AQLToken? {
        position >= 0 && position < tokens.count ? tokens[position] : nil
    }

    /// The kind of the current token, or ``AQLTokenKind/eof`` after the last.
    public var currentKind: AQLTokenKind { current?.kind ?? .eof }

    /// The token the given number of places after the current one.
    ///
    /// - Parameter offset: How many tokens to look ahead (default: 1).
    /// - Returns: The token, or `nil` if there is none.
    public func peek(_ offset: Int = 1) -> AQLToken? {
        let index = position + offset
        return index >= 0 && index < tokens.count ? tokens[index] : nil
    }

    /// The kind of the token the given number of places after the current one.
    ///
    /// - Parameter offset: How many tokens to look ahead (default: 1).
    /// - Returns: The kind, or `nil` if there is no such token.
    public func peekKind(_ offset: Int = 1) -> AQLTokenKind? { peek(offset)?.kind }

    /// Moves to the next token.
    public mutating func advance() {
        position += 1
    }

    /// Whether the host says that the current token ends the expression.
    public var atTerminator: Bool {
        guard let token = current else { return true }
        return terminator(token, peek())
    }

    /// The position at which a problem at the current token is reported.
    var errorRange: SourceRange {
        current?.range ?? tokens.last?.range ?? SourceRange(start: .start, end: .start)
    }

    /// The token before the current one, or `nil` at the first token.
    public var previous: AQLToken? {
        position > 0 && position <= tokens.count ? tokens[position - 1] : nil
    }

    /// Where the current token starts, or `nil` after the last token.
    public var startPosition: SourcePosition? { current?.range.start }

    /// The origin of the text that runs from a starting position to the end of the last token read.
    ///
    /// - Parameter start: Where the text starts, as given by ``startPosition``.
    /// - Returns: The origin, or one without a range if there is no start or no token read.
    public func origin(from start: SourcePosition?) -> SourceOrigin {
        guard let start, let end = previous?.range.end, end.utf8Offset >= start.utf8Offset else {
            return SourceOrigin()
        }
        return SourceOrigin(SourceRange(start: start, end: end))
    }

    /// Builds the error for a problem at the current token.
    ///
    /// The error is reported as ``AQLDiagnosticCode/unexpectedEnd`` when the current token is
    /// the end of the input.
    ///
    /// - Parameters:
    ///   - message: What is wrong.
    ///   - code: The diagnostic code (default: ``AQLDiagnosticCode/unexpectedToken``).
    /// - Returns: The error, positioned at the current token.
    public func syntaxError(
        _ message: String, code: String = AQLDiagnosticCode.unexpectedToken
    ) -> AQLSyntaxError {
        AQLSyntaxError(
            SourceDiagnostic(
                severity: .error,
                code: currentKind == .eof ? AQLDiagnosticCode.unexpectedEnd : code,
                message: message, range: errorRange))
    }

    /// Consumes a token of the given kind.
    ///
    /// - Parameter kind: The kind of token that must be current.
    /// - Throws: ``AQLSyntaxError`` at the current token if it is of another kind.
    public mutating func expect(_ kind: AQLTokenKind) throws {
        guard currentKind == kind else {
            throw syntaxError("Expected \(kind) but found \(currentKind)")
        }
        advance()
    }
}

/// Two 32-bit halves of a 64-bit word.
enum AQLPackedPair {
    /// The nesting limit that stands for no limit.
    static let unlimited = UInt32.max

    /// The position of the high half.
    static let highShift: UInt64 = 32

    /// The bits of the low half.
    static let lowMask: UInt64 = 0xFFFF_FFFF

    /// The word with its low half replaced.
    ///
    /// - Parameters:
    ///   - word: The word.
    ///   - low: The new low half.
    /// - Returns: The word with the new low half.
    static func replacingLow(of word: UInt64, with low: UInt32) -> UInt64 {
        (word & ~lowMask) | UInt64(low)
    }

    /// The word with its high half replaced.
    ///
    /// - Parameters:
    ///   - word: The word.
    ///   - high: The new high half.
    /// - Returns: The word with the new high half.
    static func replacingHigh(of word: UInt64, with high: UInt32) -> UInt64 {
        (word & lowMask) | (UInt64(high) << highShift)
    }
}
