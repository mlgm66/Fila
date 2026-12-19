@testable import FilaFormats
import Foundation
import Testing

@Suite("Format detection")
struct FileFormatTests {
    @Test
    func `CAF is detected by extension or v1 header without catching plain text`() {
        let cafHead = Data([0x63, 0x61, 0x66, 0x66, 0x00, 0x01, 0x00, 0x00, 0x64, 0x65, 0x73, 0x63])
        #expect(FileFormat.detect(head: cafHead, name: "renamed.bin") == .audio)
        #expect(FileFormat.isCoreAudio(head: cafHead, name: "renamed.bin"))
        #expect(FileFormat.isCoreAudio(head: Data(), name: "voice.CAF"))
        let plainText = Data("caffeine\n".utf8)
        #expect(FileFormat.detect(head: plainText, name: "notes.txt") == .text)
        #expect(!FileFormat.isCoreAudio(head: plainText, name: "notes.txt"))
    }

    @Test
    func `Content wins over the name, because half these files have no extension`() {
        #expect(FileFormat.detect(head: Data("bplist00".utf8), name: "anything.txt") == .propertyList)
        #expect(FileFormat.detect(head: Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C]), name: "launchd") == .machO)
        #expect(FileFormat.detect(head: Data("%PDF-1.4".utf8), name: "notes") == .pdf)
    }

    @Test
    func `The name is the fallback when nothing is recognised`() {
        #expect(FileFormat.detect(head: Data(), name: "a.plist") == .propertyList)
        #expect(FileFormat.detect(head: Data(), name: "photo.HEIC") == .image)
    }

    @Test
    func `The name alone says nothing without a known extension`() {
        #expect(FileFormat.detect(name: "notes.txt") == .text)
        #expect(FileFormat.detect(name: "hosts") == nil)
        #expect(FileFormat.detect(name: "state.zqx") == nil)
    }

    @Test
    func `Associations use the longest matching suffix regardless of case`() {
        #expect(FileAssociation.matching("BACKUP.TAR.GZ")?.suffix == "tar.gz")
        #expect(FileAssociation.matching("BACKUP.GZ")?.suffix == "gz")
        #expect(FileAssociation.matching("/tmp/archive.tar/.env")?.suffix == "env")
        #expect(FileAssociation.matching("archive.tar.unknown") == nil)
        #expect(FileAssociation.matching("script.svg")?.formats == [.image, .text, .binary])
        #expect(FileAssociation.matching("photo.png")?.formats == [.image, .binary])
    }

    @Test
    func `Outline fonts require a plausible header and keep four independent associations`() throws {
        let header = Data([
            0, 1, 0, 0, 0, 1, 0, 16, 0, 0, 0, 0,
            0x67, 0x6C, 0x79, 0x66, 0, 0, 0, 0, 0, 0, 0, 28, 0, 0, 0, 4,
        ])
        #expect(FileFormat.detect(head: header, name: "unnamed") == .font)
        #expect(FileFormat.detect(head: header.prefix(4), name: "unnamed") == .binary)
        #expect(FileFormat.detect(head: Data("%PDF-1.4".utf8), name: "wrong.TTF") == .pdf)
        var webFont = Data(count: 48)
        webFont.replaceSubrange(0 ..< 4, with: "wOF2".utf8)
        webFont[11] = 48
        webFont[13] = 1
        #expect(FileFormat.detect(head: webFont, name: "wrong.ttf") == .binary)
        for suffix in ["ttf", "otf", "ttc", "dfont"] {
            let association = try #require(FileAssociation.matching("sample." + suffix.uppercased()))
            #expect(association.suffix == suffix)
            #expect(association.formats == [.font, .binary])
        }
        for suffix in ["woff", "woff2"] {
            #expect(FileAssociation.matching("sample." + suffix) == nil)
        }
    }

    @Test
    func `Invalid font resource references and truncated outlines are rejected`() {
        var data = Data(count: 96)
        data[3] = 16
        data[7] = 32
        data[11] = 16
        data[15] = 64
        data[57] = 28
        data[59] = 50
        data.replaceSubrange(62 ..< 66, with: "sfnt".utf8)
        data[69] = 10
        data[72] = 0xFF
        data[73] = 0xFF
        data[77] = 16
        #expect(throws: FormatFailure.notRecognised) { try FontPreview(data: data, name: "past-data.dfont") }
        data[69] = 4
        #expect(throws: FormatFailure.notRecognised) { try FontPreview(data: data, name: "overlapping-map.dfont") }
        #expect(throws: FormatFailure.notRecognised) { try FontPreview(data: Data("OTTO".utf8), name: "truncated.otf") }
    }

