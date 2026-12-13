// RingReport: a small PDF writer (PDF 1.4): pages of text in the two standard Helvetica fonts, lines,
// rectangles and colours. Nothing else, so it runs the same on Linux and iOS and gives the same bytes
// for the same pages. The standard fonts are not embedded (every PDF reader has them); text is written
// in WinAnsiEncoding, so characters outside it are written as "?".

/// The two fonts the report uses.
public enum PDFFont: String, Sendable {
    case regular = "F1"
    case bold = "F2"

    var baseFont: String { self == .regular ? "Helvetica" : "Helvetica-Bold" }
}

/// An RGB colour, each part 0 to 1.
public struct PDFColor: Equatable, Sendable {
    public let r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public static func gray(_ v: Double) -> PDFColor { PDFColor(v, v, v) }
}

/// One page being drawn. Coordinates are PDF points with the origin at the TOP left (y grows down);
/// the page turns them into PDF's bottom-left coordinates.
public struct PDFPage: Sendable {
    public let width: Double
    public let height: Double
    var ops: [UInt8] = []

    public init(width: Double = 612, height: Double = 792) {   // US Letter
        self.width = width
        self.height = height
    }

    mutating func op(_ s: String) { ops += Array(s.utf8); ops.append(0x0A) }

    static func n(_ x: Double) -> String {
        let t = ReportFormat.number(x, decimals: 2)
        // "12.50" -> "12.5", "12.00" -> "12": shorter, same value.
        var s = Substring(t)
        if s.contains(".") {
            while s.hasSuffix("0") { s = s.dropLast() }
            if s.hasSuffix(".") { s = s.dropLast() }
        }
        return s == "-0" ? "0" : String(s)
    }

    /// Text with its baseline at `y` (from the top), starting at `x`.
    public mutating func text(_ s: String, x: Double, y: Double, font: PDFFont = .regular, size: Double,
                              color: PDFColor = .gray(0.13)) {
        op("\(Self.n(color.r)) \(Self.n(color.g)) \(Self.n(color.b)) rg")
        op("BT /\(font.rawValue) \(Self.n(size)) Tf \(Self.n(x)) \(Self.n(height - y)) Td")
        ops += [0x28] + PDFText.escaped(PDFText.winAnsi(s)) + Array(") Tj".utf8)
        ops.append(0x0A)
        op("ET")
    }

    /// Text ending at `right`.
    public mutating func textRight(_ s: String, right: Double, y: Double, font: PDFFont = .regular, size: Double,
                                   color: PDFColor = .gray(0.13)) {
        text(s, x: right - PDFText.width(s, font: font, size: size), y: y, font: font, size: size, color: color)
    }

    /// A filled rectangle whose top left corner is (x, y).
    public mutating func fill(x: Double, y: Double, width w: Double, height h: Double, color: PDFColor) {
        op("\(Self.n(color.r)) \(Self.n(color.g)) \(Self.n(color.b)) rg")
        op("\(Self.n(x)) \(Self.n(height - y - h)) \(Self.n(w)) \(Self.n(h)) re f")
    }

    /// A line through `points` (at least two), optionally dashed.
    public mutating func line(_ points: [(Double, Double)], width w: Double, color: PDFColor, dashed: Bool = false) {
        guard points.count >= 2 else { return }
        op("\(Self.n(color.r)) \(Self.n(color.g)) \(Self.n(color.b)) RG \(Self.n(w)) w 1 J 1 j")
        if dashed { op("[2 2] 0 d") }
        var path = "\(Self.n(points[0].0)) \(Self.n(height - points[0].1)) m"
        for p in points.dropFirst() { path += " \(Self.n(p.0)) \(Self.n(height - p.1)) l" }
        op(path + " S")
        if dashed { op("[] 0 d") }
    }

    /// A filled dot centred on (x, y).
    public mutating func dot(x: Double, y: Double, radius r: Double, color: PDFColor) {
        // A circle from four Bezier curves.
        let k = 0.5523 * r, cy = height - y
        op("\(Self.n(color.r)) \(Self.n(color.g)) \(Self.n(color.b)) rg")
        op("\(Self.n(x + r)) \(Self.n(cy)) m "
           + "\(Self.n(x + r)) \(Self.n(cy + k)) \(Self.n(x + k)) \(Self.n(cy + r)) \(Self.n(x)) \(Self.n(cy + r)) c "
           + "\(Self.n(x - k)) \(Self.n(cy + r)) \(Self.n(x - r)) \(Self.n(cy + k)) \(Self.n(x - r)) \(Self.n(cy)) c "
           + "\(Self.n(x - r)) \(Self.n(cy - k)) \(Self.n(x - k)) \(Self.n(cy - r)) \(Self.n(x)) \(Self.n(cy - r)) c "
           + "\(Self.n(x + k)) \(Self.n(cy - r)) \(Self.n(x + r)) \(Self.n(cy - k)) \(Self.n(x + r)) \(Self.n(cy)) c f")
    }
}

