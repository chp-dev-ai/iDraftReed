import Foundation

enum EquationNumbering: String, CaseIterable, Codable, Sendable {
    case none, ams, all

    var title: String {
        switch self {
        case .none: L10n.text("No automatic numbering")
        case .ams: L10n.text("AMS numbering rules")
        case .all: L10n.text("Number all displayed equations")
        }
    }
}

struct MarkdownExtensions: Codable, Equatable {
    var automaticLinks = true
    var alerts = true
    var highlight = true
    var subscriptText = false
    var superscriptText = false
    var inlineMath = false
    var blockMath = true
    var latexMathDelimiters = false
    var fencedMath = true
    var legacyInlineMath = false
    var equationNumbering: EquationNumbering = .none

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        automaticLinks = try values.decodeIfPresent(Bool.self, forKey: .automaticLinks) ?? automaticLinks
        alerts = try values.decodeIfPresent(Bool.self, forKey: .alerts) ?? alerts
        highlight = try values.decodeIfPresent(Bool.self, forKey: .highlight) ?? highlight
        subscriptText = try values.decodeIfPresent(Bool.self, forKey: .subscriptText) ?? subscriptText
        superscriptText = try values.decodeIfPresent(Bool.self, forKey: .superscriptText) ?? superscriptText
        inlineMath = try values.decodeIfPresent(Bool.self, forKey: .inlineMath) ?? inlineMath
        blockMath = try values.decodeIfPresent(Bool.self, forKey: .blockMath) ?? blockMath
        latexMathDelimiters = try values.decodeIfPresent(Bool.self, forKey: .latexMathDelimiters) ?? latexMathDelimiters
        fencedMath = try values.decodeIfPresent(Bool.self, forKey: .fencedMath) ?? fencedMath
        legacyInlineMath = try values.decodeIfPresent(Bool.self, forKey: .legacyInlineMath) ?? legacyInlineMath
        equationNumbering = try values.decodeIfPresent(EquationNumbering.self, forKey: .equationNumbering) ?? .none
    }
}
