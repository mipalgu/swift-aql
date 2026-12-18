//
//  AQLExecutionContext.swift
//  AQL
//
//  Created by Rene Hexel on 27/12/2025.
//  Copyright (c) 2025 Rene Hexel. All rights reserved.
//

import ECore
import EMFBase
import Foundation
import OrderedCollections

/// Execution context for Acceleo Query Language (AQL) expressions.
///
/// The AQL execution context manages variables, model access, and the delegation
/// of computation to the underlying `ECoreExecutionEngine`. AQL focuses on
/// efficient querying and navigation without side effects.
///
/// The context evaluates expressions with the ``options`` it holds. Contexts created with
/// ``init(executionEngine:options:serviceProviders:)`` or ``init(options:unsetFeatureReads:serviceProviders:)``
/// use the options given; contexts created with the initialisers of version 0.6 use
/// ``AQLOptions/legacy`` so that they keep computing what they computed in that version.
///
/// ## Architecture
///
/// - **Coordination**: Handled on `@MainActor`.
/// - **Computation**: Delegated to `ECoreExecutionEngine` actor.
///
/// ## Example Usage
///
/// ```swift
/// let engine = ECoreExecutionEngine(...)
/// let context = AQLExecutionContext(executionEngine: engine, options: .standard)
/// context.setVariable("self", value: myObject)
/// let result = try await expression.evaluate(in: context)
/// ```
@MainActor
public final class AQLExecutionContext: Sendable {

    // MARK: - Properties

    /// The underlying ECore execution engine for heavy computation.
    public let executionEngine: ECoreExecutionEngine

    /// Variable bindings in the current execution scope.
    private var variables: [String: (any EcoreValue)?] = [:]

    /// Scope stack for nested variable contexts.
    private var scopeStack: [[String: (any EcoreValue)?]] = []

    /// Debug mode flag.
    public var debug: Bool = false

    /// The warnings reported while evaluating expressions in this context, oldest first.
    ///
    /// Evaluation reports a warning with the code ``AQLDiagnosticCode/dotCallOnElements`` and
    /// the range of the call when a dot call on a collection reaches an element that has no
    /// service of the name while the collection has one (see ``AQLDotCalls/eachElement``).
    /// A navigation or another dot call on a collection that leaves out elements without the
    /// feature or the service reports a warning with the code
    /// ``AQLDiagnosticCode/featureNotFound`` or ``AQLDiagnosticCode/serviceNotFound`` for each
    /// type of element left out, unless strict mode raises an error because no element has it.
    /// The diagnostics accumulate across evaluations: a client that wants the warnings of a
    /// single evaluation calls ``clearDiagnostics()`` before it. A diagnostic equal to one
    /// already held (with the same severity, code, message and range) is not added again, so
    /// evaluating the same expressions repeatedly does not make the list grow. A warning
    /// stays even if the evaluation that reported it then fails.
    public private(set) var diagnostics: [SourceDiagnostic] = []

    /// The diagnostics held in ``diagnostics``, for finding repeated reports quickly.
    private var reportedDiagnostics: Set<SourceDiagnostic> = []

    /// The services callable from expressions evaluated in this context.
    ///
    /// The registry starts with the standard library; use ``register(_:)`` to add services.
    public private(set) var services: AQLServiceRegistry

    /// The packages used to check type names when evaluating expressions.
    ///
    /// With the default `nil`, type arguments match by simple classifier name.
    /// Bind the model packages before evaluating a query to distinguish homonyms
    /// and report unresolved or ambiguous type names.
    public var typeBindings: AQLTypeBindings?

    /// The resources searched by services that need the whole model (`eContainer`, `allInstances`, ...).
    public private(set) var resources: [Resource] = []

    /// The options that choose between the current behaviour and that of version 0.6.
    ///
    /// Changing ``AQLOptions/containerLookup`` drops the containers cached while
    /// ``cachesContainmentIndex`` is on.
    public var options: AQLOptions {
        didSet {
            if options.containerLookup != oldValue.containerLookup { invalidateContainmentIndex() }
        }
    }

    /// Whether `indexOf` and `lastIndexOf` on collections return 1-based positions (0 if absent) as AQL specifies.
    ///
    /// The default (`true`) follows the
    /// [AQL specification](https://eclipse.dev/acceleo/documentation/). Set it to `false` to get
    /// the earlier behaviour of this package: 0-based positions, -1 if absent.
    public var usesOneBasedIndexOf: Bool = true

    /// Whether the containers found by containment queries are cached between calls.
    ///
    /// Without caching, every call of `eContainer()`, `ancestors()`, `siblings()`,
    /// `precedingSiblings()` or `followingSiblings()` asks the registered resources for the
    /// container of each object it looks at, so the answers always reflect the current models.
    /// With caching, each object's container is looked up once and reused until the models
    /// may have changed, which saves the lookups when the same objects are queried repeatedly.
    /// When ``AQLOptions/containerLookup`` is ``AQLContainerLookup/registeredObjects``, the
    /// containers of all registered objects are found together and reused in the same way.
    ///
    /// The cache is dropped when a resource is added with ``addResource(_:)``, after each call
    /// of a service that declares [`AQLService.modifiesModels`](https://mipalgu.github.io/swift-aql/documentation/aql/aqlservice/modifiesmodels/), and when caching is switched
    /// off. Any other change to the registered models while caching is on (for example by
    /// code that sets features through a [`Resource`](https://mipalgu.github.io/swift-ecore/documentation/ecore/resource/) between evaluations) must be followed
    /// by a call of ``invalidateContainmentIndex()``.
    public var cachesContainmentIndex: Bool = false {
        didSet {
            if !cachesContainmentIndex { invalidateContainmentIndex() }
        }
    }

