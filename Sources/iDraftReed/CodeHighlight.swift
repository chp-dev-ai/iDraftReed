import Foundation

enum CodeHighlight {
    enum Kind: CaseIterable {
        case comment, string, number, keyword
    }

    struct Token: Equatable {
        let range: NSRange
        let kind: Kind
    }

    private struct Grammar {
        let expression: NSRegularExpression
        let keywords: Set<String>
        let ignoresCase: Bool

        init(comments: String = #"(?!)"#, strings: String = CodeHighlight.quoted,
             keywords: String = "", ignoresCase: Bool = false) {
            let number = #"(?<![\p{L}\p{N}_])(?:0[xX][\da-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?)(?![\p{L}\p{N}_])"#
            let word = #"[\p{L}_][\p{L}\p{N}_]*"#
            expression = try! NSRegularExpression(pattern: "(\(comments))|(\(strings))|(\(number))|(\(word))")
            self.keywords = Set(keywords.split(separator: " ").map(String.init))
            self.ignoresCase = ignoresCase
        }
    }

    private static let quoted = #""(?:\\[^\r\n]|[^"\\\r\n])*+(?:"|(?=\r|\n|\z))|'(?:\\[^\r\n]|[^'\\\r\n])*+(?:'|(?=\r|\n|\z))"#
    private static let slashComments = #"//[^\r\n]*|/\*(?:[^*]|\*(?!/))*+(?:\*/|\z)"#
    private static let hashComments = #"#[^\r\n]*"#
    private static let tripleDouble = #"\x22{3}(?:(?!\x22{3})[\s\S])*+(?:\x22{3}|\z)"#
    private static let tripleSingle = #"'''(?:(?!''')[\s\S])*+(?:'''|\z)"#
    private static let common = "if else for while return break continue switch case default try catch throw true false null nil"

