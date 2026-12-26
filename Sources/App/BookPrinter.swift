import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// Core Text uses bottom-left PDF coordinates. Dimensions are millimetres except
/// paper caliper (micrometres per leaf) and the resulting page coordinates (pt).
final class BookPrinter {
    private let b: BookDraft
    private let mm: CGFloat = 72 / 25.4
    private let width, height, bleed, inner: CGFloat
    private let paper, ink, accent: CGColor
    private let base: CTFont
    private let size: CGFloat

    init(_ book: BookDraft) throws {
        b = book
        width = CGFloat(book.width) * mm; height = CGFloat(book.height) * mm
        bleed = CGFloat(book.bleed) * mm; inner = CGFloat(book.gutter) * mm
        size = book.direction == "여백" ? 11 : 10
        base = CTFontCreateWithName(book.font as CFString, size, nil)
        guard CTFontCopyPostScriptName(base) as String == book.font else { throw BookIssue("서체를 찾을 수 없습니다. PostScript 이름을 확인하세요.") }
        var character: UniChar = 0xD55C, glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(base, &character, &glyph, 1) else { throw BookIssue("한글을 지원하는 서체를 선택하세요.") }
        paper = CGColor(gray: 1, alpha: 1); ink = CGColor(gray: 0.1, alpha: 1)
        accent = book.color == "회색조" ? CGColor(gray: 0.25, alpha: 1) : CGColor(red: 0.06, green: 0.29, blue: 0.35, alpha: 1)
    }
    private func attributes(_ points: CGFloat, _ color: CGColor) -> [NSAttributedString.Key:Any] {
        [.font: CTFontCreateCopyWithAttributes(base, points, nil, nil), .foregroundColor: color]
    }
    private func label(_ text: String, in rect: CGRect, context: CGContext, points: CGFloat, color: CGColor) throws {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes(points, color)))
        let length = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let scale = min(1, rect.width / max(length, 1))
        guard scale * points >= 7 else { throw BookIssue("표지·머리말 문구가 너무 깁니다. 제목이나 저자명을 줄이세요.") }
        context.saveGState()
        context.translateBy(x: rect.midX - length * scale / 2, y: rect.midY - points * scale * 0.34)
        context.scaleBy(x: scale, y: scale); context.textMatrix = .identity; context.textPosition = .zero
        CTLineDraw(line, context); context.restoreGState()
    }
    private func page(_ ctx: CGContext, trim: CGRect) {
        var box = trim, full = trim.insetBy(dx: -bleed, dy: -bleed)
        let options: [CFString:Data] = [kCGPDFContextTrimBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size), kCGPDFContextBleedBox: Data(bytes: &full, count: MemoryLayout<CGRect>.size)]
        ctx.beginPDFPage(options as CFDictionary); ctx.textMatrix = .identity
    }
    private func verify(_ url: URL, pages: Int, trim: CGRect, media: CGRect) throws {
        guard let pdf = CGPDFDocument(url as CFURL), pdf.numberOfPages == pages else {
            throw BookIssue("PDF 저장 후 쪽수가 일치하지 않습니다.")
        }
        func matches(_ box: CGRect, _ expected: CGRect) -> Bool {
            abs(box.minX - expected.minX) < 0.05 && abs(box.minY - expected.minY) < 0.05 &&
            abs(box.width - expected.width) < 0.05 && abs(box.height - expected.height) < 0.05
        }
        for index in 1...pages {
            guard let page = pdf.page(at: index), matches(page.getBoxRect(.trimBox), trim),
                  matches(page.getBoxRect(.bleedBox), media), matches(page.getBoxRect(.mediaBox), media) else {
                throw BookIssue("\(url.lastPathComponent) \(index)쪽의 실제 판형과 도련이 조판 규격과 다릅니다.")
            }
        }
    }
    private func front(_ ctx: CGContext, rect: CGRect) throws {
        let dark = b.direction == "대비"
        ctx.setFillColor(dark ? accent : paper); ctx.fill(rect)
        ctx.setFillColor(dark ? paper : accent)
        ctx.fill(CGRect(x: rect.minX + rect.width * 0.12, y: rect.maxY - rect.height * 0.22, width: rect.width * 0.21, height: rect.height * 0.012))
        let safe = rect.insetBy(dx: rect.width * 0.12, dy: 0)
        try label(b.title, in: safe.offsetBy(dx: 0, dy: rect.height * 0.11), context: ctx, points: 36, color: dark ? paper : ink)
        try label(b.author, in: safe.offsetBy(dx: 0, dy: -rect.height * 0.29), context: ctx, points: 16, color: dark ? paper : accent)
    }
    func coverImage() throws -> Data {
        let pixels = 1800, rows = Int(CGFloat(pixels) * height / width)
        guard let ctx = CGContext(data: nil, width: pixels, height: rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw BookIssue("표지를 그릴 수 없습니다.") }
        ctx.scaleBy(x: CGFloat(pixels) / width, y: CGFloat(rows) / height)
        try front(ctx, rect: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else { throw BookIssue("표지 변환 실패") }
        return try Self.png(image)
    }
    static func png(_ image: CGImage) throws -> Data {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { throw BookIssue("그림을 변환할 수 없습니다.") }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw BookIssue("PNG 변환 실패") }
        return bytes as Data
    }
    func cover(_ pages: Int, at url: URL) throws -> Double {
        let spine = b.binding == "중철" ? 0 : Double(pages / 2 * b.paper) / 1000 + Double(b.glue)
        let trim = CGRect(x: bleed, y: bleed, width: width * 2 + spine * mm, height: height)
        var media = trim.insetBy(dx: -bleed, dy: -bleed)
        guard let ctx = CGContext(url as CFURL, mediaBox: &media, nil) else { throw BookIssue("표지 PDF 저장 실패") }
        page(ctx, trim: trim)
        ctx.setFillColor(b.direction == "대비" ? accent : paper); ctx.fill(media)
        try front(ctx, rect: CGRect(x: trim.maxX-width, y: bleed, width: width, height: height))
        try label(b.edition, in: CGRect(x: bleed + 12*mm, y: bleed + 16*mm, width: width - 24*mm, height: 18), context: ctx, points: 10, color: b.direction == "대비" ? paper : ink)
        if spine >= 6 {
            ctx.saveGState(); ctx.translateBy(x: trim.midX, y: trim.midY); ctx.rotate(by: -.pi / 2)
            try label(b.title, in: CGRect(x: -height * 0.4, y: -6, width: height * 0.8, height: 12), context: ctx, points: 10, color: b.direction == "대비" ? paper : ink)
            ctx.restoreGState()
        }
        ctx.endPDFPage(); ctx.closePDF()
        try verify(url, pages: 1, trim: trim, media: media)
        return spine
    }
    func interior(_ blocks: [BookBlock], at url: URL) throws -> Int {
        let trim = CGRect(x: bleed, y: bleed, width: width, height: height)
        var media = trim.insetBy(dx: -bleed, dy: -bleed)
        guard let ctx = CGContext(url as CFURL, mediaBox: &media, nil) else { throw BookIssue("내지 PDF 저장 실패") }
        let outer = 15 * mm, measure = width - inner - outer, bottom = bleed + 18 * mm
        var count = 0, x: CGFloat = 0, y: CGFloat = 0
        func begin(blank: Bool = false) throws {
            if count > 0 { ctx.endPDFPage() }
            page(ctx, trim: trim); count += 1
            x = bleed + (count.isMultiple(of: 2) ? outer : inner); y = trim.maxY - 22 * mm
            if !blank {
                try label(b.title, in: CGRect(x: x, y: trim.maxY-12*mm, width: measure, height: 10), context: ctx, points: 8, color: ink)
                try label(String(count), in: CGRect(x: x, y: bleed+8*mm, width: measure, height: 10), context: ctx, points: 9, color: ink)
            }
        }
        func paragraph(_ text: String, _ points: CGFloat, heading: Bool = false) throws {
            let leading = points * (b.direction == "여백" ? 1.8 : 1.55)
            for part in text.components(separatedBy: .newlines) {
                let value = NSAttributedString(string: part, attributes: attributes(points, heading ? accent : ink))
                let setter = CTTypesetterCreateWithAttributedString(value)
                var cursor = 0
                while cursor < value.length {
                    if y - leading < bottom { try begin() }
                    let n = CTTypesetterSuggestLineBreak(setter, cursor, Double(measure))
                    guard n > 0 else { throw BookIssue("줄을 나눌 수 없습니다. 판형과 본문을 확인하세요.") }
                    let line = CTTypesetterCreateLine(setter, CFRange(location: cursor, length: n))
                    ctx.textPosition = CGPoint(x: x, y: y - points); CTLineDraw(line, ctx)
                    y -= leading; cursor += n
                }
                y -= points * 0.55
            }
        }
        try begin(); try paragraph("목차", 22, heading: true)
        for item in blocks where ["chapter", "section"].contains(item.kind) {
            try paragraph(item.kind == "chapter" ? item.text : "    " + item.text, item.kind == "chapter" ? 13 : size)
        }
        var notes = false
        for item in blocks {
            switch item.kind {
            case "chapter":
                if b.recto && !count.isMultiple(of: 2) { try begin(blank: true) }
                try begin(); y -= 14 * mm; try paragraph(item.text, 21, heading: true)
            case "section":
                if y - bottom < 80 { try begin() }
                try paragraph(item.text, 15, heading: true)
            case "image":
                guard let data = b.refs.first(where: { $0.key == item.key })?.image,
                      let source = CGImageSourceCreateWithData(data as CFData, nil), var image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw BookIssue("그림을 읽지 못했습니다: " + item.key) }
                if b.color == "회색조" {
                    guard let gray = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw BookIssue("회색조 그림 변환 실패") }
                    gray.draw(image, in: CGRect(x: 0,y: 0,width: image.width,height: image.height))
                    guard let converted = gray.makeImage() else { throw BookIssue("회색조 그림 변환 실패") }; image = converted
                }
                let scale = min(measure / CGFloat(image.width), (height - 65*mm) / CGFloat(image.height))
                guard scale <= 72.0 / 300 else { throw BookIssue("\(item.key): 배치 크기에서 300 dpi 미만입니다. 더 큰 그림을 선택하세요.") }
                let w = CGFloat(image.width)*scale, h = CGFloat(image.height)*scale
                if y - h - 45 < bottom { try begin() }
                y -= h; ctx.draw(image, in: CGRect(x: x+(measure-w)/2, y: y, width: w, height: h)); y -= 6
                try paragraph(item.text, 9)
            case "note":
                if !notes { try begin(); try paragraph("주석과 출처", 18, heading: true); notes = true }
                try paragraph(item.text, 9)
            default: try paragraph(item.text, size)
            }
        }
        try begin(); try paragraph("판권", 18, heading: true)
        try paragraph([b.title, b.author, b.edition, b.rights, b.printID].joined(separator: "\n"), size)
        while !count.isMultiple(of: b.binding == "중철" ? 4 : 2) { try begin(blank: true) }
        ctx.endPDFPage(); ctx.closePDF()
        try verify(url, pages: count, trim: trim, media: media)
        return count
    }
}