    /// The containers looked up while caching, keyed by child identifier (`nil` for none).
    private var cachedContainers: [EUUID: (any EObject)?] = [:]

    /// The containers found among the registered objects while caching, keyed by child
    /// identifier.
    private var containmentIndex: [EUUID: any EObject]?

    /// How many times the registered resources have been asked for a container.
    private(set) var containerLookups = 0

    /// The recorder of the model reads made while dependencies are recorded.
    ///
    /// Nothing is recorded unless a frame is open, which only
    /// ``recordingDependencies(_:)`` and the incremental evaluators of this package do.
    var dependencyRecorder = ModelDependencyRecorder()

    /// The limits on the work of the evaluations in this context, or `nil` (the default)
    /// for none.
    ///
    /// Setting limits lets evaluations continue until ``workUsed`` reaches the new limit,
    /// even if comparisons had used up the work that the old limits allowed.
    public var limits: AQLEvaluationLimits? {
        didSet { comparisonsExhaustedWork = false }
    }

    /// The work that evaluations in this context have done since the context was created or
    /// ``resetWorkUsed()`` was last called.
    ///
    /// The work used never exceeds ``AQLEvaluationLimits/maximumWork`` when that is positive,
    /// and stays zero when it is not.
    public private(set) var workUsed = 0

    /// Whether comparisons have used up all the work that remained, so that every later
    /// charge fails until ``resetWorkUsed()`` is called or ``limits`` are set.
    private var comparisonsExhaustedWork = false

    /// The size of the largest value charged to ``workUsed``, including one whose charge
    /// exceeded the limit.
    ///
    /// The size of a string is exact; that of a collection is measured only up to just above
    /// the work that remained.
    private(set) var largestCharge = 0

    // MARK: - Initialisation

    /// Creates a new AQL execution context with the given options.
    ///
    /// - Parameters:
    ///   - executionEngine: The ECore execution engine to delegate to.
    ///   - options: The options to evaluate expressions with, such as ``AQLOptions/standard``.
    ///   - serviceProviders: Providers to register immediately (earlier entries have lower precedence).
    public init(
        executionEngine: ECoreExecutionEngine,
        options: AQLOptions,
        serviceProviders: [any AQLServiceProvider] = []
    ) {
        self.executionEngine = executionEngine
        self.options = options
        self.services = Self.registry(of: serviceProviders)
    }

    /// Creates a new AQL execution context with the given options and limits.
    ///
    /// - Parameters:
    ///   - executionEngine: The ECore execution engine to delegate to.
    ///   - options: The options to evaluate expressions with, such as ``AQLOptions/standard``.
    ///   - limits: The limits on the work of evaluations, or `nil` for none.
    ///   - serviceProviders: Providers to register immediately (earlier entries have lower precedence).
    public convenience init(
        executionEngine: ECoreExecutionEngine,
        options: AQLOptions,
        limits: AQLEvaluationLimits?,
        serviceProviders: [any AQLServiceProvider] = []
    ) {
        self.init(executionEngine: executionEngine, options: options, serviceProviders: serviceProviders)
        self.limits = limits
    }

    /// Creates a new AQL execution context that behaves as in version 0.6.
    ///
    /// The context evaluates expressions with ``AQLOptions/legacy``.
    ///
    /// - Parameters:
    ///   - executionEngine: The ECore execution engine to delegate to.
    ///   - serviceProviders: Providers to register immediately (earlier entries have lower precedence).
    @available(
        *, deprecated,
        message: "Use init(executionEngine:options:serviceProviders:); pass options: .legacy to keep the behaviour of version 0.6"
    )
    public init(
        executionEngine: ECoreExecutionEngine,
        serviceProviders: [any AQLServiceProvider] = []
    ) {
        self.executionEngine = executionEngine
        self.options = .legacy
        self.services = Self.registry(of: serviceProviders)
    }

    /// Creates a new AQL execution context with an execution engine of its own and the given
    /// options.
    ///
    /// The context creates an [`ECoreExecutionEngine`](https://mipalgu.github.io/swift-ecore/documentation/ecore/ecoreexecutionengine/) without registered models, which suits
    /// expressions that only navigate the objects bound to their variables. Unless told
    /// otherwise, the engine reads an unset feature as its default value, as the Eclipse
    /// Modeling Framework does; pass [`UnsetFeatureReads.undefined`](https://mipalgu.github.io/swift-ecore/documentation/ecore/unsetfeaturereads/undefined/) to read unset features
    /// as `nil` instead.
    ///
    /// - Parameters:
    ///   - options: The options to evaluate expressions with, such as ``AQLOptions/standard``.
    ///   - unsetFeatureReads: How navigation reads features that have not been set.
    ///   - serviceProviders: Providers to register immediately (earlier entries have lower precedence).
    public convenience init(
        options: AQLOptions,
        unsetFeatureReads: UnsetFeatureReads = .defaults,
        serviceProviders: [any AQLServiceProvider] = []
    ) {
        self.init(
            executionEngine: ECoreExecutionEngine(models: [:], unsetFeatureReads: unsetFeatureReads),
            options: options, serviceProviders: serviceProviders)
    }

