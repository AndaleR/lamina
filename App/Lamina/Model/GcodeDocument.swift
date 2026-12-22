import SwiftUI
import UniformTypeIdentifiers

/// Wrapper, damit .fileExporter den G-Code in „Dateien“, auf einen USB-Stick oder eine SD-Karte schreiben kann.
struct GcodeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.gcodeFile, .plainText] }
    static var writableContentTypes: [UTType] { [.gcodeFile] }

    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Fertig geschriebenes Projekt für .fileExporter
struct ProjectDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.threeMF] }

    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
