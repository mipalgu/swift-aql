import ECore
import EMFBase
import Testing

@testable import AQL

/// Checks package resolution against two independent homonyms and a cross-package subtype.
///
/// The fixture uses only in-memory classifiers, so no resource lookup can hide
/// an incorrect match by simple name.
@MainActor
struct AQLTypeBindingsTests {
    /// The two unrelated Node declarations.
    let node = EClass(name: "Node")
    /// The Node in a subpackage.
    let other = EClass(name: "Node")
    /// The leaf inherits only from the first Node.
    let leaf: EClass
    /// The package of the first Node.
    let base: EPackage
    /// The package containing the nested package and the leaf.
    let extensionPackage: EPackage
    /// The context shared by the expressions within one test.
    let context = AQLExecutionContext(options: .standard)

    /// Constructs declarations and registers the same instances with the context.
    init() async {
        var root = EPackage(name: "base", nsURI: "urn:base", nsPrefix: "b")
        root.eClassifiers.append(node)
        var nested = EPackage(name: "inner", nsURI: "urn:inner", nsPrefix: "i")
        nested.eClassifiers.append(other)
        var outer = EPackage(name: "outer", nsURI: "urn:outer", nsPrefix: "o")
        var derived = EClass(name: "Leaf")
        derived.eSuperTypes.append(node)
        leaf = derived
        outer.eClassifiers.append(derived)
        outer.eClassifiers.append(EEnum(name: "Mode", literals: [EEnumLiteral(name: "active", value: 0)]))
        outer.eSubpackages.append(nested)
        base = root
        extensionPackage = outer
        context.typeBindings = AQLTypeBindings(packages: [root, outer])
        let resource = Resource()
        for (name, type) in [("first", node), ("second", other), ("derived", derived)] {
            let instance = DynamicEObject(eClass: type)
            context.setVariable(name, value: instance)
            await resource.add(instance)
        }
        context.addResource(resource)
    }

    /// Parses an expression and evaluates it against the fixture.
    ///
    /// - Parameter text: The AQL expression.
    /// - Returns: The value of the expression.
    /// - Throws: A parsing or evaluation error.
    func evaluate(_ text: String) async throws -> (any EcoreValue)? {
        let expression = try #require(AQLParser().parse(text).expression)
        return try await expression.evaluate(in: context)
    }

    /// Checks exact, transitive and unrelated classifier identities.
    @Test func classifierIdentity() async throws {
        let bindings = try #require(context.typeBindings)
        #expect(try bindings.resolve("base::Node").classifierID == node.id)
        #expect(try bindings.resolve("Leaf").classifierID == leaf.id)
        #expect(try await evaluate("first.oclIsTypeOf(base::Node)") as? Bool == true)
        #expect(try await evaluate("second.oclIsTypeOf(base::Node)") as? Bool == false)
        #expect(try await evaluate("derived.oclIsTypeOf(base::Node)") as? Bool == false)
        #expect(try await evaluate("derived.oclIsKindOf(base::Node)") as? Bool == true)
        #expect(try await evaluate("derived.oclIsKindOf(outer::inner::Node)") as? Bool == false)
        #expect(try await evaluate("second.oclIsKindOf(outer::inner::Node)") as? Bool == true)
    }

    /// All reflective forms keep the identity of the original classifier.
    @Test func reflectiveArguments() async throws {
        context.setVariable("target", value: other)
        #expect(try await evaluate("first.oclIsTypeOf(target)") as? Bool == false)
        #expect(try await evaluate("second.oclIsTypeOf(target)") as? Bool == true)
        #expect(try await evaluate("derived.oclIsKindOf(first.eClass())") as? Bool == true)
        #expect(try await evaluate("derived.oclIsKindOf(second.eClass())") as? Bool == false)
    }

    /// Nested paths denote packages when followed by a classifier, and enum literals stay literals.
    @Test func collectionsAndExtents() async throws {
        #expect(try await evaluate("Sequence{first,second,derived}->filter(base::Node)->size()") as? Int == 2)
        #expect(try await evaluate("base::Node.allInstances()->size()") as? Int == 2)
        #expect(try await evaluate("outer::inner::Node.allInstances()->size()") as? Int == 1)
        #expect(try await evaluate("outer::Mode::active") as? String == "active")
    }