    /// Creates a new AQL execution context with an execution engine of its own, the given
    /// options and the given limits.
    ///
    /// The engine is created as ``init(options:unsetFeatureReads:serviceProviders:)`` creates it.
    ///
    /// - Parameters:
    ///   - options: The options to evaluate expressions with, such as ``AQLOptions/standard``.
    ///   - limits: The limits on the work of evaluations, or `nil` for none.
    ///   - unsetFeatureReads: How navigation reads features that have not been set.
    ///   - serviceProviders: Providers to register immediately (earlier entries have lower precedence).
    public convenience init(
        options: AQLOptions,
        limits: AQLEvaluationLimits?,
        unsetFeatureReads: UnsetFeatureReads = .defaults,
        serviceProviders: [any AQLServiceProvider] = []
    ) {
        self.init(options: options, unsetFeatureReads: unsetFeatureReads, serviceProviders: serviceProviders)
        self.limits = limits
    }

    /// Creates a new AQL execution context with an execution engine of its own that behaves
    /// as in version 0.6.
    ///
    /// The context evaluates expressions with ``AQLOptions/legacy``. It creates an
    /// [`ECoreExecutionEngine`](https://mipalgu.github.io/swift-ecore/documentation/ecore/ecoreexecutionengine/) without registered models, which reads an unset feature as
    /// its default value unless told otherwise; pass [`UnsetFeatureReads.undefined`](https://mipalgu.github.io/swift-ecore/documentation/ecore/unsetfeaturereads/undefined/) to read
    /// unset features as `nil` instead.
    ///
    /// - Parameters:
    ///   - unsetFeatureReads: How navigation reads features that have not been set.
    ///   - serviceProviders: Providers to register immediately (earlier entries have lower precedence).
    @available(
        *, deprecated,
        message: "Use init(options:unsetFeatureReads:serviceProviders:); pass options: .legacy to keep the behaviour of version 0.6"
    )
    public convenience init(
        unsetFeatureReads: UnsetFeatureReads = .defaults,
        serviceProviders: [any AQLServiceProvider] = []
    ) {
        self.init(
            executionEngine: ECoreExecutionEngine(models: [:], unsetFeatureReads: unsetFeatureReads),
            options: .legacy, serviceProviders: serviceProviders)
    }

    /// A service registry holding the standard library and the given providers.
    private static func registry(of providers: [any AQLServiceProvider]) -> AQLServiceRegistry {
        var registry = AQLServiceRegistry()
        for provider in providers { registry.register(provider) }
        return registry
    }

    // MARK: - Work

    /// Sets ``workUsed`` back to zero, so that later evaluations have the whole of
    /// ``limits`` to themselves.
    public func resetWorkUsed() {
        workUsed = 0
        largestCharge = 0
        comparisonsExhaustedWork = false
    }

    /// The work that remains under ``limits``, or `nil` without limits.
    var remainingWork: Int? {
        limits.map { remaining(under: $0) }
    }

    /// The work that remains under the given limits.
    ///
    /// - Parameter limits: The limits.
    /// - Returns: The work that remains, negative if none remains; `Int.min` if the difference
    ///   is below the range of `Int`.
    private func remaining(under limits: AQLEvaluationLimits) -> Int {
        guard !comparisonsExhaustedWork else { return -1 }
        let (remaining, overflow) = limits.maximumWork.subtractingReportingOverflow(workUsed)
        return overflow ? .min : remaining
    }

    /// The largest size of interest when measuring a value against the work that remains, or
    /// `nil` without limits.
    ///
    /// The size is never negative and leaves room for adding sizes without overflow.
    var sizeLimit: Int? {
        remainingWork.map { Swift.min(Swift.max(0, $0), Self.largestSizeLimit) }
    }

    /// The largest size that ``sizeLimit`` gives.
    private static let largestSizeLimit = Int.max / 4

    /// The error for work beyond the limits.
    private func limitExceeded(_ limits: AQLEvaluationLimits) -> AQLExecutionError {
        .workLimitExceeded(maximumWork: limits.maximumWork)
    }

    /// Charges work to ``workUsed``.
    ///
    /// Work that would exceed the limits is not charged, so the sum cannot overflow.
    ///
    /// - Parameter units: The work to charge.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the work would exceed
    ///   the limits.
    func charge(_ units: Int) throws {
        guard let limits else { return }
        guard units <= remaining(under: limits) else { throw limitExceeded(limits) }
        workUsed += units
    }

    /// Charges the evaluation of one expression node.
    ///
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if no work remains.
    @inline(__always)
    func chargeNode() throws {
        guard limits != nil else { return }
        try charge(1)
    }

    /// Adds two amounts of work, neither of them negative.
    ///
    /// Work beyond the range of `Int` exceeds every limit, so a sum beyond that range ends the
    /// evaluation instead of being computed.
    ///
    /// - Parameters:
    ///   - first: The first amount.
    ///   - second: The second amount.
    /// - Returns: The sum, or `Int.max` without limits if the sum is beyond the range of `Int`.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the sum is beyond the
    ///   range of `Int`.
    func addingWork(_ first: Int, _ second: Int) throws -> Int {
        let (sum, overflow) = first.addingReportingOverflow(second)
        guard overflow else { return sum }
        guard let limits else { return .max }
        throw limitExceeded(limits)
    }

    /// Checks that the given work fits within the work that remains, without charging it.
    ///
    /// - Parameter units: The work that an operation is about to do.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the work would exceed
    ///   the limits.
    func ensureWork(_ units: Int) throws {
        guard let limits else { return }
        guard units <= remaining(under: limits) else { throw limitExceeded(limits) }
    }

