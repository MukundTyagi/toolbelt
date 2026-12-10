import AppKit

/// Text-ish documents (Word, RTF, HTML, Markdown, plain text) → PDF, via
/// NSAttributedString and an off-screen print job.
enum DocEngine {
    static func attributedString(_ url: URL) throws -> NSAttributedString {
        let ext = url.pathExtension.lowercased()
        if ext == "md" || ext == "markdown" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let md = try AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            let ns = NSMutableAttributedString(md)
            ns.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: NSRange(location: 0, length: ns.length))
            return ns
        }
        if ext == "txt" || ext == "text" || ext == "json" || ext == "csv" {
            let text = try String(contentsOf: url)
            return NSAttributedString(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)])
        }
        return try NSAttributedString(url: url, options: [:], documentAttributes: nil)
    }

    static func text(_ url: URL) throws -> String {
        try attributedString(url).string
    }

    /// Must run on the main thread (uses an NSTextView).
    @MainActor
    static func makePDF(_ url: URL) throws -> URL {
        let content = try attributedString(url)
        let out = OutputNamer.url(for: url, suffix: "converted", ext: "pdf", preferPlainName: true)

        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)   // A4
        info.topMargin = 54; info.bottomMargin = 54; info.leftMargin = 54; info.rightMargin = 54
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.textStorage?.setAttributedString(content)
        view.isVerticallyResizable = true
        view.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        view.sizeToFit()

        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), FileManager.default.fileExists(atPath: out.path) else {
            throw ActionError.failed("Couldn't make a PDF from \(url.lastPathComponent).")
        }
        return out
    }
}
