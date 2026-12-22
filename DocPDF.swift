import AppKit
import CoreText

// The helper handles only text, never URLs, attachments or file paths.
@main private struct DocumentPDF {
    struct Block: Decodable {
        let level: Int  // -1: table, 0: paragraph, 1...6: heading
        let rows: [[String]]
    }

    static func main() throws {
        let blocks = try JSONDecoder().decode([Block].self, from: FileHandle.standardInput.readDataToEndOfFile())
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let margin: CGFloat = 40
        var y = page.height - margin
        context.beginPDFPage(nil)
        for block in blocks {
            let table = block.level == -1
            let size: CGFloat = table ? 10 : block.level == 1 ? 19 : block.level > 1 ? 15 : 11
            let step = size * 1.55
            for (index, row) in block.rows.enumerated() {
                let header = table && index == 0
                let font = NSFont.systemFont(ofSize: size, weight: header || block.level > 0 ? .bold : .regular)
                let width = (page.width - margin * 2) / CGFloat(row.count)
                let cells = row.map { lines($0, font: font, width: width - 8) }
                let count = max(1, cells.map(\.count).max() ?? 0)
                var start = 0
                while start < count {
                    let remaining = count - start
                    let height = CGFloat(remaining) * step + 8
                    // Keep ordinary rows intact; oversized cells continue on the next page.
                    if y < margin + min(height, page.height - 2 * margin) {
                        context.endPDFPage()
                        context.beginPDFPage(nil)
                        y = page.height - margin
                    }
                    let end = min(count, start + Int((y - margin - 8) / step))
                    let used = CGFloat(end - start) * step + 8
                    for (column, cell) in cells.enumerated() {
                        let x = margin + CGFloat(column) * width
                        if table {
                            let rect = CGRect(x: x, y: y - used, width: width, height: used)
                            if header {
                                context.setFillColor(gray: 0.91, alpha: 1)
                                context.fill(rect)
                            }
                            context.setStrokeColor(gray: 0.6, alpha: 1)
                            context.stroke(rect, width: 0.5)
                        }
                        context.setFillColor(gray: 0.1, alpha: 1)
                        for line in start..<end where line < cell.count {
                            context.textPosition = CGPoint(x: x + 4, y: y - 5 - size - CGFloat(line - start) * step)
                            CTLineDraw(cell[line], context)
                        }
                    }
                    start = end
                    y -= used
                }
            }
            if table { y -= 8 }
        }
        context.endPDFPage()
        context.closePDF()
        try FileHandle.standardOutput.write(contentsOf: data as Data)
    }

    private static func lines(_ text: String, font: NSFont, width: CGFloat) -> [CTLine] {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var result: [CTLine] = []
        var start = 0
        while start < attributed.length {
            var length = CTTypesetterSuggestLineBreak(typesetter, start, width)
            if length == 0 { length = (text as NSString).rangeOfComposedCharacterSequence(at: start).length }
            result.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: length)))
            start += length
        }
        return result
    }
}