    /// Charges the size of a value that an operation produced (see ``AQLEvaluationLimits``),
    /// and checks its nesting depth.
    ///
    /// - Parameter value: The value produced.
    /// - Throws: ``AQLExecutionError/valueDepthLimitExceeded(maximumValueDepth:)`` if the value
    ///   is nested more deeply than the limits allow, or
    ///   ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if its size would exceed the work
    ///   that remains.
    func chargeSize(of value: (any EcoreValue)?) throws {
        guard let limit = sizeLimit, let limits else { return }
        let measure = AQLValueSize.measure(of: value, limit: limit, depthLimit: limits.maximumValueDepth)
        largestCharge = Swift.max(largestCharge, (value as? String)?.utf8.count ?? measure.size)
        guard measure.depth <= AQLValueSize.depthCap(limits.maximumValueDepth) else {
            throw AQLExecutionError.valueDepthLimitExceeded(maximumValueDepth: limits.maximumValueDepth)
        }
        try charge(measure.size)
    }

    /// Charges the elements that a navigation returned, one for a single value.
    ///
    /// - Parameter value: The value returned.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the elements would
    ///   exceed the work that remains.
    func chargeElements(of value: (any EcoreValue)?) throws {
        guard limits != nil else { return }
        try charge(AQLValueSize.count(of: value))
    }

    /// Runs comparisons with a meter of the work that remains, and charges the steps taken.
    ///
    /// Once the meter is exhausted the comparisons give their answer for unequal values at
    /// once, and the answer is discarded: the call throws instead, so that no value computed
    /// with an exhausted meter is ever seen. Without limits, the meter never runs out and
    /// nothing is charged.
    ///
    /// - Parameter body: The comparisons.
    /// - Returns: The result of the comparisons.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the comparisons need
    ///   more work than remains, and whatever the body throws.
    func metered<Result>(_ body: (inout AQLWorkMeter) throws -> Result) throws -> Result {
        guard let limits else {
            var meter = AQLWorkMeter.unlimited
            return try body(&meter)
        }
        var meter = AQLWorkMeter(remaining: remaining(under: limits))
        let result = try body(&meter)
        workUsed += meter.used
        guard !meter.isExhausted else {
            comparisonsExhaustedWork = true
            throw limitExceeded(limits)
        }
        return result
    }

    /// Compares two values as ``AQLValues/areEqual(_:_:)`` does, charging each comparison.
    ///
    /// - Parameters:
    ///   - lhs: The left value.
    ///   - rhs: The right value.
    /// - Returns: Whether the values are equal.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the comparison needs
    ///   more work than remains.
    func areEqual(_ lhs: (any EcoreValue)?, _ rhs: (any EcoreValue)?) throws -> Bool {
        guard limits != nil else { return AQLValues.areEqual(lhs, rhs) }
        return try metered { AQLValues.areEqual(lhs, rhs, meter: &$0) }
    }

    /// Whether a list holds an element equal to a value, charging each comparison.
    ///
    /// - Parameters:
    ///   - items: The list to search.
    ///   - value: The value to look for.
    /// - Returns: Whether an equal element was found.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the search needs more
    ///   work than remains.
    func contains(_ items: [any EcoreValue], _ value: (any EcoreValue)?) throws -> Bool {
        guard limits != nil else { return items.contains { AQLValues.areEqual($0, value) } }
        return try metered { meter in items.contains { AQLValues.areEqual($0, value, meter: &meter) } }
    }

    /// Removes duplicates as ``AQLValues/distinct(_:)`` does, charging each comparison.
    ///
    /// - Parameter items: The elements.
    /// - Returns: The distinct elements in their original order.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the comparisons need
    ///   more work than remains.
    func distinct(_ items: [any EcoreValue]) throws -> [any EcoreValue] {
        guard limits != nil else { return AQLValues.distinct(items) }
        return try metered { AQLValues.distinct(items, meter: &$0) }
    }

    /// Rethrows an error that ends the evaluation because of the limits.
    ///
    /// Code that recovers from errors of an operation calls this first, so that running out
    /// of work is never mistaken for a missing feature or service. The error is rethrown in a
    /// context without limits as well, as it can come from a limited evaluation nested in it.
    ///
    /// - Parameter error: The error caught.
    /// - Throws: The error, if it is ``AQLExecutionError/workLimitExceeded(maximumWork:)`` or
    ///   ``AQLExecutionError/valueDepthLimitExceeded(maximumValueDepth:)``.
    func rethrowIfLimitExceeded(_ error: any Error) throws {
        switch error {
        case AQLExecutionError.workLimitExceeded, AQLExecutionError.valueDepthLimitExceeded: throw error
        default: return
        }
    }

    // MARK: - Diagnostics

    /// Removes every diagnostic from ``diagnostics``.
    ///
    /// Later evaluations report their diagnostics afresh, including those equal to a
    /// diagnostic removed.
    public func clearDiagnostics() {
        diagnostics = []
        reportedDiagnostics = []
    }

    /// Adds a diagnostic to ``diagnostics`` unless an equal one is already held.
    ///
    /// - Parameter diagnostic: The diagnostic to report.
    func report(_ diagnostic: SourceDiagnostic) {
        guard reportedDiagnostics.insert(diagnostic).inserted else { return }
        diagnostics.append(diagnostic)
    }

    // MARK: - Services

    /// Registers a service provider.
    ///
    /// Services of the provider take precedence over earlier registrations and over
    /// the standard library for calls with the same name, receiver kind and arity.
    ///
    /// - Parameter provider: The provider to register.
    public func register(_ provider: some AQLServiceProvider) {
        services.register(provider)
    }

