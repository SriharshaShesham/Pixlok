import AppKit
import PDFKit
import ImageIO

/// One picture in a print job. Either loaded (bitmap or vector) or lazy (decoded from `url` when
/// its page is drawn, so printing a whole folder never decodes everything at once).
final class PrintPicture {
    let title: String
    /// Size in pixels (vector: points) before `quarterTurns`.
    private(set) var pixelSize: CGSize
    /// Pixels per inch used for "Actual size".
    private(set) var dpi: CGFloat
    /// Viewer rotation to apply (clockwise quarter turns).
    let quarterTurns: Int
    private(set) var bitmap: CGImage?
    private(set) var vector: NSImage?
    let url: URL?
    let isLazy: Bool
    private var loadFailed = false

    /// Longest edge decoded for lazily loaded pictures (≈ 300 dpi on A3).
    static let lazyMaxPixel = 4096

    init(bitmap: CGImage, title: String, dpi: CGFloat, quarterTurns: Int = 0, url: URL? = nil) {
        self.bitmap = bitmap
        self.title = title
        self.pixelSize = CGSize(width: bitmap.width, height: bitmap.height)
        self.dpi = dpi > 0 ? dpi : 72
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.url = url
        self.isLazy = false
    }

    /// A vector image (SVG via NSImage): `size` is in points.
    init(vector: NSImage, title: String, quarterTurns: Int = 0, url: URL? = nil) {
        self.vector = vector
        self.title = title
        self.pixelSize = vector.size
        self.dpi = 72
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.url = url
        self.isLazy = false
    }

    /// Decoded on first draw.
    init(lazy url: URL) {
        self.url = url
        self.title = url.lastPathComponent
        self.pixelSize = .zero
        self.dpi = 72
        self.quarterTurns = 0
        self.isLazy = true
    }

    var isLoaded: Bool { bitmap != nil || vector != nil }

    /// Loads a lazy picture. Returns false when the file can't be decoded.
    @discardableResult
    func loadIfNeeded() -> Bool {
        if isLoaded { return true }
        guard isLazy, let url, !loadFailed else { return false }
        if FormatRegistry.format(for: url)?.category == .svg {
            if let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0, image.size.height > 0 {
                vector = image
                pixelSize = image.size
                return true
            }
            loadFailed = true
            return false
        }
        switch ImageDecoder.decode(url: url, full: false, maxPixel: Self.lazyMaxPixel) {
        case .success(let content):
            if let cg = content.cgImage {
                bitmap = cg
            } else if let animated = content.animatedImage,
                      let cg = animated.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                bitmap = cg
            } else {
                loadFailed = true
                return false
            }
            // The decoded copy may be downsampled; keep the file's real size and DPI for "Actual size".
            pixelSize = content.pixelSize
            dpi = Self.dpi(of: url)
            return true
        case .failure:
            loadFailed = true
            return false
        }
    }

    /// Frees a lazily decoded bitmap (it is re-read if its page is drawn again).
    func unloadIfLazy() {
        guard isLazy else { return }
        bitmap = nil
        vector = nil
    }

    /// Pixels per inch recorded in the file, 72 when absent.
    static func dpi(of url: URL) -> CGFloat {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return 72 }
        let w = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0
        let h = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 0
        let d = w > 0 ? w : h
        return d > 0 && d.isFinite ? CGFloat(d) : 72
    }
}

enum PrintItem {
    case picture(PrintPicture)
    case pdfPage(PDFPage)
}

/// What a print job contains. Pictures carry the "This picture / whole folder" alternative.
enum PrintContent {
    case pictures(current: [PrintItem], folder: [PrintItem])
    case pdf(PDFDocument)

    var isPDF: Bool { if case .pdf = self { return true } else { return false } }
    var folderCount: Int { if case .pictures(_, let folder) = self { return folder.count } else { return 0 } }
}

/// How one sheet is divided: a grid of equal cells, either dividing the printable area (grid
/// layouts) or of a standard photo size placed as many times as fits (standard-size layouts).
struct PrintCellGrid: Equatable {
    var columns: Int
    var rows: Int
    var cellSize: CGSize
    var gutter: CGFloat

    var count: Int { max(1, columns * rows) }