    private static let languages: [(names: [String], grammar: Grammar)] = {
        let swift = Grammar(comments: slashComments, strings: tripleDouble + "|" + quoted,
            keywords: common + " import let var func struct class enum protocol extension init deinit guard defer in where as is self Self super public private fileprivate internal open static final override mutating async await throws rethrows actor nonisolated some any typealias associatedtype weak unowned")
        let javascript = Grammar(comments: slashComments, strings: #"`(?:\\[\s\S]|[^`\\])*+(?:`|\z)|"# + quoted,
            keywords: common + " const let var function import export from class extends new this super async await yield typeof instanceof undefined interface type implements public private readonly enum satisfies")
        let python = Grammar(comments: hashComments, strings: tripleDouble + "|" + tripleSingle + "|" + quoted,
            keywords: "def class if elif else for while in is not and or return yield import from as try except finally raise with pass break continue lambda async await global nonlocal del assert match case True False None")
        let shell = Grammar(comments: #"(?:^|(?<=[\t \n;]))#[^\r\n]*"#, keywords: "if then elif else fi for in do done while until case esac function local export return exit set unset read echo printf true false")
        let json = Grammar(keywords: "true false null")
        let yaml = Grammar(comments: hashComments, keywords: "true false null yes no on off", ignoresCase: true)
        let sql = Grammar(comments: #"--[^\r\n]*|/\*(?:[^*]|\*(?!/))*+(?:\*/|\z)"#,
            keywords: "select from where as distinct with insert into values update set delete create table alter drop join left right inner outer on and or not null true false group by order asc desc having limit offset union case when then else end", ignoresCase: true)
        let cFamily = Grammar(comments: slashComments,
            keywords: common + " const new delete sizeof struct enum union class typedef using namespace include void char int float double bool short long auto static extern volatile signed unsigned public protected private final interface package import native abstract synchronized this super fn let mut pub trait impl use mod crate match move type unsafe async await defer go func map range chan package import select var")
        let html = Grammar(comments: #"<!--(?:(?!-->)[\s\S])*+(?:-->|\z)"#,
            strings: quoted + #"|</?[\p{L}][\p{L}\p{N}:-]*"#)
        let css = Grammar(comments: #"/\*(?:[^*]|\*(?!/))*+(?:\*/|\z)"#,
            keywords: "important media supports keyframes import font face inherit initial unset")
        let csharp = Grammar(comments: slashComments,
            strings: #"@"(?:""|[^"])*(?:"|\z)|"# + quoted,
            keywords: common + " using namespace class struct interface enum record delegate public private protected internal static virtual override sealed abstract async await new var string int bool void get set init foreach in is as using lock yield")
        let kotlin = Grammar(comments: slashComments, strings: tripleDouble + "|" + quoted,
            keywords: common + " package import class interface object data sealed enum fun val var when in is as this super companion suspend override open private inline typealias")
        let php = Grammar(comments: slashComments + "|" + hashComments,
            keywords: common + " function class public protected private static abstract final namespace use new echo print foreach elseif endif match fn require require_once include include_once trait interface extends implements array", ignoresCase: true)
        let ruby = Grammar(comments: hashComments,
            keywords: common + " def class module end do begin rescue ensure elsif unless until then yield self super require attr_reader attr_accessor defined")
        let lua = Grammar(comments: #"--\[\[(?:(?!\]\])[\s\S])*+(?:\]\]|\z)|--[^\r\n]*"#,
            strings: #"\[\[(?:(?!\]\])[\s\S])*+(?:\]\]|\z)|"# + quoted,
            keywords: "and break do else elseif end false for function goto if in local nil not or repeat return then true until while")
        let r = Grammar(comments: hashComments, keywords: "function if else for in while repeat next break TRUE FALSE NULL NA NaN Inf")
        let dart = Grammar(comments: slashComments, strings: tripleDouble + "|" + tripleSingle + "|" + quoted,
            keywords: common + " import export library part class enum extension mixin typedef implements with extends async await yield late final const var void dynamic required factory get set this super")
        let powershell = Grammar(comments: #"<#(?:(?!#>)[\s\S])*+(?:#>|\z)|#[^\r\n]*"#,
            keywords: common + " function param begin process end foreach in elseif do until trap filter enum class using data workflow", ignoresCase: true)
        let toml = Grammar(comments: hashComments, strings: tripleDouble + "|" + tripleSingle + "|" + quoted,
            keywords: "true false")
        let dockerfile = Grammar(comments: #"(?m:^[ \t]*#[^\r\n]*)"#,
            keywords: "from run cmd label expose env add copy entrypoint volume user workdir arg onbuild stopsignal healthcheck shell as", ignoresCase: true)
        let cmake = Grammar(comments: hashComments, keywords: "cmake_minimum_required project add_executable add_library target_link_libraries target_include_directories target_compile_definitions find_package include add_subdirectory option set unset if elseif else endif for foreach endforeach while endwhile function endfunction macro endmacro message install return", ignoresCase: true)
        let objectiveC = Grammar(comments: slashComments,
            keywords: common + " interface implementation protocol property synthesize dynamic selector encode autoreleasepool import end id instancetype YES NO nil const void self super typedef struct enum")
        return [
            (["swift"], swift), (["javascript", "js", "jsx"], javascript),
            (["typescript", "ts", "tsx"], javascript), (["python", "py"], python),
            (["bash", "sh", "zsh", "shell"], shell), (["json"], json),
            (["jsonc"], Grammar(comments: slashComments, keywords: "true false null")),
            (["yaml", "yml"], yaml), (["sql"], sql), (["c"], cFamily),
            (["cpp", "c++"], cFamily), (["java"], cFamily), (["go", "golang"], cFamily),
            (["rust", "rs"], cFamily), (["html"], html), (["xml"], html), (["css"], css),
            (["csharp", "cs", "c#"], csharp), (["kotlin", "kt", "kts"], kotlin), (["php"], php),
            (["ruby", "rb"], ruby), (["lua"], lua), (["r", "rscript"], r), (["dart"], dart),
            (["powershell", "ps1", "pwsh"], powershell), (["toml"], toml),
            (["dockerfile", "docker"], dockerfile), (["cmake"], cmake),
            (["objective-c", "objc", "objectivec"], objectiveC),
            (["ini", "cfg"], Grammar(comments: #"(?m:^[ \t]*[;#][^\r\n]*)"#,
                                     keywords: "true false yes no on off", ignoresCase: true))
        ]
    }()

    static let templateLanguages = languages.compactMap { $0.names.first }.sorted()

    private static let grammars = Dictionary(uniqueKeysWithValues: languages.flatMap { language in
        language.names.map { ($0, language.grammar) }
    })

    static let blockLimit = 32 * 1024
    static let documentBudget = 96 * 1024

    static func supports(_ language: String) -> Bool { grammars[language.lowercased()] != nil }

    static func language(for url: URL?) -> String? {
        switch url?.pathExtension.lowercased() {
        case "json": "json"
        case "yaml", "yml": "yaml"
        default: nil
        }
    }

    static func tokens(in source: String, range: NSRange, language: String, limit: Int,
                       enforcesBlockLimit: Bool = true) -> [Token] {
        guard range.length > 0, !enforcesBlockLimit || range.length <= blockLimit, limit > 0,
              let grammar = grammars[language.lowercased()] else { return [] }
        let text = source as NSString
        var result: [Token] = []
        let groups = Kind.allCases
        grammar.expression.enumerateMatches(in: source, options: [], range: range) { match, _, stop in
            guard let match else { return }
            for (index, kind) in groups.enumerated() {
                let token = match.range(at: index + 1)
                guard token.location != NSNotFound else { continue }
                if kind == .keyword {
                    let word = text.substring(with: token)
                    guard grammar.keywords.contains(grammar.ignoresCase ? word.lowercased() : word) else { break }
                }
                result.append(Token(range: token, kind: kind))
                if result.count == limit { stop.pointee = true }
                break
            }
        }
        return result
    }
}