    /// Adds a resource to the set searched by whole-model services.
    ///
    /// - Parameter resource: The resource holding model objects.
    public func addResource(_ resource: Resource) {
        if !resources.contains(where: { $0 === resource }) { resources.append(resource) }
        invalidateContainmentIndex()
    }

    /// Resolves an object identifier against the registered resources.
    ///
    /// - Parameter id: The object identifier.
    /// - Returns: The object, or nil if no registered resource holds it.
    func resolve(_ id: EUUID) async -> (any EObject)? {
        for resource in resources {
            if let object = await resource.resolve(id) { return object }
        }
        return nil
    }

    /// Drops the cached containers (see ``cachesContainmentIndex``).
    public func invalidateContainmentIndex() {
        cachedContainers = [:]
        containmentIndex = nil
    }

    /// The object that contains the object with the given identifier.
    ///
    /// The container is looked up as ``AQLOptions/containerLookup`` says.
    ///
    /// - Parameter id: The identifier of the contained object.
    /// - Returns: The container, or `nil` if none is found.
    /// - Throws: Any error raised while reading the contents of registered objects.
    func container(of id: EUUID) async throws -> (any EObject)? {
        switch options.containerLookup {
        case .resources: return await resourceContainer(of: id)
        case .registeredObjects: return try await registeredParents()[id]
        }
    }

    /// The object that a registered resource knows to contain the object with the given
    /// identifier.
    ///
    /// The registered resources are asked in the order they were added, and the first one
    /// that knows a container answers.
    ///
    /// - Parameter id: The identifier of the contained object.
    /// - Returns: The container, or `nil` if no registered resource holds the object in a
    ///   containment reference.
    private func resourceContainer(of id: EUUID) async -> (any EObject)? {
        if dependencyRecorder.isRecording { dependencyRecorder.recordContainer(of: id) }
        if cachesContainmentIndex, let cached = cachedContainers[id] { return cached }
        containerLookups += 1
        var found: (any EObject)?
        for resource in resources {
            if let entry = await resource.container(ofIdentifier: id) {
                found = entry.container
                break
            }
        }
        if cachesContainmentIndex { cachedContainers[id] = .some(found) }
        return found
    }

    /// The container of every object claimed by a registered object, keyed by the
    /// identifier of the contained object.
    ///
    /// The objects that the registered resources list are searched in resource order, and
    /// the last claim on an object wins.
    ///
    /// - Returns: The containers of all objects held in containment references of the
    ///   registered objects.
    /// - Throws: Any error raised while reading the contents of registered objects.
    private func registeredParents() async throws -> [EUUID: any EObject] {
        if dependencyRecorder.isRecording { dependencyRecorder.recordContainmentStructure() }
        if cachesContainmentIndex, let containmentIndex { return containmentIndex }
        var index: [EUUID: any EObject] = [:]
        for resource in resources {
            for object in await resource.getAllObjects() {
                for child in try await AQLObjectServices.contents(of: object, in: self) {
                    if let child = child as? any EObject { index[child.id] = object }
                }
            }
        }
        if cachesContainmentIndex { containmentIndex = index }
        return index
    }

    // MARK: - Dependency Recording

    /// Evaluates a body while recording the model reads that it makes.
    ///
    /// Every navigation, enumeration of instances and containment query that the body makes
    /// through this context is recorded, so that the result can be recomputed only when a
    /// change affects it (see [`ModelDependencies.isAffected(by:)`](https://mipalgu.github.io/swift-ecore/documentation/ecore/modeldependencies/isaffected(by:)/)). Calls of services that
    /// clients registered, which may read the models in ways the context cannot see, make
    /// the record unbounded. Recordings may be nested; the reads of an inner recording are
    /// also part of the outer one. Outside a recording, nothing is recorded.
    ///
    /// - Parameter body: The evaluation to record.
    /// - Returns: The body's result and the dependencies it recorded.
    /// - Throws: Whatever the body throws; the reads recorded before the error are then
    ///   part of any enclosing recording.
    public func recordingDependencies<T>(
        _ body: () async throws -> T
    ) async rethrows -> (value: T, dependencies: ModelDependencies) {
        dependencyRecorder.begin()
        do {
            let value = try await body()
            return (value, dependencyRecorder.end())
        } catch {
            dependencyRecorder.end()
            throw error
        }
    }

    /// Records the enumeration of the instances of a type.
    ///
    /// The root type of all objects, and the type of any value, depend on every creation
    /// and deletion, which the containment structure stands for.
    ///
    /// - Parameter type: The type whose instances are enumerated.
    func recordExtent(of type: AQLTypeDescriptor) {
        if type.typeName == AQLBuiltInType.any || type.typeName == AQLEcoreMetaTypes.root {
            dependencyRecorder.recordContainmentStructure()
        } else {
            dependencyRecorder.recordExtent(type.typeName)
        }
    }

    /// Whether model reads are being recorded.
    public var isRecordingDependencies: Bool { dependencyRecorder.isRecording }

