import Foundation

enum CloudSourceAssetRule {
    static func suggestedPattern(for name: String, candidateNames: [String]) -> String {
        let pattern = name.replacingOccurrences(
            of: "[vV]?[0-9]+(?:\\.[0-9]+){1,3}(?:[-_.][bB]?[0-9]+)?",
            with: "*",
            options: .regularExpression
        )
        // Version-like numbers can also identify variants. Keep the exact name if
        // generalizing it would select another IPA from the same release.
        let matches = candidateNames.filter { self.matches(pattern: pattern, name: $0) }
        return matches == [name] ? pattern : name
    }

    static func suggestedTagPrefix(for tag: String) -> String {
        guard !tag.isEmpty, !isPlainVersion(tag) else { return "" }
        let prefixRegex = #"^[a-zA-Z][a-zA-Z0-9.]*(?:[-_/][a-zA-Z0-9.]+)*[-_/]$"#
        for index in tag.indices {
            let ch = tag[index]
            guard ch == "-" || ch == "_" || ch == "/" else { continue }
            let next = tag.index(after: index)
            let prefix = String(tag[..<next])
            guard prefix.range(of: prefixRegex, options: .regularExpression) != nil else { continue }
            if isPlainVersion(String(tag[next...])) {
                return prefix.count <= 100 ? prefix : ""
            }
        }
        if let range = tag.range(
            of: #"^([a-zA-Z][a-zA-Z0-9.]*(?:[-_/][a-zA-Z0-9.]+)*[-_/])(?:[a-fA-F0-9]{6,}|\d{2,}|[bB]\d+|latest|nightly|next)$"#,
            options: .regularExpression
        ),
           range.lowerBound == tag.startIndex, range.upperBound == tag.endIndex,
           let separator = tag.lastIndex(where: { $0 == "-" || $0 == "_" || $0 == "/" }) {
            let prefix = String(tag[...separator])
            return prefix.count <= 100 ? prefix : ""
        }
        return ""
    }

    static func resolvedTagPrefix(suggested: String?, fallbackFilter: String?, tag: String) -> String {
        if let suggested { return suggested }
        let trimmedFilter = (fallbackFilter ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFilter.isEmpty { return trimmedFilter }
        return suggestedTagPrefix(for: tag)
    }

    static func tagPrefixes(from rule: String) -> [String]? {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        guard trimmed.count <= 100 else { return nil }
        let prefixes = trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !prefixes.contains(where: \.isEmpty) else { return nil }
        return prefixes
    }

    static func tagPrefixValidationMessage(rule: String, selectedTag: String) -> String? {
        guard let prefixes = tagPrefixes(from: rule) else {
            return "tag 前缀最多 100 字符，多个前缀用 | 分隔且不能为空。"
        }
        if !prefixes.isEmpty && !prefixes.contains(where: { selectedTag.hasPrefix($0) }) {
            return "tag 前缀未匹配所选 Release（\(selectedTag)），请调整前缀。"
        }
        return nil
    }

    static func scopedCandidateNames(tagPrefixRule: String, candidates: [(name: String, tag: String)]) -> [String] {
        guard let prefixes = tagPrefixes(from: tagPrefixRule), !prefixes.isEmpty else {
            return candidates.map(\.name)
        }
        return candidates
            .filter { candidate in prefixes.contains(where: { candidate.tag.hasPrefix($0) }) }
            .map(\.name)
    }

    static func matches(pattern: String, name: String) -> Bool {
        let expression = pattern.map { character -> String in
            switch character {
            case "*": return ".*"
            case "?": return "."
            default: return NSRegularExpression.escapedPattern(for: String(character))
            }
        }.joined()
        return name.range(of: "^" + expression + "$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func validationMessage(pattern: String, selectedName: String, candidateNames: [String]) -> String? {
        let pattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return "请填写这个 IPA 的后续版本匹配规则。" }
        guard pattern.count <= 200, !pattern.contains("/"), !pattern.contains("\\") else { return "匹配规则不能包含路径，且最多 200 个字符。" }
        guard matches(pattern: pattern, name: selectedName) else { return "匹配规则未包含所选 IPA，请调整规则。" }
        guard candidateNames.filter({ matches(pattern: pattern, name: $0) }).count == 1 else {
            return "匹配规则包含多个 IPA，请缩小范围以分别订阅。"
        }
        return nil
    }

    private static func isPlainVersion(_ candidate: String) -> Bool {
        guard candidate.range(of: #"^(?:[vV]?\d+\.|[vV]\d)"#, options: .regularExpression) != nil else { return false }
        let version = candidate.first == "v" || candidate.first == "V" ? String(candidate.dropFirst()) : candidate
        return version.range(
            of: #"^\d+(?:\.\d+)*(?:-[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*)?(?:\+[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*)?$"#,
            options: .regularExpression
        ) != nil
    }
}
