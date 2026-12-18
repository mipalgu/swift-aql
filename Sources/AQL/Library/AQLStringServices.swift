//
//  AQLStringServices.swift
//  AQL
//
//  Created by Rene Hexel on 1/10/2026.
//  Copyright (c) 2026 Rene Hexel. All rights reserved.
//
import EMFBase
import Foundation

/// The Acceleo/AQL string library.
///
/// All positions are 1-based as in OCL. Regular expressions follow the ICU syntax of
/// `NSRegularExpression` (equivalent to Java regular expressions for common patterns), and
/// replacement strings may refer to groups as `$1`.
///
/// Services: `size` (`length`), `toUpperCase` (`toUpper`, `upper`), `toLowerCase` (`toLower`,
/// `lower`), `toUpperFirst`, `toLowerFirst`, `concat`, `+`, `add`, `prefix`, `substring(lower)`,
/// `substring(lower, upper)` (both bounds inclusive), `replace` (first match of a regular
/// expression), `replaceAll`, `substitute` (first literal occurrence), `substituteAll`, `index`,
/// `lastIndex`, `tokenize`, `matches` (whole-string match), `startsWith`, `endsWith`,
/// `equalsIgnoreCase`, `contains`, `strcmp`, `strstr`, `first(n)`, `last(n)`, `at`, `characters`,
/// `isAlpha`, `isAlphanum`, `trim`, `toInteger`, `toReal`, `toBoolean`, and
/// `removeLineSeparators`.
///
/// `concat` requires a string argument or null, which counts as no text, so that
/// `'a'.concat(null)` is `'a'`. `add`, which the `+` operator also computes, accepts any
/// argument and appends its text in the ``AQLOptions/textForm`` of the context: a number or a
/// boolean as written, a collection by default as the text of its elements without separators
/// (`'x'.add(Sequence{'a', 1})` is `'xa1'`), and null by default as no text.
///
/// `replace` and `replaceAll` take a regular expression; `substitute` (`substituteFirst`) and
/// `substituteAll` treat their first argument and the replacement as literal text, so that
/// characters such as `.` and `$` have no special meaning. `index` and `lastIndex` return -1 when
/// the substring is absent.
///
/// The standard library has no services to split text into lines, join or indent text, or convert
/// between characters and character codes or radix strings. The nearest standard equivalents are
/// `tokenize` with a delimiter string (which drops empty tokens) for splitting, `sep` on
/// collections for interleaving separators, `characters` for individual characters, and
/// `toString` for any value. Such helpers belong in the service set of the template library that
/// needs them.
public struct AQLStringServices: AQLServiceProvider {
    /// Creates the provider.
    public init() {}

    // MARK: - Helpers

    private static let defaultDelimiters = " \t\n\r\u{0C}"