    /// Records the read of a feature, or of a containment property, of an object.
    ///
    /// - Parameters:
    ///   - property: The name of the feature or containment property.
    ///   - object: The object read from.
    func recordRead(of property: String, from object: any EObject) {
        let feature = (object.eClass as? EClass)?.getStructuralFeature(name: property)
        if feature == nil, let navigation = EObjectNavigationProperty(rawValue: property) {
            switch navigation {
            case .eContainer, .eContainingFeature:
                dependencyRecorder.recordContainer(of: object.id)
            case .eContents:
                dependencyRecorder.recordObject(object.id)
            case .eAllContents:
                dependencyRecorder.recordObject(object.id)
                dependencyRecorder.recordContainmentStructure()
            }
            return
        }
        dependencyRecorder.recordFeature(property, of: object.id)
        if let attribute = feature as? EAttribute, attribute.derived || attribute.volatile {
            dependencyRecorder.recordUnbounded()
        } else if let reference = feature as? EReference {
            if reference.derived || reference.volatile {
                dependencyRecorder.recordUnbounded()
            } else if reference.transient {
                dependencyRecorder.recordContainer(of: object.id)
            }
        }
    }

    // MARK: - Collections

    /// The collection kind that operations on a value keep.
    ///
    /// - Parameter value: The value to inspect.
    /// - Returns: The kind of a collection value while ``AQLOptions/collectionKinds`` is
    ///   ``AQLCollectionKinds/distinguished``, otherwise, and for a value that is not a
    ///   collection, [`EcoreCollectionKind.sequence`](https://mipalgu.github.io/swift-ecore/documentation/emfbase/ecorecollectionkind/sequence/).
    func collectionKind(of value: (any EcoreValue)?) -> EcoreCollectionKind {
        guard options.collectionKinds == .distinguished else { return .sequence }
        return AQLValues.kind(of: value) ?? .sequence
    }

    /// Creates a collection of the given kind as the options of this context say.
    ///
    /// For an ordered set or a set, an element equal to an earlier one is left out. While
    /// ``AQLOptions/collectionKinds`` is ``AQLCollectionKinds/sequences``, the collection
    /// created is a sequence.
    ///
    /// - Parameters:
    ///   - elements: The elements.
    ///   - kind: The kind of collection to create.
    /// - Returns: The collection value.
    func collection(_ elements: [any EcoreValue], kind: EcoreCollectionKind) throws -> EcoreValueArray {
        guard limits != nil else {
            let collection = AQLValues.collection(elements, kind: kind)
            guard options.collectionKinds == .sequences else { return collection }
            return AQLValues.collection(collection.values)
        }
        let unique = kind.isUnique ? try distinct(elements) : elements
        return EcoreValueArray(unique, kind: options.collectionKinds == .sequences ? .sequence : kind)
    }

    // MARK: - Variable Management

    /// Set a variable value in the current scope.
    ///
    /// - Parameters:
    ///   - name: Variable name
    ///   - value: Variable value
    public func setVariable(_ name: String, value: (any EcoreValue)?) {
        variables[name] = value
    }

    /// Sets a variable in the outermost scope, visible from every scope.
    ///
    /// Any binding of the same name in an inner scope is removed, so that the new value is
    /// the one every lookup finds, whether or not the caller is inside nested scopes. The
    /// binding outlives the scopes that are active when it is set.
    ///
    /// - Parameters:
    ///   - name: Variable name
    ///   - value: Variable value
    public func setGlobalVariable(_ name: String, value: (any EcoreValue)?) {
        guard !scopeStack.isEmpty else {
            variables[name] = value
            return
        }
        scopeStack[0][name] = value
        for index in scopeStack.indices.dropFirst() { scopeStack[index][name] = nil }
        variables[name] = nil
    }

    /// Get a variable value from the current scope or scope stack.
    ///
    /// A name that is not a variable is read as a feature of `self`, which the ``limits``
    /// charge one unit for each element read.
    ///
    /// - Parameter name: Variable name
    /// - Returns: Variable value if found
    /// - Throws: `AQLExecutionError` if variable not found, or
    ///   ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if reading the feature exceeds the
    ///   limits.
    public func getVariable(_ name: String) async throws -> (any EcoreValue)? {
        // Check current scope first
        if let value = variables[name] {
            return value
        }

        // Check scope stack
        for scope in scopeStack.reversed() {
            if let value = scope[name] {
                return value
            }
        }

        // AQL implicit 'self' lookup: if not found as a variable, try to find it as a property on 'self'
        if name != "self" {
            // Use local try? await to avoid recursion issues or error propagation if self isn't there
            if let selfObject = (try? await getVariable("self")) as? (any EObject) {
                // Try to navigate from self
                // Note: In strict AQL, this might only happen if the variable lookup fails.
                if dependencyRecorder.isRecording { recordRead(of: name, from: selfObject) }
                if let result = try? await executionEngine.navigate(
                    from: selfObject, property: name)
                {
                    try chargeElements(of: result)
                    return result
                }
            }
        }

        throw AQLExecutionError.variableNotFound(name)
    }

    /// Push a new variable scope onto the stack.
    public func pushScope() {
        scopeStack.append(variables)
        variables = [:]
    }

    /// Pop the current variable scope from the stack.
    public func popScope() {
        guard !scopeStack.isEmpty else { return }
        variables = scopeStack.removeLast()
    }

    // MARK: - Navigation Operations

    /// Navigate a property from a source object using the execution engine.
    ///
    /// - Parameters:
    ///   - object: Source object
    ///   - property: Property name
    ///
    /// Collections are navigated element by element and the results flattened into a collection
    /// of the same kind (so navigating from an ordered set or a set leaves out repeated results,
    /// unless ``AQLOptions/collectionKinds`` is ``AQLCollectionKinds/sequences``). While
    /// ``AQLOptions/dotCalls`` is ``AQLDotCalls/eachElement``, an element that is not an
    /// object, or an object without the feature and without a client-registered zero-argument
    /// service of that name, contributes nothing; in strict mode, a collection none of whose
    /// elements has the feature raises an error instead. When a derived,
    /// volatile or transient feature of an object has no value (nil or an empty collection), a
    /// client-registered zero-argument service of the same name is called on the object instead,
    /// so that templates can compute such features without writing parentheses. Each type of
    /// element left out is reported once in ``diagnostics`` as a warning with the code
    /// ``AQLDiagnosticCode/featureNotFound`` and no range.
    /// - Returns: Navigation result, or nil if source is nil or not an EObject
    public func navigate(from object: (any EcoreValue)?, property: String) async throws -> (
        any EcoreValue
    )? {
        try await navigate(from: object, property: property, range: nil)
    }