    #if os(macOS)
    @Test(arguments: ["Apple Symbols.ttf", "SFNS.ttf"].filter {
        FileManager.default.fileExists(atPath: "/System/Library/Fonts/" + $0)
    })
    func `Noncanonical search hints and named instances do not hide readable sfnt faces`(name: String) throws {
        let url = URL(fileURLWithPath: "/System/Library/Fonts/" + name)
        let data = try Data(contentsOf: url)
        #expect(FileFormat.detect(head: data, name: "") == .font)
        let preview = try FontPreview(data: data, name: name)
        #expect(preview.faces.count == 1)
        #expect(!preview.faces[0].specimen.isEmpty)
        if name == "SFNS.ttf" { #expect(preview.faces[0].weight != nil) }
    }
    #endif

    @Test
    func `TypeScript and MPEG transport streams can share a suffix`() {
        #expect(FileFormat.detect(head: Data("const value = 1".utf8), name: "source.ts") == .text)
        var stream = Data(count: FileFormat.detectionByteCount)
        for offset in [0, 188, 376] {
            stream[offset] = 0x47
        }
        #expect(FileFormat.detect(head: stream, name: "video.ts") == .video)
        #expect(FileFormat.detect(head: Self.zip, name: "f.ts") == .archive)
    }

    @Test
    func `Asset catalogs need the CAR name and BOM store signature`() {
        let store = Data("BOMStore\0\0\0\u{1}".utf8)
        #expect(FileFormat.detect(name: "Assets.CAR") == .assetCatalog)
        #expect(FileFormat.detect(head: store, name: "Assets.CAR") == .assetCatalog)
        #expect(FileFormat.detect(head: store, name: "package.bom") == .binary)
        #expect(FileFormat.detect(head: Data("a text file".utf8), name: "Assets.car") == .text)
        #expect(FileFormat.detect(head: Self.zip, name: "Assets.car") == .archive)
    }

    /// The system declares `.bin` as MacBinary, an archive. On a device it is
    /// firmware or a dump, and its archive browser was empty or a failure.
    @Test
    func `A .bin is binary unless its bytes say archive`() {
        #expect(FileFormat.detect(name: "firmware.bin") == .binary)
        #expect(FileFormat.detect(head: Data(), name: "empty.bin") == .binary)
        #expect(FileFormat.detect(head: Data((0 ..< 512).map { UInt8($0 % 251) }), name: "random.bin") == .binary)
        #expect(FileFormat.detect(head: Data([0x50, 0x4B, 0x03, 0x04]), name: "bundle.bin") == .archive)
    }

    @Test
    func `A NUL byte is what separates a binary from something worth editing`() {
        #expect(FileFormat.detect(head: Data("# Fila\nhello".utf8), name: "unnamed") == .text)
        #expect(FileFormat.detect(head: Data([0x68, 0x00, 0x69]), name: "unnamed") == .binary)
    }

    @Test(arguments: ["main.caml", "document.xml", "unnamed", "module.dylib"])
    func `CAML and generic XML are text, regardless of their XML declaration`(name: String) {
        let head = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<caml xmlns=\"http://www.apple.com/CoreAnimation/1.0\"><CALayer/>".utf8)
        #expect(FileFormat.detect(head: head, name: name) == .text)
        #expect(FileFormat.detect(head: Data("<?xml version=\"1.0\"?><document><!-- <plist> --></document>".utf8), name: name) == .text)
    }

    @Test
    func `An XML plist is identified by its root, including after a BOM and comments`() {
        let head = Data("\u{feff}<?xml version=\"1.0\"?>\n<!-- preferences -->\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict>".utf8)
        #expect(FileFormat.detect(head: head, name: "settings") == .propertyList)
        #expect(FileFormat.detect(head: Data("<plist><dict/>".utf8), name: "settings.xml") == .propertyList)
    }

    @Test
    func `Text fallback accepts legacy bytes and a multibyte character cut by the detection window`() {
        let truncated = Data((String(repeating: "a", count: 511) + "你好").utf8.prefix(FileFormat.detectionByteCount))
        #expect(FileFormat.detect(head: truncated, name: "unknown") == .text)
        #expect(FileFormat.detect(head: Data([0x63, 0x61, 0x66, 0xE9, 0x0A]), name: "unknown") == .text)
        #expect(FileFormat.detect(head: Data(), name: "unknown") == .text)
        #expect(FileFormat.detect(head: Data([0x01, 0x02, 0x03]), name: "unknown") == .binary)
    }

