import Foundation

/// Which files a picture print job covers.
enum PrintScope: String, Codable, CaseIterable {
    case current, folder
    /// Pictures the user picked with "Choose pictures…" (not persisted: falls back to `current`).
    case chosen
}

/// How pictures are arranged on each sheet (Windows Photo Printing style): either a grid that
/// divides the sheet, or a standard photo size placed as many times as fits on the paper.
enum PrintLayout: String, Codable, CaseIterable {
    case fullPage, twoUp, fourUp, sixUp, nineUp, twelveUp, contactSheet
    case in8x10, in5x7, in4x6, in3p5x5, walletIn
    case cm20x25, cm13x18, cm10x15, cm9x13, walletCm

    var label: String {
        switch self {
        case .fullPage: return "Full page"
        case .twoUp: return "2 per page"
        case .fourUp: return "4 per page"
        case .sixUp: return "6 per page"
        case .nineUp: return "9 per page"
        case .twelveUp: return "12 per page"
        case .contactSheet: return "Contact sheet (20 per page)"
        case .in8x10: return "8 × 10 in"
        case .in5x7: return "5 × 7 in"
        case .in4x6: return "4 × 6 in"
        case .in3p5x5: return "3.5 × 5 in"
        case .walletIn: return "Wallet (2.5 × 3.5 in)"
        case .cm20x25: return "20 × 25 cm"
        case .cm13x18: return "13 × 18 cm"
        case .cm10x15: return "10 × 15 cm"
        case .cm9x13: return "9 × 13 cm"
        case .walletCm: return "Wallet (6 × 9 cm)"
        }
    }

    /// Print size in points (short side first) for the standard-size layouts; nil for grids.
    var cellSize: CGSize? {
        let cm = 72 / 2.54
        switch self {
        case .in8x10: return CGSize(width: 8 * 72, height: 10 * 72)
        case .in5x7: return CGSize(width: 5 * 72, height: 7 * 72)
        case .in4x6: return CGSize(width: 4 * 72, height: 6 * 72)
        case .in3p5x5: return CGSize(width: 3.5 * 72, height: 5 * 72)
        case .walletIn: return CGSize(width: 2.5 * 72, height: 3.5 * 72)
        case .cm20x25: return CGSize(width: 20 * cm, height: 25 * cm)
        case .cm13x18: return CGSize(width: 13 * cm, height: 18 * cm)
        case .cm10x15: return CGSize(width: 10 * cm, height: 15 * cm)
        case .cm9x13: return CGSize(width: 9 * cm, height: 13 * cm)
        case .walletCm: return CGSize(width: 6 * cm, height: 9 * cm)
        default: return nil
        }
    }

    var isFixedSize: Bool { cellSize != nil }

    /// Columns × rows for a portrait sheet (swapped on a landscape sheet). Grids only; a
    /// standard-size layout's grid depends on the paper (see `PrintCellGrid`).
    func grid(landscape: Bool) -> (columns: Int, rows: Int) {
        let g: (Int, Int)
        switch self {
        case .fullPage: g = (1, 1)
        case .twoUp: g = (1, 2)
        case .fourUp: g = (2, 2)
        case .sixUp: g = (2, 3)
        case .nineUp: g = (3, 3)
        case .twelveUp: g = (3, 4)
        case .contactSheet: g = (4, 5)
        default: g = (1, 1)
        }
        return landscape ? (g.1, g.0) : (g.0, g.1)
    }

    static let gridLayouts: [PrintLayout] = [.fullPage, .twoUp, .fourUp, .sixUp, .nineUp, .twelveUp, .contactSheet]
    static let inchSizes: [PrintLayout] = [.in8x10, .in5x7, .in4x6, .in3p5x5, .walletIn]
    static let metricSizes: [PrintLayout] = [.cm20x25, .cm13x18, .cm10x15, .cm9x13, .walletCm]

    /// Standard sizes for the user's measurement system.
    static func sizeLayouts(metric: Bool) -> [PrintLayout] { metric ? metricSizes : inchSizes }
}

/// How a picture is sized inside its frame.
enum PrintPictureFit: String, Codable, CaseIterable {
    /// Whole picture visible, as large as fits.
    case fit
    /// Picture fills the frame; what doesn't fit is cropped.
    case fill
    /// Printed at its own resolution (pixels ÷ DPI); clipped to the frame when larger.
    case actualSize
    /// `scalePercent` of actual size.
    case customScale

    var label: String {
        switch self {
        case .fit: return "Fit to frame"
        case .fill: return "Fill frame (crop edges)"
        case .actualSize: return "Actual size"
        case .customScale: return "Scale…"
        }
    }
}

/// How PDF pages are sized on the sheet.
enum PDFPrintScaling: String, Codable, CaseIterable {
    case fitToPage, actualSize, shrinkOnly

    var label: String {
        switch self {
        case .fitToPage: return "Fit to page"
        case .actualSize: return "Actual size"
        case .shrinkOnly: return "Shrink oversized pages only"
        }
    }
}

/// Everything the print accessory panel controls. Persisted between print jobs.
struct PrintOptions: Codable, Equatable {
    var scope: PrintScope = .current
    var layout: PrintLayout = .fullPage
    var fit: PrintPictureFit = .fit
    /// Percent of actual size, for `.customScale`.
    var scalePercent: Double = 100
    /// Turn a picture a quarter turn when its frame has the other orientation.
    var rotateToFit = true
    /// File name under each picture.
    var printFileNames = false
    /// Extra margin inside the printable area, in points.
    var margin: Double = 18
    /// Each picture is placed this many times.
    var copiesPerPicture = 1

    var pdfScaling: PDFPrintScaling = .fitToPage
    var pdfRotateToFit = true
    var pdfPrintsAnnotations = true

    static let defaultsKey = "printOptions"

    static func load(from defaults: UserDefaults) -> PrintOptions {
        guard let data = defaults.data(forKey: defaultsKey),
              let o = try? JSONDecoder().decode(PrintOptions.self, from: data) else { return PrintOptions() }
        return o.sanitized()
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    func sanitized() -> PrintOptions {
        var o = self
        o.scalePercent = min(max(o.scalePercent.isFinite ? o.scalePercent : 100, 1), 1000)
        o.margin = min(max(o.margin.isFinite ? o.margin : 0, 0), 200)
        o.copiesPerPicture = min(max(o.copiesPerPicture, 1), 99)
        return o
    }
}
