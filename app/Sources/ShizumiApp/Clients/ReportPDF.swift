import AppKit
import CoreText
import ShizumiCore
import ShizumiLocalization
import SwiftUI
import UniformTypeIdentifiers

/// A report as an A4 PDF with the client's brand in words at the top of every page.
/// Text only: no logo is drawn until an approved one exists. The content is the frozen document, so the
/// PDF says exactly what the portal shows for that version.
enum ReportPDF {
    static let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    static let margin: CGFloat = 56

    static func data(for report: ClientReport, brand: String) -> Data {
        let text = body(report.document)
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let frameRect = page.insetBy(dx: margin, dy: margin + 18)
        var start = 0
        var number = 1
        repeat {
            context.beginPDFPage(nil)
            header(context, brand: brand, number: number)
            let frame = CTFramesetterCreateFrame(
                framesetter, CFRange(location: start, length: 0), CGPath(rect: frameRect, transform: nil), nil)
            CTFrameDraw(frame, context)
            let visible = CTFrameGetVisibleStringRange(frame)
            context.endPDFPage()
            // A frame that takes nothing would loop for ever; it only happens with an empty text.
            guard visible.length > 0 else { break }
            start += visible.length
            number += 1
        } while start < text.length
        context.closePDF()
        return data as Data
    }

    private static func header(_ context: CGContext, brand: String, number: Int) {
        let line = NSAttributedString(
            string: L("{1} · página {2}", brand, number),
            attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.darkGray])
        context.textPosition = CGPoint(x: margin, y: page.height - margin + 6)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
    }

    static func body(_ document: ReportDocument) -> NSAttributedString {
        let text = NSMutableAttributedString()
        func add(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, after: CGFloat = 4) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = after
            text.append(
                NSAttributedString(
                    string: string + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.black,
                        .paragraphStyle: paragraph,
                    ]))
        }
        add(document.title, size: 18, weight: .semibold, after: 6)
        add(
            L(
                "De {1} a {2} · versão {3}", ReportDocument.heading(document.periodStart),
                ReportDocument.heading(document.periodEnd), document.version),
            size: 10, after: 2)
        add(
            L("Conteúdo publicado até {1}.", document.cutoffAt.formatted(date: .long, time: .shortened)), size: 10,
            after: 14)
        if document.days.isEmpty { add(L("Nada publicado no período."), size: 11) }
        for day in document.days {
            add(ReportDocument.heading(day.day), size: 13, weight: .semibold, after: 6)
            for project in day.projects {
                add(project.name, size: 11, weight: .medium, after: 3)
                for line in project.lines {
                    // A worded line already says what the description said.
                    let detail = line.wording == nil ? line.description : ""
                    var parts = ["• \(line.wording ?? line.title)"]
                    if let minutes = line.durationMinutes { parts.append(L("({1} min)", minutes)) }
                    add(parts.joined(separator: " "), size: 11, after: detail.isEmpty ? 4 : 1)
                    if !detail.isEmpty { add("  \(detail)", size: 10, after: 4) }
                }
            }
        }
        return text
    }
}

struct PDFFile: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf]
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
