import AppKit
import UniformTypeIdentifiers

/// The "Pixlok" pane in the print panel: picture layout / sizing options, or PDF page options.
/// Changes bump `revision`, which the panel observes to redraw its preview (and re-paginate).
final class PrintAccessoryController: NSViewController, NSPrintPanelAccessorizing {
    private(set) var options: PrintOptions
    private let content: PrintContent
    /// Pictures picked with "Choose pictures…", printed when `options.scope == .chosen`.
    private(set) var chosenItems: [PrintItem] = []
    /// Layouts in the Layout pop-up, in menu order (grids, then standard sizes for the locale).
    private var menuLayouts: [PrintLayout] = []
    /// Observed by NSPrintPanel through `keyPathsForValuesAffectingPreview()`.
    @objc dynamic var revision = 0

    private var scopePopup: NSPopUpButton?
    private var layoutPopup: NSPopUpButton?
    private var fitPopup: NSPopUpButton?
    private var scaleField: NSTextField?
    private var scaleStepper: NSStepper?
    private var copiesField: NSTextField?
    private var copiesStepper: NSStepper?
    private var marginField: NSTextField?
    private var marginStepper: NSStepper?
    private var rotateCheck: NSButton?
    private var namesCheck: NSButton?
    private var pdfScalingPopup: NSPopUpButton?
    private var pdfRotateCheck: NSButton?
    private var pdfAnnotationsCheck: NSButton?

    /// Points per unit shown in the margin field (centimetres or inches by locale).
    private let marginUnit: (name: String, points: Double) = {
        let metric = Locale.current.measurementSystem == .metric
        return metric ? ("cm", 72 / 2.54) : ("in", 72)
    }()