    /// Cells for `layout` inside `printable`. Standard sizes try both cell orientations and keep
    /// the one that fits more; on a tie the cells lie across a portrait sheet (Windows style). A
    /// size that doesn't fit at all is shrunk to a single cell.
    static func make(layout: PrintLayout, printable: NSRect, paperLandscape: Bool) -> PrintCellGrid {
        if let size = layout.cellSize {
            let swapped = CGSize(width: size.height, height: size.width)
            func fits(_ s: CGSize) -> (Int, Int) {
                (Int((printable.width / s.width + 0.001).rounded(.down)), Int((printable.height / s.height + 0.001).rounded(.down)))
            }
            let upright = fits(size), across = fits(swapped)
            let uprightCount = upright.0 * upright.1, acrossCount = across.0 * across.1
            if uprightCount == 0 && acrossCount == 0 {
                let s = paperLandscape ? swapped : size
                let k = min(printable.width / s.width, printable.height / s.height)
                return PrintCellGrid(columns: 1, rows: 1, cellSize: CGSize(width: s.width * k, height: s.height * k), gutter: 0)
            }
            let useUpright = uprightCount > acrossCount || (uprightCount == acrossCount && paperLandscape)
            let chosen = useUpright ? upright : across
            return PrintCellGrid(columns: chosen.0, rows: chosen.1, cellSize: useUpright ? size : swapped, gutter: 0)
        }
        let g = layout.grid(landscape: paperLandscape)
        let gutter: CGFloat = g.columns * g.rows > 1 ? 10 : 0
        let cell = CGSize(width: (printable.width - gutter * CGFloat(g.columns - 1)) / CGFloat(g.columns),
                          height: (printable.height - gutter * CGFloat(g.rows - 1)) / CGFloat(g.rows))
        return PrintCellGrid(columns: g.columns, rows: g.rows, cellSize: cell, gutter: gutter)
    }

    /// The rectangle of cell `index` (row-major), the block of cells centred in `printable`.
    func rect(of index: Int, in printable: NSRect) -> NSRect {
        let blockW = CGFloat(columns) * cellSize.width + CGFloat(columns - 1) * gutter
        let blockH = CGFloat(rows) * cellSize.height + CGFloat(rows - 1) * gutter
        let origin = NSPoint(x: printable.minX + (printable.width - blockW) / 2, y: printable.minY + (printable.height - blockH) / 2)
        let col = index % max(1, columns), row = index / max(1, columns)
        return NSRect(x: origin.x + CGFloat(col) * (cellSize.width + gutter), y: origin.y + CGFloat(row) * (cellSize.height + gutter),
                      width: cellSize.width, height: cellSize.height)
    }
}

/// The view NSPrintOperation prints: one sheet per page, laid out from `PrintOptions` at
/// pagination time, so the print panel's paper size / orientation and the accessory's choices are
/// all honoured and previewed live. Flipped: page n covers y ∈ [(n−1)·h, n·h).
final class PrintPageView: NSView {
    let content: PrintContent
    /// Read at pagination and draw time (the accessory changes it while the panel is open).
    var optionsProvider: () -> PrintOptions
    /// Pictures picked with "Choose pictures…" (scope `.chosen`), supplied by the accessory.
    var chosenProvider: () -> [PrintItem] = { [] }
    /// Print info used when no operation is running (self-tests / measurements).
    var fallbackPrintInfo: NSPrintInfo?

    private var paperSize = NSSize(width: 612, height: 792)
    private var slots: [PrintItem] = []
    private var cellsPerPage = 1
    private var pageCount = 1
    /// Lazily decoded pictures, oldest first, so a folder print holds only a few bitmaps.
    private var loadedLazy: [PrintPicture] = []
    private static let lazyKeep = 12

