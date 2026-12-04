//
//  AQLArbitraryPrecisionModelTests.swift
//  AQL
//
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import ECore
import EMFBase
import Foundation
import Testing

@testable import AQL

/// Evaluates AQL over a model whose attributes hold arbitrary precision numbers.
@MainActor
@Suite("AQL over models with arbitrary precision attributes")
struct AQLArbitraryPrecisionModelTests {
    /// The namespace URI of the ledger metamodel.
    static let ledgerURI = "http://www.example.org/aql/ledger"

    /// The Ecore document of a metamodel whose accounts hold arbitrary precision numbers.
    static let metamodel = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ecore:EPackage xmi:version="2.0" xmlns:xmi="http://www.omg.org/XMI"
            xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
            xmlns:ecore="http://www.eclipse.org/emf/2002/Ecore"
            name="ledger" nsURI="\(ledgerURI)" nsPrefix="ledger">
          <eClassifiers xsi:type="ecore:EClass" name="Ledger">
            <eStructuralFeatures xsi:type="ecore:EReference" name="accounts" upperBound="-1"
                eType="#//Account" containment="true"/>
          </eClassifiers>
          <eClassifiers xsi:type="ecore:EClass" name="Account">
            <eStructuralFeatures xsi:type="ecore:EAttribute" name="name"
                eType="ecore:EDataType http://www.eclipse.org/emf/2002/Ecore#//EString"/>
            <eStructuralFeatures xsi:type="ecore:EAttribute" name="total"
                eType="ecore:EDataType http://www.eclipse.org/emf/2002/Ecore#//EBigInteger"/>
            <eStructuralFeatures xsi:type="ecore:EAttribute" name="totals" upperBound="-1"
                eType="ecore:EDataType http://www.eclipse.org/emf/2002/Ecore#//EBigInteger"/>
            <eStructuralFeatures xsi:type="ecore:EAttribute" name="rate"
                eType="ecore:EDataType http://www.eclipse.org/emf/2002/Ecore#//EBigDecimal"/>
          </eClassifiers>
        </ecore:EPackage>
        """

    /// The XMI document of a ledger with three accounts.
    static let model = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ledger:Ledger xmi:version="2.0" xmlns:xmi="http://www.omg.org/XMI" xmlns:ledger="\(ledgerURI)">
          <accounts name="large" total="\(ArbitraryPrecision.largestUnsigned)" \
        totals="\(ArbitraryPrecision.twoTo128) 1 \(ArbitraryPrecision.belowSmallestInt64)" \
        rate="\(ArbitraryPrecision.thirtyDigits)"/>
          <accounts name="small" total="42" totals="3 1 2" rate="2.5"/>
          <accounts name="negative" total="\(ArbitraryPrecision.belowSmallestInt64)" totals="7" \
        rate="-\(ArbitraryPrecision.thirtyDigits)"/>
        </ledger:Ledger>
        """

    /// A context in which `ledger` is the root of the model and `large`, `small` and
    /// `negative` are its accounts.
    static func context() async throws -> AQLExecutionContext {
        let metamodelResource = try await XMIParser().parse(metamodel, uri: "memory:/ledger.ecore")
        let packageObject = try #require(await metamodelResource.getRootObjects().first)
        let package = try await metamodelResource.createEPackage(from: packageObject)
        let set = ResourceSet()
        await set.registerMetamodel(package, uri: ledgerURI)
        let resource = try await XMIParser(resourceSet: set).parse(model, uri: "memory:/ledger.xmi")
        let engine = ECoreExecutionEngine(models: [:])
        await engine.registerResource(resource, alias: "model")
        let context = AQLExecutionContext(executionEngine: engine, options: .standard)
        context.addResource(resource)
        let ledger = try #require(await resource.getRootObjects().first)
        context.setVariable("ledger", value: ledger)
        let accounts = try #require(try await context.navigate(from: ledger, property: "accounts") as? EcoreValueArray)
        for (name, account) in zip(["large", "small", "negative"], accounts.values) {
            context.setVariable(name, value: account)
        }
        return context
    }