    private static func regex(_ pattern: String) throws -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            throw AQLExecutionError.invalidOperation("Invalid regular expression '\(pattern)'")
        }
    }

    private static func replaceFirst(in text: String, pattern: String, with template: String) throws -> String {
        let expression = try regex(pattern)
        let nsText = text as NSString
        guard let match = expression.firstMatch(
            in: text, range: NSRange(location: 0, length: nsText.length))
        else { return text }
        let replacement = expression.replacementString(
            for: match, in: text, offset: 0, template: template)
        return nsText.replacingCharacters(in: match.range, with: replacement)
    }

    private static func replaceAll(in text: String, pattern: String, with template: String) throws -> String {
        let expression = try regex(pattern)
        return expression.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: template)
    }

    private static func matchesWhole(_ text: String, pattern: String) throws -> Bool {
        try regex("\\A(?:\(pattern))\\z").firstMatch(
            in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// 1-based index of the first occurrence at or after the 0-based `from`, or -1.
    private static func index(of needle: String, in text: String, from: Int) -> Int {
        let characters = Array(text)
        let start = Swift.max(0, from)
        guard start <= characters.count else { return -1 }
        if needle.isEmpty { return start + 1 }
        let tail = String(characters[start...])
        guard let range = tail.range(of: needle) else { return -1 }
        return start + tail.distance(from: tail.startIndex, to: range.lowerBound) + 1
    }

    /// 1-based index of the last occurrence starting at or before the 0-based `from`, or -1.
    private static func lastIndex(of needle: String, in text: String, from: Int) -> Int {
        let characters = Array(text)
        guard from >= 0 else { return -1 }
        if needle.isEmpty { return Swift.min(from, characters.count) + 1 }
        let (end, overflow) = from.addingReportingOverflow(needle.count)
        let limit = overflow ? characters.count : Swift.min(characters.count, end)
        let head = String(characters[..<limit])
        guard let range = head.range(of: needle, options: .backwards) else { return -1 }
        return head.distance(from: head.startIndex, to: range.lowerBound) + 1
    }

    private static func tokens(_ text: String, delimiters: String) -> [any EcoreValue] {
        let separators = Set(delimiters)
        return text.split(whereSeparator: { separators.contains($0) }).map { String($0) }
    }

    // MARK: - Work

    /// Charges a search of a text for another text before it runs.
    ///
    /// The search is charged the UTF-8 lengths of both texts.
    ///
    /// - Parameters:
    ///   - text: The text searched.
    ///   - needle: The text looked for.
    ///   - call: The call whose context charges the search.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the search would exceed
    ///   the work that remains.
    @MainActor
    private static func chargeSearch(of text: String, for needle: String, in call: AQLServiceCall) throws {
        guard call.context.limits != nil else { return }
        try call.context.charge(call.context.addingWork(text.utf8.count, needle.utf8.count))
    }

    /// Checks that joining two texts fits within the work that remains.
    ///
    /// - Parameters:
    ///   - first: The text that comes first.
    ///   - second: The text that follows it.
    ///   - call: The call whose context has the work that remains.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the joined text would
    ///   exceed the work that remains.
    @MainActor
    private static func ensureJoining(_ first: String, _ second: String, in call: AQLServiceCall) throws {
        guard call.context.limits != nil else { return }
        try call.context.ensureWork(call.context.addingWork(first.utf8.count, second.utf8.count))
    }

    /// The tokens of a text, as ``tokens(_:delimiters:)`` gives them, checking each token
    /// against the work that remains before adding it.
    ///
    /// - Parameters:
    ///   - text: The text to split.
    ///   - delimiters: The characters that separate tokens.
    ///   - context: The context whose work the tokens are checked against.
    /// - Returns: The tokens.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the tokens exceed the
    ///   work that remains.
    @MainActor
    private static func tokens(_ text: String, delimiters: String, in context: AQLExecutionContext) throws
        -> [any EcoreValue]
    {
        guard context.limits != nil else { return tokens(text, delimiters: delimiters) }
        let separators = Set(delimiters)
        var result: [any EcoreValue] = []
        var tokenStart: String.Index?
        func add(_ token: Substring) throws {
            try context.ensureWork(result.count + 1)
            result.append(String(token))
        }
        for index in text.indices {
            if separators.contains(text[index]) {
                if let start = tokenStart { try add(text[start..<index]) }
                tokenStart = nil
            } else if tokenStart == nil {
                tokenStart = index
            }
        }
        if let start = tokenStart { try add(text[start...]) }
        return result
    }

    /// A number of bytes at least as large as the text that replacing matches of a regular
    /// expression gives, or a number above the limit if that is larger.
    ///
    /// Each match contributes the bytes of the template and, for every group that the template
    /// refers to, the largest number of bytes that a group of the match can hold.
    ///
    /// - Parameters:
    ///   - text: The text to search.
    ///   - expression: The regular expression.
    ///   - template: The replacement template.
    ///   - firstOnly: Whether only the first match is replaced.
    ///   - limit: The largest number of bytes of interest.
    /// - Returns: The bound, or `limit + 1` if it exceeds the limit.
    private static func replacementBound(
        in text: String, of expression: NSRegularExpression, with template: String, firstOnly: Bool, limit: Int
    ) -> Int {
        let references = groupReferences(in: template)
        let templateBytes = template.utf8.count
        var total = text.utf8.count
        guard total <= limit else { return limit + 1 }
        let range = NSRange(location: 0, length: (text as NSString).length)
        expression.enumerateMatches(in: text, range: range) { match, _, stop in
            guard let match else { return }
            var longestGroup = 0
            for group in 0...expression.numberOfCaptureGroups {
                let groupRange = match.range(at: group)
                if groupRange.location != NSNotFound { longestGroup = Swift.max(longestGroup, groupRange.length) }
            }
            let (sum, overflow) = total.addingReportingOverflow(
                replacementBytes(templateBytes: templateBytes, references: references, longestGroup: longestGroup))
            total = overflow ? .max : sum
            if total > limit || firstOnly { stop.pointee = true }
        }
        return total > limit ? limit + 1 : total
    }

    /// The largest number of UTF-8 bytes that one UTF-16 code unit of a group can take.
    private static let maximumUTF8BytesPerUTF16Unit = 3

    /// A number of bytes at least as large as the replacement of one match.
    ///
    /// - Parameters:
    ///   - templateBytes: The UTF-8 bytes of the template.
    ///   - references: The number of group references in the template.
    ///   - longestGroup: The UTF-16 length of the longest group of the match.
    /// - Returns: The bytes of the template and, for every reference, the largest number of
    ///   bytes that the longest group can take; `Int.max` if that is beyond the range of `Int`.
    static func replacementBytes(templateBytes: Int, references: Int, longestGroup: Int) -> Int {
        let (perReference, perReferenceOverflow) = longestGroup.multipliedReportingOverflow(
            by: maximumUTF8BytesPerUTF16Unit)
        let (groups, groupsOverflow) = references.multipliedReportingOverflow(by: perReference)
        let (sum, sumOverflow) = templateBytes.addingReportingOverflow(groups)
        return perReferenceOverflow || groupsOverflow || sumOverflow ? .max : sum
    }

    /// The number of group references (`$` followed by a digit) in a replacement template.
    private static func groupReferences(in template: String) -> Int {
        var references = 0
        var escaped = false
        var previousWasDollar = false
        for character in template {
            if escaped {
                escaped = false
                previousWasDollar = false
                continue
            }
            if previousWasDollar, character.isASCII, character.isNumber { references += 1 }
            previousWasDollar = character == "$"
            escaped = character == "\\"
        }
        return references
    }

    /// Checks that replacing matches of a regular expression fits within the work that remains.
    ///
    /// The receiver is the text, the first argument the pattern and the second the template.
    ///
    /// - Parameters:
    ///   - call: The call of `replace` or `replaceAll`.
    ///   - firstOnly: Whether only the first match is replaced.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the text could exceed
    ///   the work that remains, or the errors of the call's arguments.
    @MainActor
    private static func ensureReplacement(_ call: AQLServiceCall, firstOnly: Bool) throws {
        guard let limit = call.context.sizeLimit else { return }
        let text = try call.receiverString()
        let bound = replacementBound(
            in: text, of: try regex(call.string(0)), with: try call.string(1), firstOnly: firstOnly, limit: limit)
        try call.context.ensureWork(bound)
    }

    /// Checks that substituting a literal text fits within the work that remains.
    ///
    /// The receiver is the text, the first argument the text to find and the second its
    /// replacement. The occurrences are counted as `replacingOccurrences(of:with:)` finds them.
    ///
    /// - Parameters:
    ///   - call: The call of `substitute` or `substituteAll`.
    ///   - firstOnly: Whether only the first occurrence is substituted.
    /// - Throws: ``AQLExecutionError/workLimitExceeded(maximumWork:)`` if the text would exceed
    ///   the work that remains, or the errors of the call's arguments.
    @MainActor
    private static func ensureSubstitution(_ call: AQLServiceCall, firstOnly: Bool) throws {
        guard let limit = call.context.sizeLimit else { return }
        let text = try call.receiverString()
        let needle = try call.string(0)
        let substitutionBytes = try call.string(1).utf8.count
        var total = text.utf8.count
        var searchStart = text.startIndex
        while total <= limit, !needle.isEmpty,
            let found = text.range(of: needle, range: searchStart..<text.endIndex)
        {
            total = try call.context.addingWork(total, substitutionBytes)
            guard !firstOnly, found.upperBound > searchStart else { break }
            searchStart = found.upperBound
        }
        try call.context.ensureWork(total)
    }

    private static func compare(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs.utf16)
        let right = Array(rhs.utf16)
        for (a, b) in zip(left, right) where a != b { return Int(a) - Int(b) }
        return left.count - right.count
    }

    private static func capitalise(_ text: String, upper: Bool) -> String {
        guard let first = text.first else { return text }
        let head = upper ? String(first).uppercased() : String(first).lowercased()
        return head + text.dropFirst()
    }

    private static func isLetter(_ character: Character) -> Bool { character.isLetter }

    // MARK: - Services

    /// The services offered.
    public var services: [AQLService] {
        let s = AQLReceiver.string
        var list: [AQLService] = []
        func add(
            _ names: [String], arity: ClosedRange<Int> = 0...0, traits: AQLServiceTraits = [],
            _ body: @escaping AQLServiceImplementation
        ) {
            for name in names {
                list.append(AQLService(name, receiver: s, arity: arity, traits: traits, implementation: body))
            }
        }

        add(["size", "length"]) { try $0.receiverString().count }
        add(["toUpperCase", "toUpper", "upper"]) { try $0.receiverString().uppercased() }
        add(["toLowerCase", "toLower", "lower"]) { try $0.receiverString().lowercased() }
        add(["toUpperFirst"]) { Self.capitalise(try $0.receiverString(), upper: true) }
        add(["toLowerFirst"]) { Self.capitalise(try $0.receiverString(), upper: false) }
        add(["concat"], arity: 1...1) { call in
            let text = try call.receiverString()
            let suffix = call.argument(0) == nil ? "" : try call.string(0)
            try Self.ensureJoining(text, suffix, in: call)
            return text + suffix
        }
        add(["+"], arity: 1...1) {
            let text = try $0.receiverString()
            let suffix = try $0.string(0)
            try Self.ensureJoining(text, suffix, in: $0)
            return text + suffix
        }
        add(["add"], arity: 1...1, traits: .enlargesResult) { call in
            try AQLBinaryExpression.addition(try call.receiverString(), call.argument(0), in: call.context)
        }
        add(["prefix"], arity: 1...1) {
            let prefix = try $0.string(0)
            let text = try $0.receiverString()
            try Self.ensureJoining(prefix, text, in: $0)
            return prefix + text
        }
        add(["substring"], arity: 1...2) { call in
            let characters = Array(try call.receiverString())
            let lower = try call.integer(0)
            let upper = call.arguments.count > 1 ? try call.integer(1) : characters.count
            guard lower >= 1, lower - 1 <= upper, upper <= characters.count else { return nil }
            return String(characters[(lower - 1)..<upper])
        }
        add(["replace"], arity: 2...2, traits: [.enlargesResult, .usesRegularExpressions]) {
            try Self.ensureReplacement($0, firstOnly: true)
            return try Self.replaceFirst(in: $0.receiverString(), pattern: $0.string(0), with: $0.string(1))
        }
        add(["replaceAll"], arity: 2...2, traits: [.enlargesResult, .usesRegularExpressions]) {
            try Self.ensureReplacement($0, firstOnly: false)
            return try Self.replaceAll(in: $0.receiverString(), pattern: $0.string(0), with: $0.string(1))
        }
        add(["substitute", "substituteFirst"], arity: 2...2) { call in
            try Self.chargeSearch(of: call.receiverString(), for: call.string(0), in: call)
            try Self.ensureSubstitution(call, firstOnly: true)
            let text = try call.receiverString()
            guard let range = text.range(of: try call.string(0)) else { return text }
            return text.replacingCharacters(in: range, with: try call.string(1))
        }
        add(["substituteAll"], arity: 2...2, traits: .enlargesResult) {
            try Self.chargeSearch(of: $0.receiverString(), for: $0.string(0), in: $0)
            try Self.ensureSubstitution($0, firstOnly: false)
            return try $0.receiverString().replacingOccurrences(of: $0.string(0), with: $0.string(1))
        }
        add(["index"], arity: 1...2) { call in
            if call.context.limits != nil {
                let needle = try call.string(0)
                try Self.chargeSearch(of: call.receiverString(), for: needle, in: call)
            }
            return Self.index(
                of: try call.string(0), in: try call.receiverString(),
                from: call.arguments.count > 1 ? try call.integer(1) : 0)
        }
        add(["lastIndex"], arity: 1...2) { call in
            let text = try call.receiverString()
            if call.context.limits != nil { try Self.chargeSearch(of: text, for: call.string(0), in: call) }
            return Self.lastIndex(
                of: try call.string(0), in: text,
                from: call.arguments.count > 1 ? try call.integer(1) : text.count)
        }
        add(["tokenize"], arity: 0...1) { call in
            if call.context.limits != nil {
                let delimiters = call.arguments.isEmpty ? Self.defaultDelimiters : try call.string(0)
                try Self.chargeSearch(of: call.receiverString(), for: delimiters, in: call)
            }
            return EcoreValueArray(
                try Self.tokens(
                    try call.receiverString(),
                    delimiters: call.arguments.isEmpty ? Self.defaultDelimiters : try call.string(0),
                    in: call.context))
        }
        add(["matches"], arity: 1...1, traits: .usesRegularExpressions) { try Self.matchesWhole(try $0.receiverString(), pattern: $0.string(0)) }
        add(["startsWith"], arity: 1...1) { try $0.receiverString().hasPrefix($0.string(0)) }
        add(["endsWith"], arity: 1...1) { try $0.receiverString().hasSuffix($0.string(0)) }
        add(["equalsIgnoreCase"], arity: 1...1) {
            try $0.receiverString().lowercased() == $0.string(0).lowercased()
        }
        add(["contains", "strstr"], arity: 1...1) { call in
            let needle = try call.string(0)
            if call.context.limits != nil { try Self.chargeSearch(of: call.receiverString(), for: needle, in: call) }
            return try needle.isEmpty || call.receiverString().contains(needle)
        }
        add(["strcmp"], arity: 1...1) { Self.compare(try $0.receiverString(), try $0.string(0)) }
        add(["first"], arity: 1...1) { call in
            let text = try call.receiverString()
            let count = try call.integer(0)
            guard count >= 0 else { return nil }
            return String(text.prefix(count))
        }
        add(["last"], arity: 1...1) { call in
            let text = try call.receiverString()
            let count = try call.integer(0)
            guard count >= 0 else { return nil }
            return String(text.suffix(count))
        }
        add(["at"], arity: 1...1) { call in
            let characters = Array(try call.receiverString())
            let position = try call.integer(0)
            guard position >= 1, position <= characters.count else { return nil }
            return String(characters[position - 1])
        }
        add(["characters"]) { call in
            if call.context.limits != nil { try call.context.ensureWork(try call.receiverString().count) }
            return EcoreValueArray(try call.receiverString().map { String($0) })
        }
        add(["isAlpha"]) { try $0.receiverString().allSatisfy(Self.isLetter) }
        add(["isAlphanum", "isAlphaNum"]) { try $0.receiverString().allSatisfy { $0.isLetter || $0.isNumber } }
        add(["trim"]) { try $0.receiverString().trimmingCharacters(in: .whitespacesAndNewlines) }
        add(["toInteger"]) { Int(try $0.receiverString().trimmingCharacters(in: .whitespaces)) }
        add(["toReal"]) { Double(try $0.receiverString().trimmingCharacters(in: .whitespaces)) }
        add(["toBoolean"]) { try $0.receiverString().lowercased() == "true" }
        add(["removeLineSeparators"]) {
            try $0.receiverString().replacingOccurrences(of: "[\\r\\n]", with: "", options: .regularExpression)
        }
        return list
    }
}
