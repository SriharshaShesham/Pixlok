import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

/// `Pixlok --selftest-print <empty scratch folder>`: builds picture and PDF fixtures there, lays them
/// out with `PrintPageView` into PDF files (no printer, no panel) and checks page counts, rotation,
/// actual-size scaling and the PDF page rotation handling by sampling the output.
@MainActor
enum PrintSelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ name: String, _ why: @autoclosure () -> String = "") {
        if ok {
            print("PASS  \(name)")
        } else {
            failures += 1
            print("FAIL  \(name)\(why().isEmpty ? "" : " — \(why())")")
        }
    }

    private static let letter = NSSize(width: 612, height: 792)

    static func run(root path: String) -> Int32 {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        guard existing.isEmpty else {
            print("FAIL  scratch folder must be empty: \(root.path)")
            return 1
        }

        // Fixtures: quadrant pictures (top-left red, top-right green, bottom-left blue, bottom-right yellow).
        let landscape = root.appendingPathComponent("landscape.png")
        writeQuadrants(to: landscape, width: 400, height: 200, dpi: nil)
        let hiDPI = root.appendingPathComponent("hidpi.png")
        writeQuadrants(to: hiDPI, width: 400, height: 200, dpi: 144)
        var folder: [URL] = [landscape, hiDPI]
        for i in 0..<3 {
            let u = root.appendingPathComponent("extra\(i).png")
            writeQuadrants(to: u, width: 200, height: 300, dpi: nil)
            folder.append(u)
        }
        guard let landscapeImage = loadCG(landscape), let hiDPIImage = loadCG(hiDPI) else {
            print("FAIL  fixtures could not be decoded")
            return 1
        }
        check(PrintPicture.dpi(of: hiDPI) == 144, "DPI metadata is read", "\(PrintPicture.dpi(of: hiDPI))")
        check(PrintPicture.dpi(of: landscape) == 72, "missing DPI defaults to 72")

        let picture = PrintPicture(bitmap: landscapeImage, title: "landscape.png", dpi: 72, url: landscape)
        let single = PrintContent.pictures(current: [.picture(picture)], folder: [])
        var options = PrintOptions()
        options.margin = 18

        // 1. Rotate-to-fit turns a landscape picture clockwise on portrait paper.
        var o = options
        o.rotateToFit = true
        var out = root.appendingPathComponent("rotate.pdf")
        var pages = PrintService.export(content: single, options: o, paper: letter, to: out)
        check(pages == 1, "single picture is one page", "\(pages)")
        if let page = rendered(out, page: 0) {
            check(isRed(color(page, x: 450, y: 200)), "rotate to fit: red quadrant moves to the top right", describe(page, x: 450, y: 200))
            check(isBlue(color(page, x: 160, y: 200)), "rotate to fit: blue quadrant moves to the top left", describe(page, x: 160, y: 200))
            check(isYellow(color(page, x: 160, y: 600)), "rotate to fit: yellow quadrant moves to the bottom left", describe(page, x: 160, y: 600))
        } else { check(false, "rotate.pdf renders") }

        // 2. Without rotate-to-fit the picture keeps its orientation and fits the width.
        o.rotateToFit = false
        out = root.appendingPathComponent("plain.pdf")
        _ = PrintService.export(content: single, options: o, paper: letter, to: out)
        if let page = rendered(out, page: 0) {
            check(isRed(color(page, x: 150, y: 300)), "no rotation: red stays top left", describe(page, x: 150, y: 300))
            check(isGreen(color(page, x: 450, y: 300)), "no rotation: green stays top right", describe(page, x: 450, y: 300))
            check(isWhite(color(page, x: 306, y: 100)), "no rotation: paper above the picture stays blank", describe(page, x: 306, y: 100))
        } else { check(false, "plain.pdf renders") }

        // 3. Viewer rotation (one quarter turn clockwise) on landscape paper.
        let turned = PrintPicture(bitmap: landscapeImage, title: "turned", dpi: 72, quarterTurns: 1)
        out = root.appendingPathComponent("turned.pdf")
        _ = PrintService.export(content: .pictures(current: [.picture(turned)], folder: []), options: o,
                                paper: NSSize(width: 792, height: 612), to: out)
        if let page = rendered(out, page: 0) {
            check(page.size.width > page.size.height, "landscape paper gives a landscape page")
            check(isRed(color(page, x: 480, y: 150)), "quarter turn: red at the top right", describe(page, x: 480, y: 150))
            check(isYellow(color(page, x: 312, y: 460)), "quarter turn: yellow at the bottom left", describe(page, x: 312, y: 460))
        } else { check(false, "turned.pdf renders") }

        // 4. Actual size uses pixels ÷ DPI.
        o.fit = .actualSize
        out = root.appendingPathComponent("actual72.pdf")
        _ = PrintService.export(content: single, options: o, paper: letter, to: out)
        if let page = rendered(out, page: 0) {
            // 400 × 200 pt centred: x 106…506, y 296…496.
            check(isRed(color(page, x: 120, y: 310)), "actual size (72 dpi): inside the picture", describe(page, x: 120, y: 310))
            check(isWhite(color(page, x: 90, y: 396)), "actual size (72 dpi): just outside is blank", describe(page, x: 90, y: 396))
        } else { check(false, "actual72.pdf renders") }
        let hiPicture = PrintPicture(bitmap: hiDPIImage, title: "hidpi.png", dpi: PrintPicture.dpi(of: hiDPI))
        out = root.appendingPathComponent("actual144.pdf")
        _ = PrintService.export(content: .pictures(current: [.picture(hiPicture)], folder: []), options: o, paper: letter, to: out)
        if let page = rendered(out, page: 0) {
            // 200 × 100 pt centred: x 206…406, y 346…446.
            check(isRed(color(page, x: 220, y: 360)), "actual size (144 dpi): inside the smaller picture", describe(page, x: 220, y: 360))
            check(isWhite(color(page, x: 150, y: 396)), "actual size (144 dpi): half the 72 dpi width", describe(page, x: 150, y: 396))
        } else { check(false, "actual144.pdf renders") }
        o.fit = .customScale
        o.scalePercent = 50
        out = root.appendingPathComponent("scale50.pdf")
        _ = PrintService.export(content: single, options: o, paper: letter, to: out)
        if let page = rendered(out, page: 0) {
            check(isRed(color(page, x: 220, y: 360)), "50 % scale: inside", describe(page, x: 220, y: 360))
            check(isWhite(color(page, x: 150, y: 396)), "50 % scale: outside", describe(page, x: 150, y: 396))
        } else { check(false, "scale50.pdf renders") }

        // 5. Fill crops instead of leaving blank paper.
        o = options
        o.fit = .fill
        o.rotateToFit = false
        out = root.appendingPathComponent("fill.pdf")
        _ = PrintService.export(content: single, options: o, paper: letter, to: out)
        if let page = rendered(out, page: 0) {
            check(!isWhite(color(page, x: 306, y: 100)), "fill: paper above the picture is covered", describe(page, x: 306, y: 100))
            check(isWhite(color(page, x: 306, y: 8)), "fill: margin stays blank", describe(page, x: 306, y: 8))
        } else { check(false, "fill.pdf renders") }

        // 6. Folder printing with lazy pictures, layouts and copies.
        let folderItems: [PrintItem] = folder.map { $0 == landscape ? .picture(picture) : .picture(PrintPicture(lazy: $0)) }
        let multi = PrintContent.pictures(current: [.picture(picture)], folder: folderItems)
        o = options
        o.scope = .folder
        o.layout = .fourUp
        o.printFileNames = true
        out = root.appendingPathComponent("fourup.pdf")
        pages = PrintService.export(content: multi, options: o, paper: letter, to: out)
        check(pages == 2, "5 pictures, 4 per page → 2 pages", "\(pages)")
        check(PDFDocument(url: out)?.pageCount == 2, "fourup.pdf has 2 pages", "\(PDFDocument(url: out)?.pageCount ?? -1)")
        if let page = rendered(out, page: 1) {
            check(!isWhite(color(page, x: 160, y: 200)), "page 2 holds the fifth picture", describe(page, x: 160, y: 200))
            check(isWhite(color(page, x: 450, y: 600)), "page 2's other cells are empty", describe(page, x: 450, y: 600))
        } else { check(false, "fourup.pdf page 2 renders") }
        o.layout = .nineUp
        pages = PrintService.export(content: multi, options: o, paper: letter, to: root.appendingPathComponent("nineup.pdf"))
        check(pages == 1, "5 pictures, 9 per page → 1 page", "\(pages)")
        o.layout = .contactSheet
        o.copiesPerPicture = 5
        pages = PrintService.export(content: multi, options: o, paper: letter, to: root.appendingPathComponent("contact.pdf"))
        check(pages == 2, "5 pictures × 5 copies on a 20-up contact sheet → 2 pages", "\(pages)")
        o.layout = .fullPage
        o.copiesPerPicture = 2
        pages = PrintService.export(content: multi, options: o, paper: letter, to: root.appendingPathComponent("copies.pdf"))
        check(pages == 10, "5 pictures × 2 copies, full page → 10 pages", "\(pages)")
        o.scope = .current
        pages = PrintService.export(content: multi, options: o, paper: letter, to: root.appendingPathComponent("current.pdf"))
        check(pages == 2, "scope 'this picture' ignores the folder", "\(pages)")
        o.layout = .twoUp
        o.copiesPerPicture = 1
        o.scope = .folder
        pages = PrintService.export(content: multi, options: o, paper: NSSize(width: 792, height: 612),
                                    to: root.appendingPathComponent("twoup-landscape.pdf"))
        check(pages == 3, "2 per page on landscape paper → 3 pages", "\(pages)")

        // 7. An unreadable picture leaves a placeholder instead of failing the job.
        let broken = root.appendingPathComponent("broken.png")
        try? Data([0, 1, 2, 3]).write(to: broken)
        let brokenContent = PrintContent.pictures(current: [.picture(PrintPicture(lazy: broken))], folder: [])
        pages = PrintService.export(content: brokenContent, options: options, paper: letter, to: root.appendingPathComponent("broken.pdf"))
        check(pages == 1 && PDFDocument(url: root.appendingPathComponent("broken.pdf"))?.pageCount == 1, "unreadable picture still prints a page")

        // 8. PDF pages: count, scaling and the page's own /Rotate.
        let source = root.appendingPathComponent("source.pdf")
        writePDF(to: source, pages: 3, size: CGSize(width: 595, height: 842))
        guard let doc = PDFDocument(url: source) else { print("FAIL  source.pdf unreadable"); return 1 }
        doc.page(at: 1)?.rotation = 90
        var p = options
        p.pdfRotateToFit = false
        out = root.appendingPathComponent("pdf-fit.pdf")
        pages = PrintService.export(content: .pdf(doc), options: p, paper: letter, to: out)
        check(pages == 3, "PDF prints one sheet per page", "\(pages)")
        if let page = rendered(out, page: 0) {
            // A4 fit on Letter with 18 pt margins: 535 × 756 centred, red top-left quadrant of the page.
            check(isRed(color(page, x: 200, y: 200)), "PDF page 1: red quadrant top left", describe(page, x: 200, y: 200))
            check(isWhite(color(page, x: 400, y: 200)), "PDF page 1: rest of the page blank", describe(page, x: 400, y: 200))
        } else { check(false, "pdf-fit.pdf page 1 renders") }
        if let page = rendered(out, page: 1) {
            // Rotated 90° clockwise: displayed 842 × 595; fit → 576 × 407 centred (y 192…599). Red → top right.
            check(isRed(color(page, x: 450, y: 290)), "PDF rotated page: red quadrant top right", describe(page, x: 450, y: 290))
            check(isWhite(color(page, x: 160, y: 290)), "PDF rotated page: top left blank", describe(page, x: 160, y: 290))
            check(isWhite(color(page, x: 306, y: 120)), "PDF rotated page: letterboxed above", describe(page, x: 306, y: 120))
        } else { check(false, "pdf-fit.pdf page 2 renders") }
        p.pdfRotateToFit = true
        out = root.appendingPathComponent("pdf-rotate.pdf")
        _ = PrintService.export(content: .pdf(doc), options: p, paper: letter, to: out)
        if let page = rendered(out, page: 1) {
            // Turned back to portrait by rotate-to-fit: red ends up bottom right.
            check(isRed(color(page, x: 450, y: 600)), "PDF rotate to fit: red quadrant bottom right", describe(page, x: 450, y: 600))
        } else { check(false, "pdf-rotate.pdf page 2 renders") }
        p.pdfScaling = .actualSize
        out = root.appendingPathComponent("pdf-actual.pdf")
        _ = PrintService.export(content: .pdf(doc), options: p, paper: letter, to: out)
        if let page = rendered(out, page: 0) {
            // 595 × 842 centred on 612 × 792: clipped top and bottom, 8.5 pt side margins.
            check(isRed(color(page, x: 100, y: 100)), "PDF actual size: red quadrant", describe(page, x: 100, y: 100))
            check(isWhite(color(page, x: 3, y: 396)), "PDF actual size: narrow side margin", describe(page, x: 3, y: 396))
        } else { check(false, "pdf-actual.pdf renders") }

        // 9. Annotations can be left out.
        if let first = doc.page(at: 0) {
            let note = PDFAnnotation(bounds: CGRect(x: 350, y: 100, width: 200, height: 200), forType: .square, withProperties: nil)
            note.color = .black
            note.interiorColor = .black
            first.addAnnotation(note)
            p = options
            p.pdfRotateToFit = false
            out = root.appendingPathComponent("pdf-annot.pdf")
            _ = PrintService.export(content: .pdf(doc), options: p, paper: letter, to: out)
            // Annotation at PDF (350…550, 100…300) → page bottom right.
            if let page = rendered(out, page: 0) {
                check(!isWhite(color(page, x: 430, y: 620)), "annotations print by default", describe(page, x: 430, y: 620))
            }
            p.pdfPrintsAnnotations = false
            out = root.appendingPathComponent("pdf-noannot.pdf")
            _ = PrintService.export(content: .pdf(doc), options: p, paper: letter, to: out)
            if let page = rendered(out, page: 0) {
                check(isWhite(color(page, x: 430, y: 620)), "annotations can be left out", describe(page, x: 430, y: 620))
            }
            check(doc.page(at: 0)?.displaysAnnotations == true, "annotation display is restored after printing")
        }

        // 10. Options round-trip through UserDefaults.
        let suite = SelfTest.makeSuiteName()
        if let defaults = UserDefaults(suiteName: suite) {
            var saved = PrintOptions()
            saved.layout = .nineUp
            saved.fit = .customScale
            saved.scalePercent = 33
            saved.copiesPerPicture = 500   // out of range → clamped on load
            saved.save(to: defaults)
            let loaded = PrintOptions.load(from: defaults)
            check(loaded.layout == .nineUp && loaded.fit == .customScale && loaded.scalePercent == 33, "options round-trip")
            check(loaded.copiesPerPicture == 99, "options are clamped on load", "\(loaded.copiesPerPicture)")
            SelfTest.removeSuite(suite)
        }

        // 9. Standard photo sizes: as many cells as fit the paper, both cell orientations tried.
        do {
            let letterPrintable = NSRect(x: 18, y: 18, width: 576, height: 756)   // Letter, 0.25 in margins
            let g46 = PrintCellGrid.make(layout: .in4x6, printable: letterPrintable, paperLandscape: false)
            check(g46.count == 2 && g46.cellSize == CGSize(width: 432, height: 288), "4 × 6 in: two cells across portrait Letter", "\(g46)")
            let g46l = PrintCellGrid.make(layout: .in4x6, printable: NSRect(x: 18, y: 18, width: 756, height: 576), paperLandscape: true)
            check(g46l.count == 2 && g46l.cellSize == CGSize(width: 288, height: 432), "4 × 6 in: two upright cells on landscape Letter", "\(g46l)")
            let wallet = PrintCellGrid.make(layout: .walletIn, printable: letterPrintable, paperLandscape: false)
            check(wallet.columns == 3 && wallet.rows == 3, "wallet: 3 × 3 on Letter", "\(wallet)")
            let g35 = PrintCellGrid.make(layout: .in3p5x5, printable: letterPrintable, paperLandscape: false)
            check(g35.count == 4, "3.5 × 5 in: four per Letter sheet", "\(g35)")
            let g810 = PrintCellGrid.make(layout: .in8x10, printable: letterPrintable, paperLandscape: false)
            check(g810.count == 1 && g810.cellSize == CGSize(width: 576, height: 720), "8 × 10 in: one upright cell", "\(g810)")
            let last = g810.rect(of: 0, in: letterPrintable)
            check(abs(last.midX - letterPrintable.midX) < 0.01 && abs(last.midY - letterPrintable.midY) < 0.01, "cells are centred on the sheet")
            let a4 = NSRect(x: 18, y: 18, width: 559, height: 806)
            let g1015 = PrintCellGrid.make(layout: .cm10x15, printable: a4, paperLandscape: false)
            check(g1015.count == 2, "10 × 15 cm: two per A4 sheet", "\(g1015)")
            let g913 = PrintCellGrid.make(layout: .cm9x13, printable: a4, paperLandscape: false)
            check(g913.count == 4, "9 × 13 cm: four per A4 sheet", "\(g913)")
            let a6 = NSRect(x: 10, y: 10, width: 278, height: 400)
            let tooBig = PrintCellGrid.make(layout: .in8x10, printable: a6, paperLandscape: false)
            check(tooBig.count == 1 && tooBig.cellSize.width <= a6.width + 0.01 && tooBig.cellSize.height <= a6.height + 0.01
                  && abs(tooBig.cellSize.width / tooBig.cellSize.height - 0.8) < 0.001, "oversized standard size shrinks to one cell", "\(tooBig)")
            let six = PrintCellGrid.make(layout: .sixUp, printable: letterPrintable, paperLandscape: false)
            check(six.columns == 2 && six.rows == 3, "6 per page is 2 × 3 portrait", "\(six)")
            let twelve = PrintCellGrid.make(layout: .twelveUp, printable: NSRect(x: 18, y: 18, width: 756, height: 576), paperLandscape: true)
            check(twelve.columns == 4 && twelve.rows == 3, "12 per page is 4 × 3 on landscape paper", "\(twelve)")

            // Through the whole pipeline: 4 × 6 with five copies → 3 pages; wallet × 9 → 1 page, × 10 → 2.
            var o = options
            o.layout = .in4x6
            o.copiesPerPicture = 5
            let out46 = root.appendingPathComponent("4x6.pdf")
            check(PrintService.export(content: single, options: o, paper: letter, to: out46) == 3, "4 × 6 in × 5 copies → 3 pages")
            // Wallets: 3 × 3 on a real Letter printer; the headless "no printer" imageable area is
            // shorter, so derive the expectation from the area the export actually gets.
            let probe = NSPrintInfo(dictionary: [:])
            PrintService.configure(probe)
            probe.paperSize = letter
            let perPage = PrintCellGrid.make(layout: .walletIn, printable: probe.imageablePageBounds, paperLandscape: false).count
            check(perPage >= 6, "wallet: at least 6 per Letter sheet", "\(perPage) in \(probe.imageablePageBounds)")
            o.layout = .walletIn
            o.copiesPerPicture = perPage
            check(PrintService.export(content: single, options: o, paper: letter, to: root.appendingPathComponent("wallet-full.pdf")) == 1,
                  "wallet × \(perPage) → 1 page")
            o.copiesPerPicture = perPage + 1
            check(PrintService.export(content: single, options: o, paper: letter, to: root.appendingPathComponent("wallet-over.pdf")) == 2,
                  "wallet × \(perPage + 1) → 2 pages")
            o.layout = .sixUp
            o.copiesPerPicture = 7
            check(PrintService.export(content: single, options: o, paper: letter, to: root.appendingPathComponent("six.pdf")) == 2, "6 per page × 7 copies → 2 pages")

            // Fill in a 4 × 6 cell: the picture covers the cell exactly, so its quadrants meet at the cell centre.
            o.layout = .in4x6
            o.copiesPerPicture = 1
            o.fit = .fill
            o.rotateToFit = true
            let fill46 = root.appendingPathComponent("4x6fill.pdf")
            _ = PrintService.export(content: single, options: o, paper: letter, to: fill46)
            if let page = rendered(fill46, page: 0) {
                // Standard sizes ignore the margin option: the cell block is centred in the paper's printable area.
                let whole = NSRect(origin: .zero, size: letter)
                let cell = PrintCellGrid.make(layout: .in4x6, printable: whole, paperLandscape: false).rect(of: 0, in: whole)
                let ix = Int(cell.minX) + 4, iy = Int(cell.minY) + 4
                check(isRed(color(page, x: ix, y: iy)), "4 × 6 in fill: top-left of the first cell is the red quadrant", describe(page, x: ix, y: iy))
                check(isWhite(color(page, x: ix - 8, y: iy - 8)), "4 × 6 in fill: paper outside the cell is blank", describe(page, x: ix - 8, y: iy - 8))
                let cx = Int(cell.midX) + 4, cy = Int(cell.midY) + 4
                check(isYellow(color(page, x: cx, y: cy)), "4 × 6 in fill: quadrants meet at the cell centre", describe(page, x: cx, y: cy))
            }

            // Chosen pictures: the page view prints what the provider hands it.
            let view = PrintPageView(content: single) { var c = options; c.scope = .chosen; return c }
            view.chosenProvider = { folder.map { .picture(PrintPicture(lazy: $0)) } }
            let info = NSPrintInfo(dictionary: [:])
            PrintService.configure(info)
            info.paperSize = letter
            view.fallbackPrintInfo = info
            check(view.numberOfPages == folder.count, "chosen pictures print one per page", "\(view.numberOfPages)")
            view.chosenProvider = { [] }
            check(view.numberOfPages == 1, "empty chosen set falls back to the current picture")
        }

        // 10. The print-panel pane arrives with a real frame and its controls do not pile up.
        let paneItems = folder.map { PrintItem.picture(PrintPicture(lazy: $0)) }
        checkAccessoryPane(PrintContent.pictures(current: [.picture(picture)], folder: paneItems),
                           name: "pictures", to: root.appendingPathComponent("pane-pictures.png"))
        checkAccessoryPane(.pdf(doc), name: "pdf", to: root.appendingPathComponent("pane-pdf.png"))

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
        return failures == 0 ? 0 : 1
    }

    /// Lays the accessory pane out at the size it asks for, checks that no two controls overlap and
    /// writes a PNG of it for eyeballing.
    private static func checkAccessoryPane(_ content: PrintContent, name: String, to url: URL) {
        let controller = PrintAccessoryController(content: content, options: PrintOptions())
        let view = controller.view
        check(view.frame.height >= 60 && view.frame.width >= 300, "\(name) pane has a usable frame", "\(view.frame.size)")
        check(controller.preferredContentSize == view.frame.size, "\(name) pane preferred size matches its frame")
        view.layoutSubtreeIfNeeded()
        var controls: [NSView] = []
        func collect(_ v: NSView) {
            if v is NSControl { controls.append(v) } else { v.subviews.forEach(collect) }
        }
        collect(view)
        var overlaps = 0
        for (i, a) in controls.enumerated() {
            let ra = a.convert(a.bounds, to: view)
            guard ra.width > 0, ra.height > 0, ra.minY >= -0.5, ra.maxY <= view.bounds.height + 0.5 else { overlaps += 1; continue }
            for b in controls[(i + 1)...] {
                let rb = b.convert(b.bounds, to: view)
                if ra.intersection(rb).width > 1 && ra.intersection(rb).height > 1 { overlaps += 1 }
            }
        }
        check(controls.count >= 5 && overlaps == 0, "\(name) pane controls do not overlap", "\(controls.count) controls, \(overlaps) overlaps/out of bounds")
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    // MARK: Fixtures

    private static func writeQuadrants(to url: URL, width: Int, height: Int, dpi: Double?) {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let w = CGFloat(width), h = CGFloat(height)
        // CGContext origin is bottom-left.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)); ctx.fill(CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)); ctx.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2))
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        var props: [CFString: Any] = [:]
        if let dpi { props[kCGImagePropertyDPIWidth] = dpi; props[kCGImagePropertyDPIHeight] = dpi }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    /// Pages with a red top-left quadrant.
    private static func writePDF(to url: URL, pages: Int, size: CGSize) {
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: size.height / 2, width: size.width / 2, height: size.height / 2))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private static func loadCG(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    // MARK: Sampling

    /// Renders page `index` of the exported PDF at 1 pt = 1 px.
    private static func rendered(_ url: URL, page index: Int) -> NSBitmapImageRep? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: index) else { return nil }
        let size = page.bounds(for: .mediaBox).size
        let image = page.thumbnail(of: size, for: .mediaBox)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep
    }

    /// Colour at (x, y) in points from the top-left of the page.
    private static func color(_ rep: NSBitmapImageRep, x: Int, y: Int) -> NSColor {
        let sx = Double(rep.pixelsWide) / rep.size.width
        let sy = Double(rep.pixelsHigh) / rep.size.height
        let px = min(rep.pixelsWide - 1, max(0, Int(Double(x) * sx)))
        let py = min(rep.pixelsHigh - 1, max(0, Int(Double(y) * sy)))
        return rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) ?? .clear
    }

    private static func describe(_ rep: NSBitmapImageRep, x: Int, y: Int) -> String {
        let c = color(rep, x: x, y: y)
        return String(format: "rgb(%.2f, %.2f, %.2f) at (%d, %d), page %.0f×%.0f", c.redComponent, c.greenComponent,
                      c.blueComponent, x, y, rep.size.width, rep.size.height)
    }

    private static func isRed(_ c: NSColor) -> Bool { c.redComponent > 0.8 && c.greenComponent < 0.3 && c.blueComponent < 0.3 }
    private static func isGreen(_ c: NSColor) -> Bool { c.redComponent < 0.3 && c.greenComponent > 0.8 && c.blueComponent < 0.3 }
    private static func isBlue(_ c: NSColor) -> Bool { c.redComponent < 0.3 && c.greenComponent < 0.3 && c.blueComponent > 0.8 }
    private static func isYellow(_ c: NSColor) -> Bool { c.redComponent > 0.8 && c.greenComponent > 0.8 && c.blueComponent < 0.3 }
    private static func isWhite(_ c: NSColor) -> Bool { c.redComponent > 0.95 && c.greenComponent > 0.95 && c.blueComponent > 0.95 }
}