    @Test(arguments: ["page.html", "page.HTM", "page.xhtml"])
    func `HTML opens in the page viewer while known signatures take priority`(name: String) {
        let source = Data("<!doctype html><p>Preview</p>".utf8)
        #expect(FileFormat.detect(name: name) == .html)
        #expect(FileFormat.detect(head: source, name: name) == .html)
        #expect(FileFormat.detect(head: Data("%PDF-1.7".utf8), name: name) == .pdf)
    }

    @Test
    func `System types cover formats outside the extension table`() {
        #expect(FileFormat.detect(head: Data(), name: "picture.svg") == .image)
        #expect(FileFormat.detect(head: Data(), name: "picture.tif") == .image)
        #expect(FileFormat.detect(head: Data(), name: "animation.caml") == .text)
    }

    @Test(arguments: ["apng", "avif", "ico", "jp2", "psd", "tga"])
    func `Raster preview routes do not depend on the OS type database`(ext: String) {
        #expect(FileFormat.detect(name: "picture.\(ext)") == .image)
    }

    private static let zip = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00])
    private static let compoundFile = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00])

    @Test(arguments: [
        "report.docx", "deck.pptx", "sheet.XLSX", "notes.pages", "budget.numbers", "talk.key", "macro.xlsm",
        "macro.dotm", "sheet.xlsb",
    ])
    func `A ZIP named as a document is that document, not an archive`(name: String) {
        #expect(FileFormat.detect(head: Self.zip, name: name) == .document)
        #expect(FileFormat.detect(name: name) == .document)
    }

    @Test(arguments: ["report.doc", "deck.ppt", "sheet.xls", "show.pps"])
    func `An OLE compound file named as a legacy Office document is that document`(name: String) {
        #expect(FileFormat.detect(head: Self.compoundFile, name: name) == .document)
    }

    @Test
    func `RTF is a document when its bytes say RTF`() {
        #expect(FileFormat.detect(head: Data("{\\rtf1\\ansi hello}".utf8), name: "letter.rtf") == .document)
        #expect(FileFormat.detect(name: "letter.rtf") == .document)
    }

    @Test
    func `A document extension over the wrong bytes is detected as the bytes are`() {
        // A PEM private key and a plain-text README are the usual strangers.
        #expect(FileFormat.detect(head: Data("-----BEGIN PRIVATE KEY-----\n".utf8), name: "server.key") == .text)
        #expect(FileFormat.detect(head: Data("Read me first.\n".utf8), name: "README.doc") == .text)
        #expect(FileFormat.detect(head: Data("%PDF-1.7".utf8), name: "report.docx") == .pdf)
        #expect(FileFormat.detect(head: Self.zip, name: "report.doc") == .archive)
        #expect(FileFormat.detect(head: Data([0x01, 0x02, 0x03]), name: "deck.pptx") == .binary)
    }

    @Test
    func `With no bytes, the name decides, as it does for a list icon`() {
        #expect(FileFormat.detect(head: Data(), name: "report.docx") == .document)
        #expect(FileFormat.detect(head: Data(), name: "document.rtf") == .document)
    }

    @Test
    func `Without a name, a document's bytes are their container: archive, hex or text`() {
        #expect(FileFormat.detect(head: Self.zip, name: "") == .archive)
        #expect(FileFormat.detect(head: Self.compoundFile, name: "") == .binary)
        #expect(FileFormat.detect(head: Data("{\\rtf1 hello}".utf8), name: "") == .text)
    }

    @Test(arguments: ["archive.zip", "notes.txt", "spreadsheet.csv", "notes.odt", "unnamed"])
    func `Names outside the document table are not documents`(name: String) {
        #expect(FileFormat.detect(name: name) != .document)
    }

    @Test
    func `Mach-O requires content evidence; static libraries are archives`() {
        #expect(FileFormat.detect(head: Data("ordinary text".utf8), name: "module.dylib") == .text)
        #expect(FileFormat.detect(head: Data("ordinary text".utf8), name: "module.so") == .text)
        #expect(FileFormat.detect(head: Data("!<arch>\n".utf8), name: "library.a") == .archive)
        #expect(FileFormat.detect(head: Data(), name: "library.a") == .archive)
        #expect(FileFormat.detect(head: Data([0xFE, 0xED, 0xFA, 0xCF]), name: "main.caml") == .machO)
    }
}
