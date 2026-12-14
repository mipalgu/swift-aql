import ECore
import EMFBase

/// Resolves AQL type names against the packages of a model.
///
/// Build the bindings from the same packages that supplied the classes of
/// the model objects. A qualified name follows the full path from a root
/// package to a classifier. An unqualified classifier must be unique.
/// Install the bindings on ``AQLExecutionContext/typeBindings`` to check
/// names when expressions are evaluated.
public struct AQLTypeBindings: Sendable {
    /// The conventional package qualifier for the native Ecore vocabulary.
    private static let ecore = "ecore"

    /// The primitive and collection names recognised without a model.
    private static let primitives = AQLBuiltInType.strings.union(AQLBuiltInType.booleans)
        .union(AQLBuiltInType.integers).union(AQLBuiltInType.reals).union(AQLBuiltInType.collections)
        .union([AQLBuiltInType.any, AQLEcoreMetaTypes.root])

    /// Classifier identities under each simple or fully qualified name.
    private var names: [String: Set<EUUID>] = [:]

    /// A qualified descriptor for each classifier passed as a reflective argument.
    private var classifiers: [EUUID: AQLTypeDescriptor] = [:]

    /// The legal literal names of each enumeration.
    private var enumerations: [EUUID: Set<String>] = [:]

    /// Creates bindings using each root package's name.
    ///
    /// Duplicate paths are retained so that an ambiguous lookup reports an error.
    ///
    /// - Parameter packages: The roots of the package trees to search.
    public init(packages: [EPackage]) {
        for package in packages { register(package, path: package.name) }
    }

    /// Creates bindings with explicit aliases for the root packages.
    ///
    /// The alias replaces the root name. Subpackages retain their own names.
    ///
    /// - Parameter aliases: The packages indexed by the names used in expressions.
    public init(aliases: [String: EPackage]) {
        for (alias, package) in aliases.sorted(by: { $0.key < $1.key }) { register(package, path: alias) }
    }

    /// Indexes the declarations of one package and its descendants.
    ///
    /// - Parameters:
    ///   - package: The package containing the declarations.
    ///   - path: The full path, including the chosen root name.
    private mutating func register(_ package: EPackage, path: String) {
        for classifier in package.eClassifiers {
            let descriptor = AQLTypeDescriptor(packageName: path, typeName: classifier.name, classifierID: classifier.id)
            names[classifier.name, default: []].insert(classifier.id)
            names[descriptor.qualifiedName, default: []].insert(classifier.id)
            classifiers[classifier.id] = descriptor
            if let enumeration = classifier as? EEnum {
                enumerations[classifier.id] = Set(enumeration.literals.map(\.name))
            }
        }
        for child in package.eSubpackages {
            register(child, path: path + AQLSyntax.packageSeparator + child.name)
        }
    }

    /// Resolves a type without discarding its package qualification.
    ///
    /// For example, `base::Node` matches objects of that class and, for
    /// ``AQLTypeDescriptor/isKind(_:)``, subclasses declared in other packages.
    ///
    /// - Parameter name: A simple name or a package path ending in a classifier name.
    /// - Returns: A descriptor for the classifier or built-in type.
    /// - Throws: ``AQLExecutionError/typeError(_:)`` for an unknown or ambiguous type.
    public func resolve(_ name: String) throws -> AQLTypeDescriptor {
        let type = AQLTypeDescriptor(qualifiedName: name)
        let native = type.packageName == Self.ecore
        if (native || type.packageName == nil) && (Self.primitives.contains(type.typeName)
            || ((native || names[name] == nil) && AQLEcoreMetaTypes.superTypes[type.typeName] != nil))
        {
            return AQLTypeDescriptor(packageName: type.packageName, typeName: type.typeName, classifierID: nil)
        }
        if let matches = names[name] {
            guard matches.count == 1, let id = matches.first else {
                throw AQLExecutionError.typeError("Ambiguous type '\(name)'")
            }
            return AQLTypeDescriptor(packageName: type.packageName, typeName: type.typeName, classifierID: id)
        }
        throw AQLExecutionError.typeError("Unknown type '\(name)'")
    }

    /// Checks a runtime type argument against the declarations available here.
    ///
    /// - Parameter value: A descriptor, a reflective classifier, or another service argument.
    /// - Returns: A checked descriptor for a type, or the original argument otherwise.
    /// - Throws: A type error for a classifier outside these bindings or an invalid name.
    func checked(_ value: (any EcoreValue)?) throws -> (any EcoreValue)? {
        if let descriptor = value as? AQLTypeDescriptor {
            if let id = descriptor.classifierID {
                guard classifiers[id] != nil else { throw AQLExecutionError.typeError("Unbound type '\(descriptor.qualifiedName)'") }
                return descriptor
            }
            return try resolve(descriptor.qualifiedName)
        }
        if let classifier = value as? any EClassifier {
            guard let descriptor = classifiers[classifier.id] else {
                throw AQLExecutionError.typeError("Unbound classifier '\(classifier.name)'")
            }
            return descriptor
        }
        return value
    }

    /// Disambiguates a nested classifier path and a qualified enumeration literal.
    ///
    /// - Parameters:
    ///   - owner: The package path or the qualified enumeration name.
    ///   - member: The last segment of the expression.
    /// - Returns: The selected descriptor or the literal's textual value.
    /// - Throws: A type error when no unique declaration supplies the member.
    func reference(owner: String, member: String) throws -> any EcoreValue {
        let path = owner + AQLSyntax.packageSeparator + member
        if let matches = names[owner], matches.contains(where: { enumerations[$0]?.contains(member) == true }) {
            guard matches.count == 1, names[path] == nil else {
                throw AQLExecutionError.typeError("Ambiguous reference '\(path)'")
            }
            return member
        }
        return try resolve(path)
    }
}
