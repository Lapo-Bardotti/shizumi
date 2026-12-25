import AppKit
import Foundation
import PDFKit
import ShizumiCore
import Vision

/// Reads the text of a receipt on this Mac with Vision. Nothing leaves the device (OCR local).
public enum ReceiptReader {
    public enum Failure: Error, Equatable { case unreadable }

    /// Lines top to bottom. A PDF is read from its first page.
    public static func lines(of url: URL) async throws -> [String] {
        guard let image = image(at: url) else { throw Failure.unreadable }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = [Locale.Language(identifier: "pt-BR"), Locale.Language(identifier: "en-US")]
        let observations = try await request.perform(on: image)
        return
            observations
            .sorted { $0.boundingBox.cgRect.midY > $1.boundingBox.cgRect.midY }
            .compactMap { $0.topCandidates(1).first?.string }
    }

    /// The suggestion for a payment form, or an empty one when nothing was recognised.
    public static func suggestion(for url: URL, currency: Currency) async -> ReceiptSuggestion {
        guard let lines = try? await lines(of: url) else { return ReceiptSuggestion() }
        return ReceiptText.suggest(lines, currency: currency)
    }

    static func image(at url: URL) -> CGImage? {
        if url.pathExtension.lowercased() == "pdf" {
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
            let bounds = page.bounds(for: .mediaBox)
            // Twice the page size: small print on a receipt needs the pixels.
            let picture = page.thumbnail(of: CGSize(width: bounds.width * 2, height: bounds.height * 2), for: .mediaBox)
            return picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
