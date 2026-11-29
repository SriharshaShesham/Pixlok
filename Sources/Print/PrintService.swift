import AppKit
import PDFKit

/// A content view that can hand over a bitmap of what it shows (SVG fallback, 3D view, video frame).
@MainActor
protocol PrintSnapshotSource: AnyObject {
    func snapshotForPrint() async -> CGImage?
}

/// Builds and runs print operations for `PrintContent` (pictures, snapshots, PDFs).
@MainActor
enum PrintService {
    /// Standard panel: printer, presets, copies, page range, paper size, orientation, preview, and
    /// the printer's own panes (layout, paper handling, colour, two-sided…). Scaling is left out
    /// because the Pixlok pane sizes pictures and pages itself.
    static let panelOptions: NSPrintPanel.Options = [
        .showsCopies, .showsPageRange, .showsPaperSize, .showsOrientation, .showsPreview, .showsPageSetupAccessory,
    ]

    /// Zero margins and 1:1 scale: `PrintPageView` lays each sheet out itself inside the printer's
    /// imageable area, so the panel's paper and orientation changes are honoured live.
    static func configure(_ info: NSPrintInfo) {
        info.topMargin = 0
        info.bottomMargin = 0
        info.leftMargin = 0
        info.rightMargin = 0
        info.scalingFactor = 1
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.horizontalPagination = .clip
        info.verticalPagination = .clip
    }

    /// A print operation with the standard panel plus the Pixlok options pane. `onFinish` receives
    /// the options as they were when the panel closed (saved for next time by the caller).
    static func makeOperation(content: PrintContent, options: PrintOptions, jobTitle: String,
                              printInfo: NSPrintInfo = NSPrintInfo.shared) -> (NSPrintOperation, PrintAccessoryController) {
        configure(printInfo)
        let accessory = PrintAccessoryController(content: content, options: options)
        let view = PrintPageView(content: content) { [weak accessory] in accessory?.options ?? options }
        view.chosenProvider = { [weak accessory] in accessory?.chosenItems ?? [] }
        view.fallbackPrintInfo = printInfo
        let op = NSPrintOperation(view: view, printInfo: printInfo)
        op.jobTitle = jobTitle
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        op.canSpawnSeparateThread = false
        op.printPanel.options = panelOptions
        op.printPanel.addAccessoryController(accessory)
        return (op, accessory)
    }

    /// Runs the panel as a sheet on `window`, then remembers the chosen options.
    static func run(content: PrintContent, jobTitle: String, in window: NSWindow?, defaults: UserDefaults = .standard) {
        let options = PrintOptions.load(from: defaults)
        let (op, accessory) = makeOperation(content: content, options: options, jobTitle: jobTitle)
        let saveOptions = { accessory.options.save(to: defaults) }
        if let window {
            op.runModal(for: window, delegate: PrintCompletion.shared, didRun: #selector(PrintCompletion.operation(_:didRun:contextInfo:)),
                        contextInfo: nil)
            PrintCompletion.shared.pending.append(saveOptions)
        } else {
            op.run()
            saveOptions()
        }
    }

    /// Headless: lays `content` out with `options` on `paper` and writes the result as a PDF
    /// (no panel). Used by the self-test. Returns the number of pages.
    static func export(content: PrintContent, options: PrintOptions, paper: NSSize, to url: URL) -> Int {
        let info = NSPrintInfo(dictionary: [:])
        configure(info)
        info.paperSize = paper
        info.orientation = paper.width > paper.height ? .landscape : .portrait
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let view = PrintPageView(content: content) { options }
        view.fallbackPrintInfo = info
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.canSpawnSeparateThread = false
        _ = op.run()
        return view.numberOfPages
    }
}

/// Completion target for `runModal(for:…)`: runs the pending "save options" closures.
@MainActor
final class PrintCompletion: NSObject {
    static let shared = PrintCompletion()
    var pending: [() -> Void] = []

    @objc func operation(_ op: NSPrintOperation, didRun success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        let work = pending
        pending.removeAll()
        work.forEach { $0() }
    }
}