    /// Evaluates AQL text over the ledger.
    static func value(of source: String, in context: AQLExecutionContext) async throws -> (any EcoreValue)? {
        let parsed = AQLParser().parse(source)
        let expression = try #require(parsed.expression, "\(parsed.diagnostics)")
        return try await expression.evaluate(in: context)
    }

    /// Expressions over the ledger and the text of their values.
    nonisolated static let examples: [(String, String)] = [
        ("large.total", ArbitraryPrecision.largestUnsigned),
        ("large.total + 1", "18446744073709551616"),
        ("large.total - small.total", "18446744073709551573"),
        ("large.total * 2", "36893488147419103230"),
        ("large.total div 2", "9223372036854775807"),
        ("large.total mod 10", "5"),
        ("-negative.total", "9223372036854775809"),
        ("large.total > \(Int.max)", "true"),
        ("negative.total < small.total", "true"),
        ("large.total - 1 = large.total", "false"),
        ("large.total = large.total + 0", "true"),
        ("small.total = 42", "true"),
        ("small.total.oclIsKindOf(Integer)", "true"),
        ("large.total.oclIsKindOf(Integer)", "true"),
        ("large.rate.oclIsKindOf(Real)", "true"),
        ("large.total.toString()", ArbitraryPrecision.largestUnsigned),
        ("'total: ' + large.total", "total: " + ArbitraryPrecision.largestUnsigned),
        ("large.rate", ArbitraryPrecision.thirtyDigits),
        ("large.rate * 2", "2469135780.24691357802469135782"),
        ("large.rate + negative.rate", "0"),
        ("large.rate > small.rate", "true"),
        ("large.rate.floor()", "1234567890"),
        ("negative.rate.abs() = large.rate", "true"),
        ("small.rate * 2 = 5", "true"),
        ("large.totals->sum()", "340282366920938463454151235394913435648"),
        ("large.totals->max()", ArbitraryPrecision.twoTo128),
        ("large.totals->min()", ArbitraryPrecision.belowSmallestInt64),
        ("large.totals->sortedBy(x | x)->first()", ArbitraryPrecision.belowSmallestInt64),
        ("large.totals->at(small.totals->at(3) + 1)", ArbitraryPrecision.belowSmallestInt64),
        ("large.totals->includes(1)", "true"),
        ("ledger.accounts->sortedBy(a | a.total)->collect(a | a.name)->first()", "negative"),
        ("ledger.accounts->select(a | a.total > \(Int.max))->collect(a | a.name)->first()", "large"),
        ("ledger.accounts->collect(a | a.total)->sum()", "9223372036854775848"),
        ("ledger.accounts->collect(a | a.total)->asSet()->size()", "3"),
        ("ledger.accounts->select(a | a.rate < 0)->size()", "1"),
    ]

    @Test("AQL evaluates exactly over arbitrary precision attributes")
    func evaluate() async throws {
        let context = try await Self.context()
        for (source, expected) in Self.examples {
            let result = try await Self.value(of: source, in: context)
            #expect(AQLValues.description(of: result) == expected, "\(source)")
        }
    }

    @Test("Attribute values within the range of Int are Int values")
    func smallValuesStayInt() async throws {
        let context = try await Self.context()
        #expect(try await Self.value(of: "small.total", in: context) is Int)
        #expect(try await Self.value(of: "small.total + 1", in: context) as? Int == 43)
        #expect(try await Self.value(of: "small.totals->sum()", in: context) as? Int == 6)
        #expect(AQLValues.areEqual(try await Self.value(of: "small.rate", in: context), 2.5))
        #expect(try await Self.value(of: "large.total", in: context) is EBigInteger)
        #expect(try await Self.value(of: "large.rate", in: context) is EBigDecimal)
    }

    @Test("An index beyond the range of Int fails without trapping")
    func outOfRangeIndex() async throws {
        let context = try await Self.context()
        await #expect(throws: AQLExecutionError.self) {
            try await Self.value(of: "large.totals->at(large.total)", in: context)
        }
    }
}
