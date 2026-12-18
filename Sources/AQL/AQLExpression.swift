//
//  AQLExpression.swift
//  AQL
//
//  Created by Rene Hexel on 27/12/2025.
//  Copyright (c) 2025 Rene Hexel. All rights reserved.
//

import ECore
import EMFBase
import Foundation

// MARK: - AQL Expression Protocol

/// Protocol for AQL expressions that can be evaluated within an execution context.
public protocol AQLExpression: Sendable {
    /// Where the expression was written, if it was parsed from source text.
    ///
    /// The origin never takes part in equality, so trees that differ only in where they were
    /// written compare equal. Nodes built in code have an origin without a range.
    var origin: SourceOrigin { get }

    /// Evaluates the expression within the specified execution context.
    ///
    /// - Parameter context: The execution context providing model access and variable bindings
    /// - Returns: The result of evaluating the expression
    /// - Throws: AQLExecutionError if evaluation fails
    @MainActor
    func evaluate(in context: AQLExecutionContext) async throws -> (any EcoreValue)?
}

extension AQLExpression {
    /// An origin without a range, for expressions that were not parsed from source text.
    public var origin: SourceOrigin { SourceOrigin() }
}

// MARK: - Variable Expression

/// Represents a variable reference in AQL.
///
/// AQL allows implicit 'self'. If the variable is not found in the context,
/// the context implementation may try to resolve it as a property of 'self'.
public struct AQLVariableExpression: AQLExpression {
    /// Where the expression was written, if known.
    public let origin: SourceOrigin

    public let name: String

    public init(name: String, origin: SourceOrigin = .init()) {
        self.origin = origin
        self.name = name
    }

    @MainActor
    public func evaluate(in context: AQLExecutionContext) async throws -> (any EcoreValue)? {
        try context.chargeNode()
        return try await context.getVariable(name)
    }
}

// MARK: - Navigation Expression

/// Represents property navigation (e.g., `object.property` or `object.reference`).
public struct AQLNavigationExpression: AQLExpression {
    /// Where the expression was written, if known.
    public let origin: SourceOrigin

    public let source: any AQLExpression
    public let property: String

    /// If true, this is a null-safe navigation (AQL is generally forgiving).
    public let isNullSafe: Bool

    public init(
        source: any AQLExpression, property: String, isNullSafe: Bool = true,
        origin: SourceOrigin = .init()
    ) {
        self.origin = origin
        self.source = source
        self.property = property
        self.isNullSafe = isNullSafe
    }

    @MainActor
    public func evaluate(in context: AQLExecutionContext) async throws -> (any EcoreValue)? {
        try context.chargeNode()
        let sourceValue = try await source.evaluate(in: context)

        if sourceValue == nil {
            if isNullSafe {
                return nil
            } else {
                throw AQLExecutionError.typeError("Source for navigation '\(property)' is null")
            }
        }

        do {
            return try await context.navigate(from: sourceValue, property: property, range: origin.range)
        } catch {
            try context.rethrowIfLimitExceeded(error)
            // Fall back to a zero-argument service registered by the client, unless the
            // navigation applies to each element of a collection.
            if context.options.dotCalls == .collection || AQLValues.elements(of: sourceValue) == nil,
                let service = context.services.find(
                    name: property, receiver: sourceValue, hasReceiver: true, argumentCount: 0,
                    customOnly: true)
            {
                return try await service.invoke(
                    AQLServiceCall(
                        name: property, receiver: sourceValue, arguments: [], context: context))
            }
            throw error
        }
    }
}

// MARK: - Literal Expression

/// Represents a literal value (String, Integer, Boolean, Real, null).
public struct AQLLiteralExpression: AQLExpression {
    /// Where the expression was written, if known.
    public let origin: SourceOrigin

    public let value: (any EcoreValue)?

    public init(value: (any EcoreValue)?, origin: SourceOrigin = .init()) {
        self.origin = origin
        self.value = value
    }

    @MainActor
    public func evaluate(in context: AQLExecutionContext) async throws -> (any EcoreValue)? {
        try context.chargeNode()
        return value
    }
}

// MARK: - String Interpolation Expression

/// Represents AQL string interpolation: `'some text ${expression} more text'`.
public struct AQLStringInterpolationExpression: AQLExpression {
    /// Where the expression was written, if known.
    public let origin: SourceOrigin

    /// A piece of literal text, optionally followed by an interpolated expression.
    public struct Part: Sendable {
        /// The literal text of the part.
        public let literal: String

        /// The expression whose value follows the literal text, if any.
        public let expression: (any AQLExpression)?

        /// Creates a part of a string interpolation.
        ///
        /// - Parameters:
        ///   - literal: The literal text.
        ///   - expression: The expression whose value follows the text, if any.
        public init(literal: String, expression: (any AQLExpression)? = nil) {
            self.literal = literal
            self.expression = expression
        }
    }

    public let parts: [Part]

    public init(parts: [Part], origin: SourceOrigin = .init()) {
        self.origin = origin
        self.parts = parts
    }

    @MainActor
    public func evaluate(in context: AQLExecutionContext) async throws -> (any EcoreValue)? {
        try context.chargeNode()
        var result = ""

        for part in parts {
            if context.limits != nil {
                try context.ensureWork(context.addingWork(result.utf8.count, part.literal.utf8.count))
            }
            result += part.literal
            if let expr = part.expression {
                let val = try await expr.evaluate(in: context)
                if let val = val {
                    if let limit = context.sizeLimit {
                        let bound = AQLValueSize.interpolationBound(of: val, limit: limit)
                        try context.ensureWork(context.addingWork(result.utf8.count, bound))
                    }
                    result += "\(val)"
                } else {
                    result += "null"
                }
            }
        }

        try context.chargeSize(of: result)
        return result
    }
}
