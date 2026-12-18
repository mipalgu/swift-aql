# Evaluating Untrusted Expressions

Bound the work of evaluating expressions and the nesting of the text the parser reads.

## Overview

An expression that comes from an untrusted source can ask for far more work than its length
suggests. A chain of text replacements such as
`self.name.substituteAll('a', 'aaaaaaaaaaaaaaaa').substituteAll('a', 'aaaaaaaaaaaaaaaa')`
multiplies the length of a name with every call, a chain of collection operations such as
`->collect(x | Sequence{x, x})` doubles a collection with every call, and a `let` expression
such as `let b = a + a, c = b + b, d = c + c in d` doubles a value with every binding. No limit
on the text of an expression bounds such growth. An ``AQLExecutionContext`` with
``AQLEvaluationLimits`` bounds it while the expression is evaluated, and an ``AQLParser`` with
a ``AQLParser/maximumNestingDepth`` bounds how deeply the text it reads may nest.

### Limiting the work of evaluations

Give a context limits when creating it, or set ``AQLExecutionContext/limits`` later:

```swift
let context = AQLExecutionContext(
    executionEngine: engine, options: .standard,
    limits: AQLEvaluationLimits(maximumWork: 1_000_000))
do {
    let value = try await expression.evaluate(in: context)
} catch AQLExecutionError.workLimitExceeded(let maximumWork) {
    // The expression needed more than maximumWork units of work.
}
```

The context adds the work of every evaluation to ``AQLExecutionContext/workUsed``, so that
several expressions evaluated in one context share one budget. Call
``AQLExecutionContext/resetWorkUsed()`` between evaluations to give each its own budget, or
use a context for each. Without limits, which is the default, nothing is measured and
``AQLExecutionContext/workUsed`` stays zero; to measure the work of an expression without
stopping it, give a limit of `Int.max`. A limit below one allows no work at all, so that a
limit computed from a budget that has run out stops the next evaluation at once.

An evaluation that would exceed the limit stops with
``AQLExecutionError/workLimitExceeded(maximumWork:)``. The work charged up to that point stays
in ``AQLExecutionContext/workUsed``. The limits also bound how deeply the values that an
evaluation produces may nest (see "Limiting the nesting of values" below).

### What counts as work

- **Expression nodes**: one unit for every expression node evaluated. The body of an iterator
  such as `select` is evaluated once for each element, so each evaluation counts its nodes
  again.
- **Values produced**: the size of every value that an operator or a service returns, where
  a string counts its UTF-8 bytes, a collection its elements together with the elements of
  the collections nested in it, an arbitrary precision integer its bytes, and any other value
  one.
- **Navigation**: one unit for every element that a navigation returns (one for a single
  value).
- **Comparisons**: one unit for every pair of values compared by an operation that compares
  values with each other, such as `=`, `includes`, `excludes`, `count`, `indexOf`, `-`, `sub`,
  `intersection`, `includesAll`, `excludesAll`, `isUnique` and `closure`, the removal of
  repeated elements from ordered sets and sets, and the sorting of `sortedBy`. Comparing two
  collections compares their elements, each of which counts. A comparison that would need more
  work than remains stops the evaluation; its answer is never used.
- **Searches**: before `index`, `lastIndex`, `contains`, `strstr`, `substitute`,
  `substituteFirst`, `substituteAll` and `tokenize` search a text, they are charged the UTF-8
  lengths of the text and of what they look for.

### What the limit guarantees

An operation whose result can be large checks the work that remains before it produces the
result, or while it produces it: concatenating text or collections, adding to a collection,
building a collection literal, replacing or substituting text, interpolating values into text,
giving the text of a collection, splitting text into tokens or characters, flattening,
`collect` and `closure`. Such an operation stops before its result grows beyond the work that
remains. Every other operation is charged for its result after producing it; its result is no
larger than a fixed multiple of the size of its receiver and arguments (converting text to
upper case, for example, can at most triple its length, and `substring`, `first` and `last`
copy part of their text), so while it runs it holds O(maximumWork + the size of its inputs)
elements and bytes. With a limit of N, an evaluation therefore allocates O(N) elements and
bytes beyond the values it is given and the values it reads from the models.

Every iteration ends:

- An iterator over a collection evaluates its body at most once for each element of the
  collection (see the list of iterating operations below), and collections are finite.
- `closure` evaluates its body once for each element of its receiver and once for each
  distinct value it reaches. On a model, the values it reaches are objects of the model, so it
  ends without limits, also on cycles of references; on values that it computes, such as
  `Sequence{1}->closure(i | i + 1)`, only the limit ends it.
- Navigation and the reflective services follow the references of the models, which are
  finite: `eAllContents` visits every contained object once.

The time of an evaluation follows from the work as far as this: apart from searches, each
unit of work is followed by a number of steps at most proportional to the size of the values
it touches, so with a limit of N those steps take time O(N × (N + M)), where M is the size of
the largest value the evaluation reads from the models. A search of a text of length L for a
text of length K is charged L + K before it runs, so the searches of an evaluation read at
most N bytes together. Their time follows only on the assumption that the platform's search
takes time at most proportional to L × K, in which case the searches together take time
O(N²). The reflective services also take time that grows with the size of the models they
search, such as every object of the registered resources for `allInstances` and `eInverse`.