    init(content: PrintContent, options: @escaping () -> PrintOptions) {
        self.content = content
        self.optionsProvider = options
        super.init(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    // MARK: Pagination

    private var currentPrintInfo: NSPrintInfo? { NSPrintOperation.current?.printInfo ?? fallbackPrintInfo }

    private func items(for options: PrintOptions) -> [PrintItem] {
        switch content {
        case .pdf(let doc):
            return (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map { .pdfPage($0) }
        case .pictures(let current, let folder):
            switch options.scope {
            case .folder: return folder.isEmpty ? current : folder
            case .chosen: let chosen = chosenProvider(); return chosen.isEmpty ? current : chosen
            case .current: return current
            }
        }
    }

    private func cellGrid(options: PrintOptions) -> PrintCellGrid {
        if content.isPDF {
            let printable = printableRect(options: options)
            return PrintCellGrid(columns: 1, rows: 1, cellSize: printable.size, gutter: 0)
        }
        return PrintCellGrid.make(layout: options.layout, printable: printableRect(options: options),
                                  paperLandscape: paperSize.width > paperSize.height)
    }

    /// Recomputes paper size, slots and page count from the live print info and options.
    func paginate() {
        let options = optionsProvider().sanitized()
        paperSize = currentPrintInfo?.paperSize ?? NSSize(width: 612, height: 792)
        if paperSize.width <= 0 || paperSize.height <= 0 { paperSize = NSSize(width: 612, height: 792) }
        let base = items(for: options)
        if content.isPDF {
            cellsPerPage = 1
            slots = base
        } else {
            cellsPerPage = cellGrid(options: options).count
            slots = base.flatMap { item in Array(repeating: item, count: options.copiesPerPicture) }
        }
        pageCount = max(1, Int((Double(slots.count) / Double(cellsPerPage)).rounded(.up)))
        let size = NSSize(width: paperSize.width, height: paperSize.height * CGFloat(pageCount))
        if frame.size != size { setFrameSize(size) }
    }

    var numberOfPages: Int { paginate(); return pageCount }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        paginate()
        range.pointee = NSRange(location: 1, length: pageCount)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(page - 1) * paperSize.height, width: paperSize.width, height: paperSize.height)
    }

    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { .zero }

    // MARK: Drawing

    /// The printable area of a sheet in this view's (flipped) page coordinates, inset by the user's
    /// margin for grid layouts and PDFs.
    private func printableRect(options: PrintOptions) -> NSRect {
        var im = currentPrintInfo?.imageablePageBounds ?? NSRect(origin: .zero, size: paperSize)
        if im.isNull || im.isEmpty || im.width > paperSize.width + 1 || im.height > paperSize.height + 1 {
            im = NSRect(origin: .zero, size: paperSize)
        }
        let flipped = NSRect(x: im.minX, y: paperSize.height - im.maxY, width: im.width, height: im.height)
        // Standard photo sizes are centred in the whole printable area (so 3 × 3 wallets still fit
        // on Letter); the margin option insets grid layouts and PDF pages only.
        if !content.isPDF, options.layout.isFixedSize { return flipped }
        let m = CGFloat(options.margin)
        let inset = flipped.insetBy(dx: m, dy: m)
        return inset.width > 10 && inset.height > 10 ? inset : flipped
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let options = optionsProvider().sanitized()
        if slots.isEmpty || NSPrintOperation.current == nil { paginate() }
        let first = max(0, Int(floor(dirtyRect.minY / paperSize.height)))
        let last = min(pageCount - 1, Int(floor((dirtyRect.maxY - 0.01) / paperSize.height)))
        guard first <= last else { return }
        for page in first...last {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(page) * paperSize.height)
            ctx.clip(to: CGRect(origin: .zero, size: paperSize))
            drawPage(page, options: options, in: ctx)
            ctx.restoreGState()
        }
    }

    private func drawPage(_ page: Int, options: PrintOptions, in ctx: CGContext) {
        let printable = printableRect(options: options)
        let grid = cellGrid(options: options)
        for cell in 0..<cellsPerPage {
            let index = page * cellsPerPage + cell
            guard slots.indices.contains(index) else { break }
            let rect = grid.rect(of: cell, in: printable)
            switch slots[index] {
            case .picture(let picture): draw(picture, in: rect, options: options, ctx: ctx)
            case .pdfPage(let pdfPage): draw(pdfPage, in: rect, options: options, ctx: ctx)
            }
        }
    }

    // MARK: Pictures

    private func noteLoaded(_ picture: PrintPicture) {
        guard picture.isLazy else { return }
        if let i = loadedLazy.firstIndex(where: { $0 === picture }) { loadedLazy.remove(at: i) }
        loadedLazy.append(picture)
        while loadedLazy.count > Self.lazyKeep { loadedLazy.removeFirst().unloadIfLazy() }
    }

