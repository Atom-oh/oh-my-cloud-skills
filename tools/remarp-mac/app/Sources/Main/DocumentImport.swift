import AppKit
import PDFKit

enum DocumentImport {
    static func supports(_ url: URL) -> Bool {
        ["pdf", "pptx"].contains(url.pathExtension.lowercased())
    }

    static func convert(_ url: URL) async throws -> Deck {
        let file: URL
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { if !url.isFileURL { try? FileManager.default.removeItem(at: temporary) } }
        if url.isFileURL {
            file = url
        } else {
            guard URLInspector.allowed(url),
                  let (data, response) = try await URLInspector.download(url, limit: 96 << 20),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let final = response.url, URLInspector.allowed(final) else {
                throw CoreError.failed("문서를 내려받지 못했습니다. 주소와 크기(최대 96 MB)를 확인하세요.")
            }
            try data.write(to: temporary, options: .withoutOverwriting)
            file = temporary
        }
        // "html": the document becomes a v1 page edited as HTML (kind "document-html"), not a
        // Markdown draft. The original file is only read; a downloaded copy is removed above.
        var args: [String: Any] = ["title": url.lastPathComponent, "format": "html"]
        if url.pathExtension.lowercased() == "pptx" {
            args["pptx"] = file.path
        } else {
            args["pages"] = try pdfPages(file)
        }
        return try Deck(await CoreBridge.call("rebuild", args))
    }

    /// Each page as the renderer takes it: one JPEG of the page as shown, its size in points as
    /// shown (the crop box, turned by the page's rotation) and its extracted lines. The lines are
    /// not drawn again; the core keeps them privately as the slide's `documentText`.
    static func pdfPages(_ file: URL) throws -> [[String: Any]] {
        guard let pdf = PDFDocument(url: file), !pdf.isLocked, pdf.allowsCopying,
              (1...500).contains(pdf.pageCount) else {
            throw CoreError.failed("복사 가능한 PDF(최대 500쪽)를 선택하세요.")
        }
        var remaining = 96 << 20
        return try (0..<pdf.pageCount).map { index in
            try autoreleasepool { () throws -> [String: Any] in
                guard let page = pdf.page(at: index) else { throw CoreError.failed("PDF 페이지를 읽을 수 없습니다.") }
                let lines = (page.string ?? "").components(separatedBy: .newlines)
                let size = shownSize(page)
                guard size.width > 0, size.height > 0 else { throw CoreError.failed("PDF 페이지 크기를 읽을 수 없습니다.") }
                // The long side gets 1280 pixels, so portrait pages are as sharp as landscape ones.
                let scale = 1280 / max(size.width, size.height)
                let thumbnail = page.thumbnail(of: NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded()),
                                               for: .cropBox)
                guard let tiff = thumbnail.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                      let image = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]),
                      image.count <= remaining else { throw CoreError.failed("PDF 페이지 이미지가 너무 큽니다.") }
                remaining -= image.count
                return ["lines": lines, "images": [image.base64EncodedString()],
                        "width": Double(size.width), "height": Double(size.height)]
            }
        }
    }

    /// The page's crop box size in points, width and height swapped for a quarter turn.
    static func shownSize(_ page: PDFPage) -> NSSize {
        let box = page.bounds(for: .cropBox).size
        let quarter = ((page.rotation % 360) + 360) % 360
        return quarter == 90 || quarter == 270 ? NSSize(width: box.height, height: box.width) : box
    }
}