### What the limit does not cover

- **Regular expressions**: `matches`, `replace` and `replaceAll` run a regular expression given
  by the caller. Its matching can backtrack for a time that grows exponentially with the
  length of the text, inside the regular expression engine where no limit reaches. A caller
  that evaluates untrusted expressions excludes these services (see
  ``AQLServiceTraits/usesRegularExpressions``).
- **Services registered by clients**: the size of their results is charged, but not the work
  they do to compute them.
- **Reading the text**: the time to split text into tokens grows with the square of the
  length of its longest line. Bound the length of untrusted text before parsing it.
- **Long chains of operators and navigations**: a chain such as `a + a + a` or `a.b.b.b` gives
  an expression whose depth equals the length of the chain. The parser reads such a chain
  without recursion, so its nesting limit does not bound it, but releasing a very deep
  expression recurses once for each level and can exhaust the stack of the thread that
  releases it. Bound the length of untrusted text before parsing it: with at most 4,000
  characters, no chain is deeper than 2,000 levels, which a thread with a 512 KiB stack
  releases even in a build without optimisation.
- **Values given to the context**: values bound to variables by the caller and values read
  from the models are not measured, neither for their size nor for their nesting.

### Limiting the nesting of values

Comparing, describing, hashing, flattening and releasing a value recurse once for each level
of nesting of its collections, so a value nested deeply enough exhausts the stack of the
thread that walks it. The work limit alone allows deep values: `closure` can build a value one
level deeper on every step, and a value of depth d costs it about 5 × d² units of work, so a
limit of a million units allows a depth of more than 400. Comparing two such values on a
thread with a 512 KiB stack in a build without optimisation ends the process at a depth of
about 240.

``AQLEvaluationLimits/maximumValueDepth`` therefore bounds the depth of every value that an
operator or a service produces, where a value that is not a collection has depth 0 and a
collection one more than its deepest element. An evaluation that produces a deeper value
stops with ``AQLExecutionError/valueDepthLimitExceeded(maximumValueDepth:)``. The default,
``AQLEvaluationLimits/defaultMaximumValueDepth``, keeps the deepest of these walks, together
with the level or two that one operation can add, within a tenth of a 512 KiB stack in a build
without optimisation. A depth below one allows no collection at all.

### Limiting the nesting of parsed text

The parser reads nested expressions by recursion, so text that nests deeply enough exhausts
the stack of the thread that parses it, which ends the process. An
``AQLParser`` created with ``AQLParser/init(maximumNestingDepth:)`` reports deeper nesting as
a diagnostic with the code ``AQLDiagnosticCode/nestingTooDeep`` instead. A host that reads its
own tokens sets ``AQLTokenCursor/maximumNestingDepth`` on its cursor. Each level of nesting
takes considerably more stack in a build without optimisation than in an optimised one, and
threads other than the main thread usually have much smaller stacks than the main thread, so
choose the limit for the smallest stack and the least optimised build that parse untrusted
text. On a thread with a 512 KiB stack, a build without optimisation reads about 30 levels
of nested brackets, lambdas, conditionals and collection literals, so a limit of 20 leaves a
margin there for the frames of the caller; optimised builds and the main thread read several
times as many.

### Services and operators by trait

``AQLStandardLibrary/serviceTraits``, ``AQLStandardLibrary/binaryOperatorTraits`` and
``AQLStandardLibrary/unaryOperatorTraits`` classify every service and operator of the
standard library, so that a caller can build an allow-list of what untrusted expressions may
call. The traits are:

- **enlarges** (``AQLServiceTraits/enlargesResult``): the result can be larger than a fixed
  multiple of the size of the receiver, the arguments and the model values read, for example
  because it repeats text once for every match, joins the text of every element of a
  collection, or collects a value for every element.
- **regular expression** (``AQLServiceTraits/usesRegularExpressions``): the service runs a
  regular expression given by the caller, whose cost the limit does not cover.
- **reflects** (``AQLServiceTraits/reflects``): the service reads beyond the values it is
  given: the classes of objects (as the type tests `oclIsKindOf`, `oclIsTypeOf`, `oclAsType`
  and `filter` do, and `toString` does for the class name in the text of an object),
  features named at run time, the containers, contents or referrers of objects, or every
  object of the resources registered with the context.
- **iterates** (``AQLServiceTraits/iterates``): the service evaluates an iterator expression for
  elements of its receiver.

Every service states its traits where it is registered (``AQLService/traits``), and a name
in the table below stands for every service of that name, with the traits of all of them
together. A service registered without traits, as a client's services are unless the client
gives them, has the trait ``AQLServiceTraits/unclassified``; a caller that restricts what
untrusted expressions may call treats it as not allowed.