    init(content: PrintContent, options: PrintOptions) {
        self.content = content
        var o = options.sanitized()
        // "Chosen" never survives a job; "folder" needs a folder with more than one picture.
        if o.scope == .chosen || (o.scope == .folder && content.folderCount <= 1) { o.scope = .current }
        self.options = o
        super.init(nibName: nil, bundle: nil)
        title = "Pixlok"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: NSPrintPanelAccessorizing

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        func item(_ name: String, _ value: String) -> [NSPrintPanel.AccessorySummaryKey: String] {
            [.itemName: name, .itemDescription: value]
        }
        var items: [[NSPrintPanel.AccessorySummaryKey: String]] = []
        if content.isPDF {
            items.append(item("Page scaling", options.pdfScaling.label))
            items.append(item("Rotate pages to fit", options.pdfRotateToFit ? "On" : "Off"))
            items.append(item("Annotations", options.pdfPrintsAnnotations ? "Printed" : "Not printed"))
        } else {
            items.append(item("Print", scopeDescription))
            items.append(item("Layout", options.layout.label))
            let fit = options.fit == .customScale ? "\(Int(options.scalePercent.rounded()))% of actual size" : options.fit.label
            items.append(item("Picture", fit))
            items.append(item("Rotate to fit frame", options.rotateToFit ? "On" : "Off"))
            items.append(item("File names", options.printFileNames ? "Printed" : "Not printed"))
            if options.copiesPerPicture > 1 { items.append(item("Copies of each picture", "\(options.copiesPerPicture)")) }
        }
        items.append(item("Margins", marginText(options.margin) + " " + marginUnit.name))
        return items
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> { ["revision"] }

    // MARK: View

    override func loadView() {
        let grid = NSGridView(numberOfColumns: 2, rows: 0)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false

        if content.isPDF {
            let scaling = popup(PDFPrintScaling.allCases.map(\.label), selected: PDFPrintScaling.allCases.firstIndex(of: options.pdfScaling) ?? 0,
                                action: #selector(pdfScalingChanged))
            pdfScalingPopup = scaling
            grid.addRow(with: [label("Pages:"), scaling])
            let rotate = check("Rotate pages to fit the paper", on: options.pdfRotateToFit, action: #selector(pdfRotateChanged))
            pdfRotateCheck = rotate
            grid.addRow(with: [label(""), rotate])
            let annots = check("Print annotations and form fields", on: options.pdfPrintsAnnotations,
                               action: #selector(pdfAnnotationsChanged))
            pdfAnnotationsCheck = annots
            grid.addRow(with: [label(""), annots])
        } else {
            let scope = NSPopUpButton(frame: .zero, pullsDown: false)
            scope.target = self
            scope.action = #selector(scopeChanged)
            scopePopup = scope
            rebuildScopePopup()
            grid.addRow(with: [label("Print:"), scope])

            let layout = NSPopUpButton(frame: .zero, pullsDown: false)
            layout.target = self
            layout.action = #selector(layoutChanged)
            layoutPopup = layout
            rebuildLayoutPopup()
            grid.addRow(with: [label("Layout:"), layout])

            let fit = popup(PrintPictureFit.allCases.map(\.label), selected: PrintPictureFit.allCases.firstIndex(of: options.fit) ?? 0,
                            action: #selector(fitChanged))
            fitPopup = fit
            let scale = numberField(value: options.scalePercent, width: 56, action: #selector(scaleFieldChanged))
            scaleField = scale
            let scaleStep = stepper(min: 1, max: 1000, step: 5, value: options.scalePercent, action: #selector(scaleStepperChanged))
            scaleStepper = scaleStep
            let scaleRow = NSStackView(views: [fit, scale, scaleStep, label("%")])
            scaleRow.orientation = .horizontal
            scaleRow.spacing = 4
            grid.addRow(with: [label("Picture:"), scaleRow])

            let copies = numberField(value: Double(options.copiesPerPicture), width: 40, action: #selector(copiesFieldChanged))
            copiesField = copies
            let copiesStep = stepper(min: 1, max: 99, step: 1, value: Double(options.copiesPerPicture), action: #selector(copiesStepperChanged))
            copiesStepper = copiesStep
            let copiesRow = NSStackView(views: [copies, copiesStep])
            copiesRow.orientation = .horizontal
            copiesRow.spacing = 4
            grid.addRow(with: [label("Copies of each picture:"), copiesRow])

            let rotate = check("Rotate to fit the frame", on: options.rotateToFit, action: #selector(rotateChanged))
            rotateCheck = rotate
            grid.addRow(with: [label(""), rotate])
            let names = check("Print file names", on: options.printFileNames, action: #selector(namesChanged))
            namesCheck = names
            grid.addRow(with: [label(""), names])
        }

        let margin = NSTextField(string: marginText(options.margin))
        margin.alignment = .right
        margin.target = self
        margin.action = #selector(marginFieldChanged)
        margin.widthAnchor.constraint(equalToConstant: 56).isActive = true
        marginField = margin
        let marginStep = stepper(min: 0, max: 200, step: marginUnit.points * (marginUnit.name == "cm" ? 0.25 : 0.125),
                                 value: options.margin, action: #selector(marginStepperChanged))
        marginStepper = marginStep
        let marginRow = NSStackView(views: [margin, marginStep, label(marginUnit.name)])
        marginRow.orientation = .horizontal
        marginRow.spacing = 4
        grid.addRow(with: [label("Margins:"), marginRow])

        // The print panel sizes the pane from the view's frame (and preferredContentSize), not from
        // Auto Layout, so the container must arrive with a real size or the grid gets squeezed flat
        // and its controls pile up on one row. The bottom edge stays flexible in case the panel
        // hands us a taller area than we asked for.
        let container = NSView()
        container.addSubview(grid)
        let bottom = grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            bottom,
            grid.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -12),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 12),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -12),
            grid.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        ])
        var size = container.fittingSize
        size.width = max(size.width, 420)
        size.height = max(size.height, grid.fittingSize.height + 24)
        container.frame = NSRect(origin: .zero, size: size)
        container.autoresizingMask = [.width]
        preferredContentSize = size
        view = container
        updateEnabledState()
    }

    private var scopeDescription: String {
        switch options.scope {
        case .current: return "This picture"
        case .folder: return "All \(content.folderCount) pictures in folder"
        case .chosen: return chosenItems.count == 1 ? "1 chosen picture" : "\(chosenItems.count) chosen pictures"
        }
    }

    private enum ScopeTag: Int { case current = 0, folder, chosen, choose }

    /// "This picture / All N pictures in folder / N chosen pictures / Choose pictures…".
    private func rebuildScopePopup() {
        guard let popup = scopePopup else { return }
        popup.removeAllItems()
        func add(_ title: String, _ tag: ScopeTag) {
            popup.addItem(withTitle: title)
            popup.lastItem?.tag = tag.rawValue
        }
        add("This picture", .current)
        if content.folderCount > 1 { add("All \(content.folderCount) pictures in folder", .folder) }
        if !chosenItems.isEmpty { add(scopeDescription == "This picture" ? "\(chosenItems.count) chosen pictures" : chosenScopeTitle, .chosen) }
        popup.menu?.addItem(.separator())
        add("Choose pictures…", .choose)
        let selected: ScopeTag = options.scope == .folder ? .folder : options.scope == .chosen ? .chosen : .current
        popup.selectItem(withTag: selected.rawValue)
    }

    private var chosenScopeTitle: String {
        chosenItems.count == 1 ? "1 chosen picture" : "\(chosenItems.count) chosen pictures"
    }

    /// Grids, a separator, then the standard photo sizes for the user's measurement system (plus
    /// the saved layout if it belongs to the other system).
    private func rebuildLayoutPopup() {
        guard let popup = layoutPopup else { return }
        let metric = Locale.current.measurementSystem == .metric
        var sizes = PrintLayout.sizeLayouts(metric: metric)
        if options.layout.isFixedSize, !sizes.contains(options.layout) { sizes.append(options.layout) }
        menuLayouts = PrintLayout.gridLayouts + sizes
        popup.removeAllItems()
        for (i, layout) in menuLayouts.enumerated() {
            if i == PrintLayout.gridLayouts.count { popup.menu?.addItem(.separator()) }
            popup.addItem(withTitle: layout.label)
            popup.lastItem?.tag = i
        }
        popup.selectItem(withTag: menuLayouts.firstIndex(of: options.layout) ?? 0)
    }

    /// Lets the user pick any pictures for this job (a sheet on the print panel when possible).
    private func choosePictures() {
        let panel = NSOpenPanel()
        panel.title = "Choose Pictures to Print"
        panel.prompt = "Add to Print"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = FormatRegistry.all
            .filter { $0.category == .raster || $0.category == .svg }
            .flatMap(\.utTypes)
            .compactMap { UTType($0) }
        if case .pictures(let current, _) = content, case .picture(let picture)? = current.first, let url = picture.url {
            panel.directoryURL = url.deletingLastPathComponent()
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if response == .OK, !panel.urls.isEmpty {
                self.chosenItems = panel.urls.map { self.item(for: $0) }
                self.options.scope = .chosen
            }
            self.rebuildScopePopup()
            self.changed()
        }
        if let window = view.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    /// The already-loaded current picture when the user picks the file on screen (keeps its edits
    /// and rotation), else a lazily decoded one.
    private func item(for url: URL) -> PrintItem {
        if case .pictures(let current, let folder) = content {
            for case .picture(let picture) in current + folder where picture.url == url && picture.isLoaded { return .picture(picture) }
        }
        return .picture(PrintPicture(lazy: url))
    }

    private func updateEnabledState() {
        let custom = options.fit == .customScale
        scaleField?.isEnabled = custom
        scaleStepper?.isEnabled = custom
    }

    private func changed() {
        options = options.sanitized()
        updateEnabledState()
        revision += 1
    }

    // MARK: Actions

    @objc private func scopeChanged(_ sender: NSPopUpButton) {
        switch ScopeTag(rawValue: sender.selectedTag()) {
        case .folder?: options.scope = .folder
        case .chosen?: options.scope = .chosen
        case .choose?:
            rebuildScopePopup()   // keep the previous choice selected while the picker is up
            choosePictures()
            return
        default: options.scope = .current
        }
        changed()
    }
    @objc private func layoutChanged(_ sender: NSPopUpButton) {
        let tag = sender.selectedTag()
        guard menuLayouts.indices.contains(tag) else { return }
        options.layout = menuLayouts[tag]
        changed()
    }
    @objc private func fitChanged(_ sender: NSPopUpButton) {
        options.fit = PrintPictureFit.allCases[max(0, sender.indexOfSelectedItem)]
        changed()
    }
    @objc private func scaleFieldChanged(_ sender: NSTextField) {
        options.scalePercent = sender.doubleValue
        options = options.sanitized()
        sender.doubleValue = options.scalePercent
        scaleStepper?.doubleValue = options.scalePercent
        changed()
    }
    @objc private func scaleStepperChanged(_ sender: NSStepper) {
        options.scalePercent = sender.doubleValue
        scaleField?.doubleValue = options.scalePercent
        changed()
    }
    @objc private func copiesFieldChanged(_ sender: NSTextField) {
        options.copiesPerPicture = sender.integerValue
        options = options.sanitized()
        sender.integerValue = options.copiesPerPicture
        copiesStepper?.integerValue = options.copiesPerPicture
        changed()
    }
    @objc private func copiesStepperChanged(_ sender: NSStepper) {
        options.copiesPerPicture = sender.integerValue
        copiesField?.integerValue = options.copiesPerPicture
        changed()
    }
    @objc private func marginFieldChanged(_ sender: NSTextField) {
        let value = Double(sender.stringValue.replacingOccurrences(of: ",", with: ".")) ?? options.margin / marginUnit.points
        options.margin = value * marginUnit.points
        options = options.sanitized()
        sender.stringValue = marginText(options.margin)
        marginStepper?.doubleValue = options.margin
        changed()
    }
    @objc private func marginStepperChanged(_ sender: NSStepper) {
        options.margin = sender.doubleValue
        marginField?.stringValue = marginText(options.margin)
        changed()
    }
    @objc private func rotateChanged(_ sender: NSButton) { options.rotateToFit = sender.state == .on; changed() }
    @objc private func namesChanged(_ sender: NSButton) { options.printFileNames = sender.state == .on; changed() }
    @objc private func pdfScalingChanged(_ sender: NSPopUpButton) {
        options.pdfScaling = PDFPrintScaling.allCases[max(0, sender.indexOfSelectedItem)]
        changed()
    }
    @objc private func pdfRotateChanged(_ sender: NSButton) { options.pdfRotateToFit = sender.state == .on; changed() }
    @objc private func pdfAnnotationsChanged(_ sender: NSButton) { options.pdfPrintsAnnotations = sender.state == .on; changed() }

    // MARK: Controls

    private func marginText(_ points: Double) -> String {
        let value = points / marginUnit.points
        return String(format: value == value.rounded() ? "%.0f" : "%.2f", value)
    }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: NSFont.systemFontSize)
        return l
    }

    private func popup(_ titles: [String], selected: Int, action: Selector) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: titles)
        p.selectItem(at: selected)
        p.target = self
        p.action = action
        return p
    }

    private func check(_ title: String, on: Bool, action: Selector) -> NSButton {
        let b = NSButton(checkboxWithTitle: title, target: self, action: action)
        b.state = on ? .on : .off
        return b
    }

    private func numberField(value: Double, width: CGFloat, action: Selector) -> NSTextField {
        let f = NSTextField(string: String(Int(value.rounded())))
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.minimum = 0
        formatter.maximum = 10000
        f.formatter = formatter
        f.alignment = .right
        f.target = self
        f.action = action
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        return f
    }

    private func stepper(min: Double, max: Double, step: Double, value: Double, action: Selector) -> NSStepper {
        let s = NSStepper()
        s.minValue = min
        s.maxValue = max
        s.increment = step
        s.doubleValue = value
        s.valueWraps = false
        s.target = self
        s.action = action
        return s
    }
}