    /// Navigates a property from a source object, reporting the elements left out with the
    /// range of the navigation.
    ///
    /// The navigation is that of ``navigate(from:property:)``. The warnings with the code
    /// ``AQLDiagnosticCode/featureNotFound`` that it reports carry the given range.
    ///
    /// - Parameters:
    ///   - object: The source object or collection.
    ///   - property: The name of the feature.
    ///   - range: Where the navigation was written, if known.
    /// - Returns: The navigation result, or `nil` if the source is `nil` or not an object.
    /// - Throws: Any error raised by the navigation.
    func navigate(from object: (any EcoreValue)?, property: String, range: SourceRange?) async throws -> (
        any EcoreValue
    )? {
        if let collection = object, options.dotCalls == .eachElement, AQLValues.elements(of: collection) != nil {
            return try await applyToEachElement(of: collection, named: property) { element in
                try await navigateElement(element, property: property)
            } reportingMissing: { types in
                for type in types {
                    report(
                        SourceDiagnostic(
                            severity: .warning, code: AQLDiagnosticCode.featureNotFound,
                            message: AQLDiagnosticMessage.featureNotFound(property, in: type), range: range))
                }
            }
        }
        if let items = AQLValues.elements(of: object) {
            var collected: [any EcoreValue] = []
            for item in items {
                if let value = try await navigate(from: item, property: property, range: range) {
                    collected.append(contentsOf: AQLValues.elements(of: value) ?? [value])
                }
            }
            let result = try collection(collected, kind: collectionKind(of: object))
            try chargeElements(of: result)
            return result
        }
        guard let eObject = object as? (any EObject) else {
            // Return nil for nil sources or non-EObject sources (null-safe navigation)
            return nil
        }

        if dependencyRecorder.isRecording { recordRead(of: property, from: eObject) }
        let value = try await executionEngine.navigate(from: eObject, property: property)
        try chargeElements(of: value)
        guard Self.hasNoValue(value), Self.isComputed(property, of: eObject),
            let service = services.find(
                name: property, receiver: eObject, hasReceiver: true, argumentCount: 0,
                customOnly: true)
        else { return value }
        return try await service.invoke(
            AQLServiceCall(name: property, receiver: eObject, arguments: [], context: self))
    }

    /// Navigates a feature from one element of a collection, as a navigation over the
    /// collection does while ``AQLOptions/dotCalls`` is ``AQLDotCalls/eachElement``.
    ///
    /// An object without the feature falls back to a client-registered zero-argument service
    /// of the same name, as a navigation from a single object does.
    ///
    /// - Parameters:
    ///   - element: The element, which is not a collection.
    ///   - property: The name of the feature.
    /// - Returns: The value of the feature, or ``AQLElementResult/missing`` if the element is
    ///   not an object or has neither the feature nor such a service.
    /// - Throws: Any error raised by the fallback service.
    private func navigateElement(_ element: any EcoreValue, property: String) async throws -> AQLElementResult {
        guard let object = element as? any EObject else { return .missing }
        do {
            return .value(try await navigate(from: object, property: property, range: nil))
        } catch {
            try rethrowIfLimitExceeded(error)
            guard
                let service = services.find(
                    name: property, receiver: object, hasReceiver: true, argumentCount: 0, customOnly: true)
            else { return .missing }
            return .value(
                try await service.invoke(
                    AQLServiceCall(name: property, receiver: object, arguments: [], context: self)))
        }
    }

    // MARK: - Element-wise application

    /// Applies a dot call or a navigation to each element of a collection, as Eclipse AQL does.
    ///
    /// An element that is itself a collection has the call applied to each of its elements in
    /// turn. The results are collected in a collection of the kind of the receiver (see
    /// ``collectionKind(of:)``): a result that is a collection contributes its elements, and a
    /// null result or an element for which the call reports ``AQLElementResult/missing``
    /// contributes nothing. Once every element has been reached, the types of the elements left
    /// out go to `reportMissing`, unless strict mode raises an error instead.
    ///
    /// - Parameters:
    ///   - receiver: The collection to apply the call to.
    ///   - name: The name of the service or feature, for the error that strict mode raises.
    ///   - apply: The call on one element that is not a collection.
    ///   - reportMissing: Receives the distinct types of the elements for which the call reports
    ///     ``AQLElementResult/missing``, in the order first reached, if there are any.
    /// - Returns: The collected results.
    /// - Throws: ``AQLExecutionError/invalidOperation(_:)`` in strict mode if the call reports
    ///   ``AQLElementResult/missing`` for every element it reaches and there is at least one
    ///   such element, and any error that `apply` throws.
    func applyToEachElement(
        of receiver: any EcoreValue, named name: String,
        _ apply: (any EcoreValue) async throws -> AQLElementResult,
        reportingMissing reportMissing: ([AQLValueType]) -> Void
    ) async throws -> EcoreValueArray {
        var reach = AQLElementReach()
        let result = try await applyToEachElement(of: receiver, reach: &reach, apply)
        if options.strict, reach.missesEveryElement {
            throw AQLExecutionError.invalidOperation(
                "No element of the collection has a service or feature named '\(name)'")
        }
        if !reach.missedTypes.isEmpty { reportMissing(reach.missedTypes.elements) }
        return result
    }

