import Foundation

public struct FileAssociation: Sendable {
    public enum Group: CaseIterable, Sendable {
        case images, documents, fonts, textAndData, sourceCode, web, propertyLists, media, archives, binaryData

        public var associations: [FileAssociation] {
            definitions.flatMap { format, suffixes in
                suffixes.split(whereSeparator: \.isWhitespace).map {
                    FileAssociation(suffix: String($0), suggestedFormat: format)
                }
            }
        }

        private var definitions: [(FileFormat, String)] {
            switch self {
            case .images:
                [
                    (.image, """
                    png apng jpg jpeg jpe jfif gif heic heif hif webp svg tiff tif bmp jp2 psd tga icns ico
                    """),
                    (.assetCatalog, """
                    car
                    """),
                ]
            case .documents:
                [
                    (.pdf, """
                    pdf
                    """),
                    (.document, """
                    doc dot docx docm dotx dotm xls xlsx xlsm xlsb xlt xltx xltm xla ppt pps pot pptx pptm ppsx
                    ppsm potx potm pages numbers key rtf
                    """),
                ]
            case .fonts:
                [(.font, "ttf otf ttc dfont")]
            case .textAndData:
                [
                    (.text, """
                    txt text list md mdown markdown rst adoc log ips crash panic csv tsv json json5 jsonl ndjson
                    geojson xml xsd xsl xslt dtd rss yaml yml toml srt vtt po ini cfg conf properties env diff
                    patch eml
                    """),
                ]
            case .sourceCode:
                [
                    (.text, """
                    swift c h m mm cpp cc cxx hpp hh hxx cs java kt kts go rs py pyw rb gemspec podspec pl pm
                    lua php r jl hs ml mli ex exs elm dart scala sh bash zsh fish bat ps1 applescript s asm sql
                    tex sty cls proto graphql
                    """),
                ]
            case .web:
                [
                    (.html, """
                    html htm xhtml
                    """),
                    (.text, """
                    css scss sass less js mjs cjs jsx ts mts cts tsx vue svelte astro coffee
                    """),
                ]
            case .propertyLists:
                [
                    (.propertyList, """
                    plist strings stringsdict entitlements xcprivacy
                    """),
                    (.text, """
                    pbxproj xcconfig storyboard xib xcworkspacedata xcscheme xcstrings gradle cmake csproj
                    """),
                    (.records, """
                    vcf vcard ics
                    """),
                ]
            case .media:
                [
                    (.audio, """
                    mp3 m4a m4b m4r wav aac aiff aif caf flac
                    """),
                    (.video, """
                    mp4 mov m4v
                    """),
                ]
            case .archives:
                [
                    (.archive, """
                    zip 7z rar tar gz tar.gz tgz bz2 tar.bz2 tbz tbz2 xz tar.xz txz zst tar.zst lz4 tar.lz4 lzma
                    cpio xar cab lha lzh a ar iso cbz cbr cb7 jar aar war ear xpi ipsw apk ipa tipa deb pkg
                    """),
                ]
            case .binaryData:
                [
                    (.sqlite, """
                    sqlite sqlite3 db db3 sqlitedb s3db sl3
                    """),
                    (.machO, """
                    o dylib
                    """),
                    (.binary, """
                    bin elf so wasm
                    """),
                ]
            }
        }
    }

    public let suffix: String
    public let suggestedFormat: FileFormat

    public var formats: [FileFormat] {
        switch suggestedFormat {
        case .propertyList, .html, .records:
            [suggestedFormat, .text, .binary]
        case .image where suffix == "svg":
            [.image, .text, .binary]
        case .document where suffix == "rtf":
            [.document, .text, .binary]
        case .binary:
            [.binary]
        default:
            [suggestedFormat, .binary]
        }
    }

    private static let bySuffix = Dictionary(uniqueKeysWithValues: Group.allCases.flatMap {
        $0.associations.map { ($0.suffix, $0) }
    })

    public static func matching(_ name: String) -> FileAssociation? {
        let name = (name as NSString).lastPathComponent
        guard let dot = name.lastIndex(of: ".") else { return nil }
        let extensionName = name[name.index(after: dot)...].lowercased()
        if let priorDot = name[..<dot].lastIndex(of: "."),
           let compound = bySuffix[name[name.index(after: priorDot)...].lowercased()]
        {
            return compound
        }
        return bySuffix[extensionName]
    }
}
