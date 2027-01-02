import Foundation

/// Small, conservative defaults; these are limits, not hardware compatibility claims.
enum LocalInferencePolicy {
    static let maximumInputTokens = 4_096
    static let maximumOutputTokens = 512
    static let minimumHeadroom: UInt64 = 384 * 1_024 * 1_024
    static let loadReserve: UInt64 = 768 * 1_024 * 1_024
    static let localTools: Set<String> = ["do", "look", "find_app", "finish_task", "ask_user", "report_plan", "status", "skills"]

    static func plainRequest(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = value.lowercased()
        if lower.hasPrefix("/act ") { return nil }
        if lower.hasPrefix("/chat ") { return String(value.dropFirst(6)) }
        // Only positively identified conversational requests bypass automation. Ambiguous requests
        // remain agent tasks; /chat and /act give the owner an explicit override.
        if value.range(of: #"^[0-9\s+*/×÷−().=^%?-]+$"#, options: .regularExpression) != nil,
           value.contains(where: { $0.isNumber }) { return value }
        let actionWords = #"\b(open|launch|tap|swipe|press|click|scroll|send|call|search|find|show|read|check|play|start|stop|install|delete|buy|order|navigate|visit|run|turn|set|app|screen|phone|website|settings)\b"#
        guard lower.range(of: actionWords, options: .regularExpression) == nil else { return nil }
        let starters = ["what ", "why ", "how ", "who ", "when ", "where ", "explain ", "define ", "calculate ", "solve ", "write ", "summarize ", "translate ", "tell me ", "can you explain "]
        if ["hi", "hello", "hey", "thanks", "thank you"].contains(lower) || starters.contains(where: { lower.hasPrefix($0) }) { return value }
        return nil
    }

    static func canLoad(headroom: UInt64, weightBytes: Int64, alreadyLoaded: Bool) -> Bool {
        guard weightBytes >= 0 else { return false }
        return headroom >= (alreadyLoaded ? minimumHeadroom : UInt64(weightBytes) + loadReserve)
    }

    /// Pick the largest context profile whose conservative working reserve fits in the
    /// memory that remains after loading. Returns nil when even loading is unsafe.
    /// These are conservative testing configurations, not measured safe limits.
    static func recommendedProfile(headroom: UInt64, weightBytes: Int64, alreadyLoaded: Bool) -> LocalContextProfile? {
        guard canLoad(headroom: headroom, weightBytes: weightBytes, alreadyLoaded: alreadyLoaded) else { return nil }
        let available = alreadyLoaded ? headroom : headroom - UInt64(weightBytes)
        return LocalContextProfile.allCases.reversed().first { available >= minimumHeadroom + $0.workingReserve }
    }

    /// Do not display hidden reasoning or partial opening/closing tags while streaming.
    static func visibleReply(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if "<think>".hasPrefix(text) || "</think>".hasPrefix(text) { return "" }
        if text.hasPrefix("<think>") {
            guard let end = text.range(of: "</think>") else { return "" }
            text = String(text[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if text.hasPrefix("</think>") { text = String(text.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines) }
        if let thinking = text.range(of: "<think>") { text = String(text[..<thinking.lowerBound]) }
        if let tag = text.lastIndex(of: "<"), "<think>".hasPrefix(String(text[tag...])) { text = String(text[..<tag]) }
        return text
    }
}