    /// Applies a call to each element of a collection, recording which elements have it.
    ///
    /// - Parameters:
    ///   - receiver: The collection to apply the call to.
    ///   - reach: The record of the elements that have the call and of those that lack it.
    ///   - apply: The call on one element that is not a collection.
    /// - Returns: The collected results.
    /// - Throws: Any error that `apply` throws.
    private func applyToEachElement(
        of receiver: any EcoreValue, reach: inout AQLElementReach,
        _ apply: (any EcoreValue) async throws -> AQLElementResult
    ) async throws -> EcoreValueArray {
        var collected: [any EcoreValue] = []
        for element in AQLValues.elements(of: receiver) ?? [] {
            let value: (any EcoreValue)?
            if AQLValues.elements(of: element) != nil {
                value = try await applyToEachElement(of: element, reach: &reach, apply)
            } else {
                switch try await apply(element) {
                case .value(let result):
                    reach.found = true
                    value = result
                case .missing:
                    reach.missedTypes.append(AQLValueType(of: element))
                    value = nil
                }
            }
            guard let value else { continue }
            let elements = AQLValues.elements(of: value) ?? [value]
            try ensureWork(collected.count + elements.count)
            collected.append(contentsOf: elements)
        }
        let result = try collection(collected, kind: collectionKind(of: receiver))
        try chargeElements(of: result)
        return result
    }

    private static func hasNoValue(_ value: (any EcoreValue)?) -> Bool {
        guard let value else { return true }
        return AQLValues.elements(of: value)?.isEmpty ?? false
    }

    private static func isComputed(_ property: String, of object: any EObject) -> Bool {
        let feature = (object.eClass as? EClass)?.getStructuralFeature(name: property)
        if let attribute = feature as? EAttribute {
            return attribute.derived || attribute.volatile || attribute.transient
        }
        if let reference = feature as? EReference {
            return reference.derived || reference.volatile || reference.transient
        }
        return false
    }
}

/// The outcome of applying a dot call or a navigation to one element of a collection.
enum AQLElementResult {
    /// The element has the service or the feature, which gives this value (`nil` for null).
    case value((any EcoreValue)?)

    /// The element has no service or feature of the name.
    case missing
}

/// Which of the elements reached by an element-wise call have the call.
struct AQLElementReach {
    /// Whether some element has the service or the feature.
    var found = false

    /// The distinct types of the elements that lack the service or the feature, in the order
    /// first reached.
    var missedTypes: OrderedSet<AQLValueType> = []

    /// Whether every element reached lacks the service or the feature, and at least one was
    /// reached.
    var missesEveryElement: Bool { !missedTypes.isEmpty && !found }
}

/// The type of a value as diagnostics name it.
struct AQLValueType: Hashable {
    /// The name of the type: the class name of an object, the AQL name of a primitive type, the
    /// kind of a collection, or `null`.
    let name: String

    /// Whether the value is a model object.
    let isObject: Bool

    /// Determines the type of a value.
    ///
    /// Integers of every integer type, including `EBigInteger`, are named `Integer`, and real
    /// numbers of every floating point type, including `EBigDecimal`, are named `Real`.
    ///
    /// - Parameter value: The value.
    init(of value: (any EcoreValue)?) {
        isObject = value is any EObject
        switch value {
        case nil: name = AQLSyntax.nullText
        case let object as any EObject: name = object.eClass.name
        case is String: name = AQLBuiltInType.string
        case is Bool: name = AQLBuiltInType.boolean
        case is Double, is Float: name = AQLBuiltInType.real
        case let value? where EcoreNumber.kind(of: value) == .integer: name = AQLBuiltInType.integer
        case let value? where EcoreNumber.kind(of: value) == .real: name = AQLBuiltInType.real
        case let value? where AQLValues.kind(of: value) != nil:
            name = AQLValues.kind(of: value)?.rawValue ?? String(describing: type(of: value))
        case let value?: name = String(describing: type(of: value))
        }
    }
}

/// Errors that can occur during AQL execution.
public enum AQLExecutionError: Error, LocalizedError, Sendable {
    case variableNotFound(String)
    case typeError(String)
    case invalidOperation(String)

    /// The evaluation needed more work than ``AQLEvaluationLimits/maximumWork`` allows.
    ///
    /// The associated value is the limit that the evaluation reached.
    case workLimitExceeded(maximumWork: Int)

    /// The evaluation produced a value nested more deeply than
    /// ``AQLEvaluationLimits/maximumValueDepth`` allows.
    ///
    /// The associated value is the limit that the value exceeded.
    case valueDepthLimitExceeded(maximumValueDepth: Int)

    public var errorDescription: String? {
        switch self {
        case .variableNotFound(let name):
            return "Variable '\(name)' not found"
        case .typeError(let message):
            return "Type error: \(message)"
        case .invalidOperation(let message):
            return "Invalid operation: \(message)"
        case .workLimitExceeded(let maximumWork):
            return "Evaluation exceeded its work limit (maximumWork) of \(maximumWork)"
        case .valueDepthLimitExceeded(let maximumValueDepth):
            return "Evaluation produced a value nested more deeply than its limit (maximumValueDepth) of \(maximumValueDepth)"
        }
    }
}
