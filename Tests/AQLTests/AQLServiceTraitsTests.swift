//
//  AQLServiceTraitsTests.swift
//  AQL
//
//  Created by Rene Hexel on 17/12/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import Foundation
import Testing

@testable import AQL

/// The article that presents the traits to callers.
private let articleURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources").appendingPathComponent("AQL").appendingPathComponent("AQL.docc")
    .appendingPathComponent("EvaluationLimits.md")

@Suite("AQL service traits")
struct AQLServiceTraitsTests {
    /// The names of all services of the standard library, from its providers.
    static let serviceNames: [String] = Array(
        Set(AQLStandardLibrary.providers.flatMap { $0.services.map(\.name) })
    ).sorted()

    @Test("every service of the standard library is classified")
    func everyServiceClassified() {
        for name in Self.serviceNames {
            #expect(AQLStandardLibrary.serviceTraits[name] != nil, "\(name) is not classified")
        }
    }

    @Test("every service of the standard library states its traits where it is registered")
    func everyOverloadClassified() {
        for provider in AQLStandardLibrary.providers {
            for service in provider.services {
                #expect(!service.traits.contains(.unclassified), "\(service.name) on \(service.receiver)")
            }
        }
    }

    @Test("a service registered without traits is unclassified, and an alias keeps its traits")
    func unclassifiedByDefault() {
        let plain = AQLService("plain") { _ in nil }
        #expect(plain.traits == .unclassified)
        #expect(AQLService("exact", arity: 1) { _ in nil }.traits == .unclassified)
        #expect(AQLService("modifying", modifiesModels: true) { _ in nil }.traits == .unclassified)
        let classified = AQLService("classified", traits: .reflects) { _ in nil }
        #expect(classified.aliased(as: "other").traits == .reflects)
    }

    @Test("the classification by name is the union over the services of the name")
    func unionByName() {
        var union: [String: AQLServiceTraits] = [:]
        for provider in AQLStandardLibrary.providers {
            for service in provider.services { union[service.name, default: []].formUnion(service.traits) }
        }
        #expect(union == AQLStandardLibrary.serviceTraits)
        #expect(AQLStandardLibrary.serviceTraits["add"] == .enlargesResult)
        #expect(AQLStandardLibrary.serviceTraits["toString"] == [.enlargesResult, .reflects])
        for name in ["oclIsKindOf", "oclIsTypeOf", "oclAsType", "filter"] {
            #expect(AQLStandardLibrary.serviceTraits[name] == .reflects, "\(name)")
        }
    }

    @Test("only services of the standard library are classified")
    func noStaleClassification() {
        let names = Set(Self.serviceNames)
        for name in AQLStandardLibrary.serviceTraits.keys {
            #expect(names.contains(name), "\(name) is classified but is not a service")
        }
    }

    @Test("every collection operation is classified", arguments: AQLCollectionExpression.Operation.allCases)
    func everyOperationClassified(_ operation: AQLCollectionExpression.Operation) {
        #expect(AQLStandardLibrary.serviceTraits[operation.rawValue] != nil)
    }

    @Test("every operator is classified")
    func everyOperatorClassified() {
        for op in AQLBinaryExpression.Operator.allCases {
            #expect(AQLStandardLibrary.binaryOperatorTraits[op] != nil, "\(op.rawValue)")
        }
        for op in AQLUnaryExpression.Operator.allCases {
            #expect(AQLStandardLibrary.unaryOperatorTraits[op] != nil, "\(op.rawValue)")
        }
    }

    @Test("services that take an iterator are classified as iterating")
    func iteratorsClassified() {
        for name in ["select", "reject", "collect", "any", "exists", "forAll", "one", "isUnique", "sortedBy", "closure"] {
            #expect(AQLStandardLibrary.serviceTraits[name]?.contains(.iterates) == true, "\(name)")
        }
        #expect(AQLStandardLibrary.serviceTraits["size"] == [])
    }

    @Test("services with regular expressions, growing results and reflection are classified as such")
    func spotChecks() {
        let traits = AQLStandardLibrary.serviceTraits
        for name in ["replace", "replaceAll", "matches"] {
            #expect(traits[name]?.contains(.usesRegularExpressions) == true, "\(name)")
        }
        for name in ["substituteAll", "replaceAll", "collect", "closure", "toString", "sum"] {
            #expect(traits[name]?.contains(.enlargesResult) == true, "\(name)")
        }
        for name in ["eClass", "eContainer", "eInverse", "allInstances", "eGet", "eAllContents", "siblings"] {
            #expect(traits[name]?.contains(.reflects) == true, "\(name)")
        }
        #expect(AQLStandardLibrary.binaryOperatorTraits[.add]?.contains(.enlargesResult) == true)
        #expect(AQLStandardLibrary.binaryOperatorTraits[.equals] == [])
    }

    /// The words with which the article names each trait.
    static let labels: [(AQLServiceTraits, String)] = [
        (.enlargesResult, "enlarges"), (.usesRegularExpressions, "regular expression"), (.reflects, "reflects"),
        (.iterates, "iterates"),
    ]

    /// The trait words of the table row that starts with the given cell, or `nil` if the
    /// article has no such row.
    static func row(_ cell: String, in article: String) -> Set<String>? {
        let prefix = "| `\(cell)` |"
        guard let line = article.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { return nil }
        let words = line.dropFirst(prefix.count).split(separator: "|").first.map(String.init) ?? ""
        let trimmed = words.trimmingCharacters(in: .whitespaces)
        guard trimmed != "none" else { return [] }
        return Set(trimmed.components(separatedBy: ", "))
    }

    /// The trait words of a set of traits.
    static func words(_ traits: AQLServiceTraits) -> Set<String> {
        Set(labels.filter { traits.contains($0.0) }.map(\.1))
    }

    @Test("the article lists every service and operator with its traits")
    func articleListsTraits() throws {
        let article = try String(contentsOf: articleURL, encoding: .utf8)
        for name in Self.serviceNames {
            let traits = try #require(AQLStandardLibrary.serviceTraits[name])
            #expect(Self.row(name, in: article) == Self.words(traits), "the article's row for \(name)")
        }
        for op in AQLBinaryExpression.Operator.allCases {
            let traits = try #require(AQLStandardLibrary.binaryOperatorTraits[op])
            #expect(Self.row("a \(op.rawValue) b", in: article) == Self.words(traits), "the row for \(op.rawValue)")
        }
        for op in AQLUnaryExpression.Operator.allCases {
            let traits = try #require(AQLStandardLibrary.unaryOperatorTraits[op])
            #expect(Self.row("\(op.rawValue) a", in: article) == Self.words(traits), "the row for \(op.rawValue)")
        }
    }
}