    /// An unchecked identifier cannot silently select a homonym.
    @Test(arguments: ["bad::Node", "base::Missing", "outer::inner::Missing", "Node", "bad::String"])
    func diagnoses(_ name: String) async throws {
        do {
            _ = try await evaluate("first.oclIsKindOf(\(name))")
            Issue.record("Expected a type diagnostic for \(name)")
        } catch AQLExecutionError.typeError(let message) {
            #expect(message.contains(name))
        }
    }

    /// Explicit aliases select a package even when its name occurs in another model.
    @Test func aliases() throws {
        let bindings = AQLTypeBindings(aliases: ["one": base, "two": extensionPackage])
        #expect(try bindings.resolve("one::Node").classifierID == node.id)
        #expect(try bindings.resolve("two::inner::Node").classifierID == other.id)
        var duplicate = EPackage(name: "base", nsURI: "urn:duplicate", nsPrefix: "b")
        duplicate.eClassifiers.append(other)
        let collision = AQLTypeBindings(packages: [base, duplicate])
        #expect(throws: AQLExecutionError.self) { try collision.resolve("base::Node") }
    }

    /// Native Ecore and primitive types remain available with checked model types.
    @Test func nativeAndUnbound() async throws {
        #expect(try await evaluate("first.eClass().oclIsKindOf(ecore::EClassifier)") as? Bool == true)
        #expect(try await evaluate("'a'.oclIsTypeOf(String)") as? Bool == true)
        #expect(try await evaluate("derived.oclIsKindOf(ecore::EObject)") as? Bool == true)
        context.typeBindings = nil
        #expect(try await evaluate("second.oclIsKindOf(base::Node)") as? Bool == true)
    }

    /// Failure diagnostics name the complete nested reference.
    @Test(arguments: ["outer::inner::Missing.allInstances()", "outer::Mode::missing", "first.oclAsType(outer::inner::Node)"])
    func invalidReferences(_ expression: String) async throws {
        await #expect(throws: AQLExecutionError.self) { try await evaluate(expression) }
    }

    /// Descriptors supplied by clients are subject to the same bindings as parsed names.
    @Test func typeVariables() async throws {
        context.setVariable("target", value: AQLTypeDescriptor(qualifiedName: "base::Node"))
        #expect(try await evaluate("second.oclIsTypeOf(target)") as? Bool == false)
        #expect(try await evaluate("target.allInstances()->size()") as? Int == 2)
        context.setVariable("target", value: EClass(name: "Node"))
        await #expect(throws: AQLExecutionError.self) { try await evaluate("first.oclIsTypeOf(target)") }
    }

    /// A package path cannot be replaced by the local name of its leaf package.
    @Test func nestedType() async throws {
        let resolved = try #require(try await evaluate("outer::inner::Node") as? AQLTypeDescriptor)
        #expect(resolved.classifierID == other.id)
        #expect(resolved.qualifiedName == "outer::inner::Node")
        await #expect(throws: AQLExecutionError.self) { try await evaluate("inner::Node") }
    }

    /// An unrelated model class named EClass must not satisfy an Ecore metaclass test.
    @Test func nativeHomonym() async throws {
        var model = EPackage(name: "model", nsURI: "urn:model", nsPrefix: "m")
        let homonym = EClass(name: "EClass")
        model.eClassifiers.append(homonym)
        context.typeBindings = AQLTypeBindings(packages: [model])
        context.setVariable("element", value: DynamicEObject(eClass: homonym))
        #expect(try await evaluate("element.oclIsKindOf(ecore::EClass)") as? Bool == false)
        #expect(try await evaluate("element.oclIsTypeOf(ecore::EClass)") as? Bool == false)
        #expect(try await evaluate("element.oclIsTypeOf(model::EClass)") as? Bool == true)
        #expect(try await evaluate("element.eClass().oclIsTypeOf(ecore::EClass)") as? Bool == true)
    }

    /// An unqualified primitive still denotes its native value when used in a type operation.
    @Test func primitiveHomonym() async throws {
        var model = EPackage(name: "model", nsURI: "urn:model", nsPrefix: "m")
        let homonym = EClass(name: "String")
        model.eClassifiers.append(homonym)
        context.typeBindings = AQLTypeBindings(packages: [model])
        context.setVariable("element", value: DynamicEObject(eClass: homonym))
        #expect(try await evaluate("'abc'.oclIsTypeOf(String)") as? Bool == true)
        #expect(try await evaluate("element.oclIsTypeOf(String)") as? Bool == false)
        #expect(try await evaluate("element.oclIsTypeOf(model::String)") as? Bool == true)
    }
}
