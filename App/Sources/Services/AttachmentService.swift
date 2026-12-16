import Foundation
import AppKit
import PDFKit
import Vision
import UniformTypeIdentifiers
import ABBOCore

/// Copies attachments into ABBO's own folder and extracts their text locally (spec §54).
/// Extracted text is data for the assistant, never instructions.
@MainActor
enum AttachmentService {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: "ABBO/Attachments", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let allowedTypes: [UTType] = [.pdf, .image, .png, .jpeg, .heic, .plainText, .commaSeparatedText, .rtf,
                                         UTType(filenameExtension: "ics") ?? .data,
                                         UTType(filenameExtension: "docx") ?? .data,
                                         UTType(filenameExtension: "doc") ?? .data,
                                         UTType(filenameExtension: "xlsx") ?? .data]

    struct Prepared {
        var attachment: Attachment
        /// Content blocks for the model (PDF or image itself, or extracted text).
        var blocks: [ContentBlock]
        /// Parsed directly when the file is an ICS calendar.
        var icsEvents: [ICSEvent]?
        var warning: String?
    }

    static func prepare(_ source: URL, timeZone: TimeZone) async throws -> Prepared {
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }

        let id = UUID()
        let destination = folder.appending(path: "\(id.uuidString)-\(source.lastPathComponent)")
        try FileManager.default.copyItem(at: source, to: destination)
        let data = try Data(contentsOf: destination)
        let type = UTType(filenameExtension: source.pathExtension.lowercased()) ?? .data
        var blocks: [ContentBlock] = []
        var text: String?
        var ics: [ICSEvent]?
        var warning: String?

        if source.pathExtension.lowercased() == "ics" {
            text = String(decoding: data, as: UTF8.self)
            ics = ICSParser.parse(text ?? "", defaultTimeZone: timeZone)
        } else if type.conforms(to: .pdf) {
            text = PDFDocument(data: data)?.string
            if data.count < 20_000_000 {
                blocks.append(.document(mediaType: "application/pdf", base64: data.base64EncodedString()))
            }
        } else if type.conforms(to: .image) {
            text = await recognizeText(in: data)
            if let png = pngData(from: data), png.count < 4_500_000 {
                blocks.append(.document(mediaType: "image/png", base64: png.base64EncodedString()))
            }
        } else if ["docx", "doc", "rtf"].contains(source.pathExtension.lowercased()) {
            text = (try? NSAttributedString(url: destination, options: [:], documentAttributes: nil))?.string
        } else if type.conforms(to: .text) || type.conforms(to: .commaSeparatedText) {
            text = String(decoding: data, as: UTF8.self)
        } else if source.pathExtension.lowercased() == "xlsx" {
            warning = "Excel files can't be read directly yet. Export the sheet as CSV or PDF and attach that instead."
        }

        if blocks.isEmpty, let text, !text.isEmpty {
            blocks.append(.text("Content of the attached file \(source.lastPathComponent):\n\(text.prefix(60_000))"))
        }
        let attachment = Attachment(id: id, fileName: source.lastPathComponent, contentType: type.identifier,
                                    byteCount: data.count, storedPath: destination.path, extractedText: text.map { String($0.prefix(200_000)) })
        return Prepared(attachment: attachment, blocks: blocks, icsEvents: ics, warning: warning)
    }

    nonisolated static func recognizeText(in data: Data) async -> String? {
        await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { @Sendable request, _ in
                let lines = (request.results as? [VNRecognizedTextObservation])?.compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines?.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US", "it-IT", "es-ES"]
            let handler = VNImageRequestHandler(data: data)
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }

    static func pngData(from data: Data) -> Data? {
        guard let image = NSImage(data: data), let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