/// Text helpers: WinAnsi encoding, escaping and the widths of the two Helvetica fonts.
public enum PDFText {
    /// The text in WinAnsiEncoding: ASCII and Latin-1 as they are, a few typographic characters at
    /// their WinAnsi places, everything else (and control characters) as "?".
    public static func winAnsi(_ s: String) -> [UInt8] {
        s.unicodeScalars.map { u in
            switch u.value {
            case 0x20...0x7E, 0xA0...0xFF: return UInt8(u.value)
            case 0x2022: return 0x95   // bullet
            case 0x2013: return 0x96   // en dash
            case 0x2014: return 0x97   // em dash
            case 0x2018: return 0x91
            case 0x2019: return 0x92
            case 0x201C: return 0x93
            case 0x201D: return 0x94
            case 0x2026: return 0x85   // ellipsis
            case 0x20AC: return 0x80   // euro
            default: return 0x3F       // "?"
            }
        }
    }

    /// Bytes for inside a PDF string "( )": backslash, both parentheses escaped.
    public static func escaped(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        for b in bytes {
            if b == 0x5C || b == 0x28 || b == 0x29 { out.append(0x5C) }
            out.append(b)
        }
        return out
    }

    /// The width of `s` in points at `size`, from the fonts' standard metrics (1/1000 of the size).
    public static func width(_ s: String, font: PDFFont, size: Double) -> Double {
        let table = font == .regular ? regular : bold
        var units = 0
        for b in winAnsi(s) {
            if b >= 32 && b <= 126 { units += table[Int(b) - 32] } else {
                switch b {
                case 0xB0: units += 400          // degree
                case 0xB7: units += 278          // middle dot
                case 0x95: units += 350          // bullet
                case 0x96: units += 556          // en dash
                case 0x97: units += 1000         // em dash
                case 0x91, 0x92: units += font == .regular ? 222 : 278
                case 0x93, 0x94: units += font == .regular ? 333 : 500
                case 0x85: units += 1000
                default: units += 556
                }
            }
        }
        return Double(units) * size / 1000
    }

    /// `text` broken into lines no wider than `maxWidth` (at spaces; a single word wider than that
    /// stays on its own line). Explicit newlines start a new line.
    public static func wrap(_ text: String, font: PDFFont, size: Double, maxWidth: Double) -> [String] {
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var current = ""
            for word in paragraph.split(separator: " ") {
                let candidate = current.isEmpty ? String(word) : current + " " + word
                if width(candidate, font: font, size: size) <= maxWidth || current.isEmpty {
                    current = candidate
                } else {
                    lines.append(current)
                    current = String(word)
                }
            }
            lines.append(current)
        }
        return lines
    }

    // Helvetica and Helvetica-Bold advance widths for characters 32 to 126 (Adobe's standard metrics).
    static let regular: [Int] = [
        278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556,
        1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556,
        333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556,
        556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
    ]
    static let bold: [Int] = [
        278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611,
        975, 722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333, 278, 333, 584, 556,
        333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611,
        611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584,
    ]
}

/// The pages put together as one PDF file.
public enum PDFDocument {
    /// The file's bytes. `title` goes into the document information (shown by readers as its title).
    public static func bytes(pages: [PDFPage], title: String) -> [UInt8] {
        var out: [UInt8] = Array("%PDF-1.4\n%".utf8) + [0xE2, 0xE3, 0xCF, 0xD3, 0x0A]
        var offsets: [Int] = []
        func object(_ body: [UInt8]) {
            offsets.append(out.count)
            out += Array("\(offsets.count) 0 obj\n".utf8) + body + Array("\nendobj\n".utf8)
        }
        let firstPage = 6
        let kids = pages.indices.map { "\(firstPage + 2 * $0) 0 R" }.joined(separator: " ")
        object(Array("<< /Type /Catalog /Pages 2 0 R >>".utf8))
        object(Array("<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>".utf8))
        for font in [PDFFont.regular, .bold] {
            object(Array("<< /Type /Font /Subtype /Type1 /BaseFont /\(font.baseFont) /Encoding /WinAnsiEncoding >>".utf8))
        }
        object(Array("<< /Title (".utf8) + PDFText.escaped(PDFText.winAnsi(title))
               + Array(") /Producer (Roshi Ring) /Creator (Roshi Ring) >>".utf8))
        for (i, page) in pages.enumerated() {
            let content = firstPage + 2 * i + 1
            object(Array(("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(PDFPage.n(page.width)) \(PDFPage.n(page.height))] "
                          + "/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents \(content) 0 R >>").utf8))
            object(Array("<< /Length \(page.ops.count) >>\nstream\n".utf8) + page.ops + Array("endstream".utf8))
        }
        let xref = out.count
        out += Array("xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n".utf8)
        for o in offsets {
            let s = String(o)
            out += Array((String(repeating: "0", count: 10 - s.count) + s + " 00000 n \n").utf8)
        }
        out += Array("trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R /Info 5 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return out
    }
}