    private func draw(_ picture: PrintPicture, in cell: NSRect, options: PrintOptions, ctx: CGContext) {
        var frame = cell
        if options.printFileNames {
            let font = captionFont
            let captionHeight = font.pointSize * 1.7
            frame.size.height -= captionHeight
            let captionRect = NSRect(x: cell.minX, y: frame.maxY + font.pointSize * 0.35, width: cell.width, height: captionHeight)
            drawCaption(picture.title, in: captionRect, font: font)
        }
        guard picture.loadIfNeeded() else {
            drawPlaceholder(in: frame, text: "Couldn’t read “\(picture.title)”")
            return
        }
        noteLoaded(picture)
        let size = picture.pixelSize
        guard size.width > 0, size.height > 0, frame.width > 0, frame.height > 0 else { return }

        var turns = picture.quarterTurns
        var shown = turns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
        if options.rotateToFit, shown.width != shown.height, frame.width != frame.height,
           (shown.width > shown.height) != (frame.width > frame.height) {
            turns += 1
            shown = CGSize(width: shown.height, height: shown.width)
        }
        let pointsPerPixel: CGFloat = picture.vector != nil ? 1 : 72 / picture.dpi
        let scale: CGFloat
        switch options.fit {
        case .fit: scale = min(frame.width / shown.width, frame.height / shown.height)
        case .fill: scale = max(frame.width / shown.width, frame.height / shown.height)
        case .actualSize: scale = pointsPerPixel
        case .customScale: scale = pointsPerPixel * CGFloat(options.scalePercent) / 100
        }
        guard scale.isFinite, scale > 0 else { return }

        ctx.saveGState()
        ctx.clip(to: frame)
        ctx.translateBy(x: frame.midX, y: frame.midY)
        // Flipped coordinates: a positive angle turns clockwise on the page.
        ctx.rotate(by: CGFloat(turns) * .pi / 2)
        let drawn = CGRect(x: -size.width * scale / 2, y: -size.height * scale / 2,
                           width: size.width * scale, height: size.height * scale)
        ctx.interpolationQuality = .high
        if let bitmap = picture.bitmap {
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(bitmap, in: drawn)
        } else if let vector = picture.vector {
            vector.draw(in: drawn, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                        hints: [.interpolation: NSImageInterpolation.high])
        }
        ctx.restoreGState()
    }

    private var captionFont: NSFont {
        let size: CGFloat = cellsPerPage >= 12 ? 7 : cellsPerPage >= 4 ? 9 : 11
        return NSFont.systemFont(ofSize: size)
    }

    private func drawCaption(_ text: String, in rect: NSRect, font: NSFont) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: style]
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    private func drawPlaceholder(in rect: NSRect, text: String) {
        NSColor(white: 0.6, alpha: 1).setStroke()
        let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
        path.lineWidth = 1
        path.stroke()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.darkGray,
                                                    .paragraphStyle: style]
        let h: CGFloat = 14
        (text as NSString).draw(with: NSRect(x: rect.minX + 4, y: rect.midY - h / 2, width: rect.width - 8, height: h),
                                options: [.usesLineFragmentOrigin], attributes: attrs)
    }

    // MARK: PDF pages

    /// Size of a page as displayed (its box after the page's own rotation).
    static func displayedSize(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
    }

    private func draw(_ page: PDFPage, in cell: NSRect, options: PrintOptions, ctx: CGContext) {
        let frame = cell
        var shown = Self.displayedSize(of: page)
        guard shown.width > 0, shown.height > 0, frame.width > 0, frame.height > 0 else { return }
        var extraTurns = 0
        if options.pdfRotateToFit, shown.width != shown.height, frame.width != frame.height,
           (shown.width > shown.height) != (frame.width > frame.height) {
            extraTurns = 1
            shown = CGSize(width: shown.height, height: shown.width)
        }
        let fitScale = min(frame.width / shown.width, frame.height / shown.height)
        let scale: CGFloat
        switch options.pdfScaling {
        case .fitToPage: scale = fitScale
        case .actualSize: scale = 1
        case .shrinkOnly: scale = min(1, fitScale)
        }

        let displayedAnnotations = page.displaysAnnotations
        page.displaysAnnotations = options.pdfPrintsAnnotations
        defer { page.displaysAnnotations = displayedAnnotations }

        let box = page.bounds(for: .cropBox)
        ctx.saveGState()
        ctx.clip(to: frame)
        ctx.translateBy(x: frame.midX, y: frame.midY)
        ctx.rotate(by: CGFloat(extraTurns) * .pi / 2)
        ctx.scaleBy(x: scale, y: -scale)   // PDF space is y-up
        // PDFPage.draw(with:to:) applies the page's /Rotate and draws the rotated box at the origin.
        let rotated = Self.displayedSize(of: page)
        ctx.translateBy(x: -rotated.width / 2, y: -rotated.height / 2)
        if page.rotation % 360 == 0 { ctx.translateBy(x: -box.minX, y: -box.minY) }
        ctx.interpolationQuality = .high
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
    }
}
