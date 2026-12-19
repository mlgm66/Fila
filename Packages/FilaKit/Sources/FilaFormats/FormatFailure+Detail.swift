import Foundation

extension FormatFailure {
    public enum Detail: Hashable, Sendable {
        case diagnostic(String)
        indirect case context(Detail, Detail)
        case truncated
        case truncatedName
        case invalidPropertyListValue
        case writeFailed
        case unreadableSignature
        case truncatedEntitlements
        case unreadableArchitectures
        case invalidArchitecture
        case invalidArchitectureList
        case missingArchitecture
        case truncatedMachHeader
        case headerExceedsFile
        case headerTooLarge
        case truncatedLoadCommands
        case invalidHeaderSize
        case mismatchedLoadCommands
        case architectureNotFound
        case unreadableLoadCommands
        case unreadableRunpaths
        case invalidRunpath
        case truncatedLoadCommand
        case unreadableLoadCommand
        case truncatedVersion
        case invalidEntryOffset
        case symbolsOutOfBounds
        case segmentOutOfBounds
        case invalidSignature
        case truncatedSignature
        case invalidSigningIdentifier
        case truncatedTeamIdentifier
        case passwordUnsupported(String)
        case archiveFinished
        case invalidEntryName(String)
        case changedSize(String)
        case unsupportedArchiveFormat
        case setBlockSize
        case setPassword
        case openArchive
        case closeArchive
        case writeHeader
        case finishEntry
        case unreadableContents
        case integerOutOfRange
        case propertyListTooComplex

        public var localized: String {
            switch self {
            case let .diagnostic(value): value
            case let .context(stage, reason): "\(stage.localized): \(reason.localized)"
            case .truncated: String(localized: "it is truncated", bundle: .module)
            case .truncatedName: String(localized: "a name inside it is truncated", bundle: .module)
            case .invalidPropertyListValue: String(localized: "it contains a value a property list cannot hold", bundle: .module)
            case .writeFailed: String(localized: "these changes could not be written", bundle: .module)
            case .unreadableSignature: String(localized: "its code signature could not be read", bundle: .module)
            case .truncatedEntitlements: String(localized: "its entitlements are truncated", bundle: .module)
            case .unreadableArchitectures: String(localized: "its list of architectures could not be read", bundle: .module)
            case .invalidArchitecture: String(localized: "one of its architectures is invalid", bundle: .module)
            case .invalidArchitectureList: String(localized: "its architecture list is invalid", bundle: .module)
            case .missingArchitecture: String(localized: "one of its architectures is missing from the file", bundle: .module)
            case .truncatedMachHeader: String(localized: "its Mach-O header is truncated", bundle: .module)
            case .headerExceedsFile: String(localized: "its header describes more data than the file holds", bundle: .module)
            case .headerTooLarge: String(localized: "its header is too large to read", bundle: .module)
            case .truncatedLoadCommands: String(localized: "its load command list is truncated", bundle: .module)
            case .invalidHeaderSize: String(localized: "part of its header is the wrong size", bundle: .module)
            case .mismatchedLoadCommands: String(localized: "its load commands do not match the header", bundle: .module)
            case .architectureNotFound: String(localized: "this architecture is not in the file", bundle: .module)
            case .unreadableLoadCommands: String(localized: "its load commands could not be read", bundle: .module)
            case .unreadableRunpaths: String(localized: "its runpaths could not be read", bundle: .module)
            case .invalidRunpath: String(localized: "a runpath entry is invalid", bundle: .module)
            case .truncatedLoadCommand: String(localized: "a load command is truncated", bundle: .module)
            case .unreadableLoadCommand: String(localized: "a load command could not be read", bundle: .module)
            case .truncatedVersion: String(localized: "its version information is truncated", bundle: .module)
            case .invalidEntryOffset: String(localized: "its entry offset is outside this architecture", bundle: .module)
            case .symbolsOutOfBounds: String(localized: "its symbols are outside this architecture", bundle: .module)
            case .segmentOutOfBounds: String(localized: "a segment or section is outside this architecture", bundle: .module)
            case .invalidSignature: String(localized: "its code signature is invalid", bundle: .module)
            case .truncatedSignature: String(localized: "its code signature is truncated", bundle: .module)
            case .invalidSigningIdentifier: String(localized: "its signing identifier is invalid", bundle: .module)
            case .truncatedTeamIdentifier: String(localized: "its team identifier is truncated", bundle: .module)
            case let .passwordUnsupported(format): String(localized: "a password on a \(format) archive", bundle: .module)
            case .archiveFinished: String(localized: "the archive is already finished", bundle: .module)
            case let .invalidEntryName(name): String(localized: "“\(name)” is not a name an archive may carry", bundle: .module)
            case let .changedSize(name): String(localized: "“\(name)” changed size while it was being archived", bundle: .module)
            case .unsupportedArchiveFormat: String(localized: "this archive format cannot be created", bundle: .module)
            case .setBlockSize: String(localized: "Setting the final block size", bundle: .module)
            case .setPassword: String(localized: "Setting the archive password", bundle: .module)
            case .openArchive: String(localized: "Opening the archive", bundle: .module)
            case .closeArchive: String(localized: "Closing the archive", bundle: .module)
            case .writeHeader: String(localized: "Writing the entry header", bundle: .module)
            case .finishEntry: String(localized: "Finishing the archive entry", bundle: .module)
            case .unreadableContents: String(localized: "its contents could not be read", bundle: .module)
            case .integerOutOfRange: String(localized: "an integer outside the signed 64-bit range", bundle: .module)
            case .propertyListTooComplex: String(localized: "a property list this large or this deeply nested", bundle: .module)
            }
        }
    }
}
