import Foundation

enum CodeLanguageDetector {
    static let sampleLimit = 4096
    static let documentBudget = 32 * 1024

    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 128
        cache.totalCostLimit = 256 * 1024
        return cache
    }()

    private struct Candidate {
        let language: String
        let signals: [(pattern: NSRegularExpression, weight: Int)]

        init(_ language: String, _ signals: [(String, Int)]) {
            self.language = language
            self.signals = signals.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
        }

        func score(_ sample: String, range: NSRange) -> Int {
            signals.reduce(0) { score, signal in
                score + (signal.pattern.firstMatch(in: sample, range: range) == nil ? 0 : signal.weight)
            }
        }
    }

    private static let candidates = [
        Candidate("cpp", [
            (#"(?m)^\s*#\s*include\s*<(?:iostream|vector|memory|string|algorithm|map|unordered_map|optional|ranges|fstream|cstdio|cstdlib)>"#, 7),
            (#"\bstd\s*::\s*\w+|\busing\s+namespace\b|\btemplate\s*<"#, 7),
            (#"\b(?:constexpr|nullptr|noexcept|decltype)\b"#, 4)
        ]),
        Candidate("c", [
            (#"(?m)^\s*#\s*include\s*<(?:stdio|stdlib|string|stdint|stdbool|stddef|unistd)\.h>"#, 5),
            (#"(?m)^\s*(?:int|void)\s+main\s*\(\s*void\s*\)|\b_(?:Generic|Atomic|Static_assert)\b"#, 5),
            (#"\b(?:printf|scanf|malloc|free)\s*\("#, 2)
        ]),
        Candidate("python", [
            (#"(?m)^#![^\r\n]*\bpython[\d.]*\b|^\s*(?:async[ \t]+)?def[ \t]+\w+[ \t]*\([^\r\n]*\)(?:[ \t]*->[^\r\n:]+)?:[ \t]*(?:#.*)?$"#, 6),
            (#"(?m)^\s*from[ \t]+[.\w]+[ \t]+import[ \t]+[\w*(]"#, 5),
            (#"(?m)^\s*(?:for[ \t]+\w+[ \t]+in[ \t]+.+|if[ \t]+.+|with[ \t]+.+):[ \t]*$"#, 2),
            (#"\b(?:None|True|False|enumerate)\b|\b__name__\b"#, 2)
        ]),
        Candidate("go", [
            (#"(?m)^[ \t]*package[ \t]+\w+[ \t]*(?://[^\r\n]*)?$"#, 2),
            (#"(?m)^[ \t]*func[ \t]+(?:\([^\r\n]*\)[ \t]*)?\w+[ \t]*\("#, 5),
            (#"\b(?:fmt\.(?:Print\w*|Sprintf|Errorf)|make\s*\(\s*(?:\[\]|map\[|chan)|go\s+func)\b"#, 5)
        ]),
        Candidate("javascript", [
            (#"\b(?:console\.(?:log|warn|error)|document\.(?:querySelector\w*|getElementById)|module\.exports|require\s*\(\s*[\"'])"#, 5),
            (#"(?m)^\s*(?:export[ \t]+)?(?:const|let|var)[ \t]+[\w$]+[ \t]*=[^\r\n]*=>|\bfunction[ \t]+[\w$]+[ \t]*\([^\r\n]*\)[ \t]*\{"#, 5),
            (#"(?m)^\s*(?:import[ \t]+.+[ \t]+from[ \t]+[\"']|export[ \t]+default\b)"#, 4)
        ]),
        Candidate("sql", [
            (#"(?im)^[ \t]*select\s+[^;]{1,512}\bfrom\s+[\w`\[\"(]"#, 6),
            (#"(?im)^\s*(?:insert\s+into\s+\w+|create\s+(?:table|view)\s+(?:if\s+not\s+exists\s+)?\w+|update\s+\w+\s+set\s+\w+|delete\s+from\s+\w+|alter\s+table\s+\w+)"#, 6),
            (#"(?im)^\s*(?:with\s+\w+\s+as\s*\(|group\s+by\s+\w+|order\s+by\s+\w+)"#, 2)
        ]),
        Candidate("dockerfile", [
            (#"(?im)^\s*#\s*syntax\s*=\s*docker/dockerfile\b|^[ \t]*from[ \t]+scratch\b"#, 6),
            (#"(?im)^[ \t]*from[ \t]+(?:--platform=[^\s]+[ \t]+)?[\w./\x24{}-]+(?::[\w.\x24{}-]+)?(?:[ \t]+as[ \t]+\w+)?[ \t]*$"#, 3),
            (#"(?im)^[ \t]*(?:run|copy|entrypoint|workdir|expose|cmd|add|healthcheck)[ \t]+\S"#, 3)
        ])
    ]

    private static let typedJavaScript = try! NSRegularExpression(
        pattern: #"(?m)^\s*(?:export[ \t]+)?(?:interface[ \t]+\w+|type[ \t]+\w+[ \t]*=|(?:const|let|var)[ \t]+\w+[ \t]*:)"#
    )

    static func language(for sample: String, complete: Bool) -> String? {
        let key = ((complete ? "1" : "0") + sample) as NSString
        if let cached = cache.object(forKey: key) {
            return cached.length == 0 ? nil : cached as String
        }
        let result = detect(in: sample, complete: complete)
        cache.setObject((result ?? "") as NSString, forKey: key, cost: key.length * 2)
        return result
    }

    private static func detect(in sample: String, complete: Bool) -> String? {
        let code = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return nil }
        if complete, code.first == "{" || code.first == "[",
           (try? JSONSerialization.jsonObject(with: Data(code.utf8))) != nil {
            return "json"
        }

        let range = NSRange(location: 0, length: code.utf16.count)
        let isTyped = typedJavaScript.firstMatch(in: code, range: range) != nil
        let scores = candidates.compactMap { candidate -> (language: String, score: Int)? in
            if isTyped, candidate.language == "javascript" { return nil }
            return (candidate.language, candidate.score(code, range: range))
        }
        let hasCPP = scores.contains { $0.language == "cpp" && $0.score >= 4 }
        // C++ files can include C headers alongside C++ syntax.
        let ranked = scores.filter { !hasCPP || $0.language != "c" }.sorted { $0.score > $1.score }
        guard let best = ranked.first, best.score >= 5,
              best.score - (ranked.dropFirst().first?.score ?? 0) >= 2 else { return nil }
        return best.language
    }
}