| Service | Traits |
| :-- | :-- |
| `+` | none |
| `abs` | none |
| `add` | enlarges |
| `addAll` | none |
| `allInstances` | reflects |
| `ancestors` | reflects |
| `and` | none |
| `any` | iterates |
| `append` | none |
| `asBag` | none |
| `asOrderedSet` | none |
| `asSequence` | none |
| `asSet` | none |
| `at` | none |
| `ceil` | none |
| `characters` | none |
| `closure` | enlarges, iterates |
| `collect` | enlarges, iterates |
| `concat` | none |
| `contains` | none |
| `count` | none |
| `difference` | none |
| `differs` | none |
| `div` | none |
| `drop` | none |
| `dropRight` | none |
| `eAllContents` | reflects |
| `eClass` | reflects |
| `eContainer` | reflects |
| `eContents` | reflects |
| `eGet` | reflects |
| `eInverse` | reflects |
| `endsWith` | none |
| `equals` | none |
| `equalsIgnoreCase` | none |
| `excludes` | none |
| `excludesAll` | none |
| `excluding` | none |
| `exists` | iterates |
| `filter` | reflects |
| `first` | none |
| `flatten` | none |
| `floor` | none |
| `followingSiblings` | reflects |
| `forAll` | iterates |
| `implies` | none |
| `includes` | none |
| `includesAll` | none |
| `including` | none |
| `index` | none |
| `indexOf` | iterates |
| `insertAt` | none |
| `intersection` | none |
| `isAlpha` | none |
| `isAlphaNum` | none |
| `isAlphanum` | none |
| `isEmpty` | none |
| `isUnique` | iterates |
| `last` | none |
| `lastIndex` | none |
| `lastIndexOf` | iterates |
| `length` | none |
| `lineSeparator` | none |
| `lower` | none |
| `matches` | regular expression |
| `max` | none |
| `min` | none |
| `mod` | none |
| `not` | none |
| `notEmpty` | none |
| `oclAsType` | reflects |
| `oclIsKindOf` | reflects |
| `oclIsTypeOf` | reflects |
| `oclIsUndefined` | none |
| `one` | iterates |
| `or` | none |
| `precedingSiblings` | reflects |
| `prefix` | none |
| `prepend` | none |
| `reject` | iterates |
| `removeAll` | none |
| `removeLineSeparators` | none |
| `replace` | enlarges, regular expression |
| `replaceAll` | enlarges, regular expression |
| `reverse` | none |
| `round` | none |
| `select` | iterates |
| `sep` | none |
| `siblings` | reflects |
| `size` | none |
| `sortedBy` | iterates |
| `startsWith` | none |
| `strcmp` | none |
| `strstr` | none |
| `sub` | none |
| `subOrderedSet` | none |
| `subSequence` | none |
| `substitute` | none |
| `substituteAll` | enlarges |
| `substituteFirst` | none |
| `substring` | none |
| `sum` | enlarges |
| `toBoolean` | none |
| `toInteger` | none |
| `tokenize` | none |
| `toLower` | none |
| `toLowerCase` | none |
| `toLowerFirst` | none |
| `toReal` | none |
| `toString` | enlarges, reflects |
| `toUpper` | none |
| `toUpperCase` | none |
| `toUpperFirst` | none |
| `trim` | none |
| `union` | none |
| `upper` | none |
| `xor` | none |

| Operator | Traits |
| :-- | :-- |
| `a + b` | enlarges |
| `a - b` | none |
| `a * b` | none |
| `a / b` | none |
| `a mod b` | none |
| `a div b` | none |
| `a = b` | none |
| `a <> b` | none |
| `a < b` | none |
| `a > b` | none |
| `a <= b` | none |
| `a >= b` | none |
| `a and b` | none |
| `a or b` | none |
| `a implies b` | none |
| `a xor b` | none |
| `not a` | none |
| `- a` | none |

### Iterating operations

The operations with an expression node of their own are the cases of
``AQLCollectionExpression/Operation``. Those that take an iterator evaluate its body at most
once for each element of the receiver:

- `select`, `reject`, `collect`, `sortedBy`, `isUnique` and `one` evaluate it once for each
  element.
- `any`, `exists`, `forAll` and `indexOf` (with an iterator) stop at the first element that
  decides the result.
- `closure` evaluates it once for each element of the receiver and once for each distinct
  value it reaches.

The remaining cases, `size`, `isEmpty`, `notEmpty`, `first`, `last` and `indexOf` (with a
value), take no iterator. Of the services without an expression node of their own,
`lastIndexOf` with an iterator also stops at the first element that decides the result.

## Topics

### Limits

- ``AQLEvaluationLimits``
- ``AQLExecutionContext/limits``
- ``AQLExecutionContext/workUsed``
- ``AQLExecutionContext/resetWorkUsed()``
- ``AQLExecutionError/workLimitExceeded(maximumWork:)``
- ``AQLExecutionError/valueDepthLimitExceeded(maximumValueDepth:)``

### Nesting

- ``AQLParser/maximumNestingDepth``
- ``AQLTokenCursor/maximumNestingDepth``
- ``AQLDiagnosticCode/nestingTooDeep``

### Traits

- ``AQLServiceTraits``
- ``AQLService/traits``
- ``AQLStandardLibrary/serviceTraits``
- ``AQLStandardLibrary/binaryOperatorTraits``
- ``AQLStandardLibrary/unaryOperatorTraits``
