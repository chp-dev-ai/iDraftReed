import AppKit

struct EditorTheme {
    let background: NSColor
    let text: NSColor
    let secondary: NSColor
    let accent: NSColor
    let heading: NSColor
    let codeBackground: NSColor
    let quoteBackground: NSColor
    let tableHeaderBackground: NSColor
    let tableBorder: NSColor
    let tableHeaderCGColor: CGColor
    let tableBorderCGColor: CGColor
    let codeString: NSColor
    let codeNumber: NSColor
    let lineSpacing: CGFloat
    let fontFamily: String?
    let headingFamily: String?

    static func palette(for preference: AppPreferences.Theme) -> EditorTheme {
        switch preference {
        case .system, .light, .dark: .native
        case .github: .github
        case .gothic: .gothic
        case .newsprint: .newsprint
        case .night: .night
        case .pixyll: .pixyll
        case .whitey: .whitey
        }
    }

    private static let paper = adaptiveColor(light: 0xfaf9f6, dark: 0x202321, highContrast: .textBackgroundColor)
    private static let graphite = adaptiveColor(light: 0x25292b, dark: 0xe8ece8, highContrast: .textColor)
    static let navigationAccent = adaptiveColor(light: 0x326256, dark: 0xa5cbbb, highContrast: .controlAccentColor)

    static let native = EditorTheme(background: paper, text: graphite,
        secondary: .secondaryLabelColor, accent: navigationAccent, heading: graphite,
        lineSpacing: 5, fontFamily: nil, headingFamily: nil)

    static let github = EditorTheme(0xffffff, 0x1f2933, 0x546273, 0x0964bd, 0x172334, spacing: 4)
    static let gothic = EditorTheme(0xf0f1f3, 0x252933, 0x4e5565, 0x5452a0, 0x242135, spacing: 4,
        body: "AvenirNext-Regular", headings: "AvenirNext-DemiBold")
    static let newsprint = EditorTheme(0xf6eee0, 0x32291e, 0x665743, 0x914126, 0x39291e, spacing: 5,
        body: "Georgia", headings: "Georgia-Bold")
    static let night = EditorTheme(0x20252d, 0xe0e6ee, 0xaebac9, 0x8cc6ff, 0xf5f7fb, spacing: 4)
    static let pixyll = EditorTheme(0xfcfaf7, 0x283237, 0x57656a, 0x126e6a, 0x1e3435, spacing: 6,
        body: "Palatino-Roman", headings: "AvenirNext-DemiBold")
    static let whitey = EditorTheme(0xffffff, 0x333333, 0x5b5b5b, 0x415c78, 0x202020, spacing: 5,
        body: "HelveticaNeue", headings: "HelveticaNeue-Bold")

    func codeColor(_ kind: CodeHighlight.Kind) -> NSColor {
        switch kind {
        case .keyword: accent
        case .comment: secondary
        case .string: codeString
        case .number: codeNumber
        }
    }

    func resolved(for appearance: NSAppearance) -> EditorTheme {
        var result: EditorTheme!
        appearance.performAsCurrentDrawingAppearance {
            func flatten(_ color: NSColor) -> NSColor {
                color.usingColorSpace(.sRGB) ?? color
            }
            let resolvedText = flatten(text)
            result = EditorTheme(
                background: flatten(background),
                text: resolvedText,
                secondary: flatten(secondary),
                accent: flatten(accent),
                heading: flatten(heading),
                codeBackground: flatten(resolvedText.withAlphaComponent(0.065)),
                quoteBackground: flatten(resolvedText.withAlphaComponent(0.035)),
                tableHeaderBackground: flatten(resolvedText.withAlphaComponent(0.075)),
                tableBorder: flatten(resolvedText.withAlphaComponent(0.24)),
                codeString: flatten(codeString),
                codeNumber: flatten(codeNumber),
                lineSpacing: lineSpacing,
                fontFamily: fontFamily,
                headingFamily: headingFamily
            )
        }
        return result
    }

    func font(size: CGFloat, heading: Bool = false) -> NSFont {
        let family = heading ? headingFamily : fontFamily
        if let family, let font = NSFont(name: family, size: size) { return font }
        return .systemFont(ofSize: size, weight: heading ? .semibold : .regular)
    }

    private static let defaultCodeString = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.62, green: 0.84, blue: 0.66, alpha: 1)
            : NSColor(srgbRed: 0.12, green: 0.39, blue: 0.27, alpha: 1)
    }
    private static let defaultCodeNumber = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.76, blue: 0.51, alpha: 1)
            : NSColor(srgbRed: 0.57, green: 0.30, blue: 0.11, alpha: 1)
    }

    private static func adaptiveColor(light: UInt32, dark: UInt32, highContrast: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.name {
            case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                 .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark:
                return highContrast
            case .darkAqua, .vibrantDark:
                return color(dark)
            case .aqua, .vibrantLight:
                return color(light)
            default:
                switch appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                                                    .aqua, .darkAqua]) {
                case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua: return highContrast
                case .darkAqua: return color(dark)
                default: return color(light)
                }
            }
        }
    }

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private init(background: NSColor, text: NSColor, secondary: NSColor, accent: NSColor, heading: NSColor,
                 codeBackground: NSColor? = nil, quoteBackground: NSColor? = nil,
                 tableHeaderBackground: NSColor? = nil, tableBorder: NSColor? = nil,
                 codeString: NSColor = EditorTheme.defaultCodeString,
                 codeNumber: NSColor = EditorTheme.defaultCodeNumber,
                 lineSpacing: CGFloat, fontFamily: String?, headingFamily: String?) {
        self.background = background
        self.text = text
        self.secondary = secondary
        self.accent = accent
        self.heading = heading
        self.codeBackground = codeBackground ?? text.withAlphaComponent(0.065)
        self.quoteBackground = quoteBackground ?? text.withAlphaComponent(0.035)
        let resolvedHeader = tableHeaderBackground ?? text.withAlphaComponent(0.075)
        let resolvedBorder = tableBorder ?? text.withAlphaComponent(0.24)
        self.tableHeaderBackground = resolvedHeader
        self.tableBorder = resolvedBorder
        self.tableHeaderCGColor = resolvedHeader.cgColor
        self.tableBorderCGColor = resolvedBorder.cgColor
        self.codeString = codeString
        self.codeNumber = codeNumber
        self.lineSpacing = lineSpacing
        self.fontFamily = fontFamily
        self.headingFamily = headingFamily
    }

    private init(_ background: UInt32, _ text: UInt32, _ secondary: UInt32, _ accent: UInt32, _ heading: UInt32,
                 spacing: CGFloat, body: String? = nil, headings: String? = nil) {
        self.init(background: Self.color(background), text: Self.color(text), secondary: Self.color(secondary),
                  accent: Self.color(accent), heading: Self.color(heading), lineSpacing: spacing,
                  fontFamily: body, headingFamily: headings)
    }
}
