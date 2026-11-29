import AppKit
import SwiftUI
import Combine

/// One viewer window: owns its FolderBrowser (replaced when a file from another
/// folder is opened here), ViewerState, keyboard handling and slideshow.
@MainActor
final class ViewerWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, ViewerCommandHandler,
    EditCommandHandler {
    static let autosaveName = "PixlokWindow"

    let settings: AppSettings
    let model = ViewerWindowModel()
    let state = ViewerState()
    let chrome = ViewerChrome()
    /// Called when the window closes so the app delegate can release this controller.
    var onClose: ((ViewerWindowController) -> Void)?
    /// Routed from the top bar's open button and the empty state's "Open…".
    var onRequestOpenAction: ((ViewerWindowController, ViewerOpenAction) -> Void)?
    var onRequestSettings: (() -> Void)?

    private var keyMonitor: Any?
    private var layoutRectObservation: NSKeyValueObservation?
    /// Undo for text fields when no PDF edit is active.
    private let windowUndoManager = UndoManager()
    private var browserSubscriptions = Set<AnyCancellable>()
    private var slideshow: SlideshowController?
    private var lastShownURL: URL?
    /// Key code of the held key showing the "Before" image (the backslash compare hold), nil when not held.
    private var compareKeyCode: UInt16?

    var browser: FolderBrowser? { model.browser }
    var editHost: EditHost { model.editHost }
    /// The edit session, when this window is in edit mode.
    var editSession: EditSession? { model.editHost.session }
    /// The PDF edit session, when this window is editing a PDF.
    var pdfSession: PDFEditSession? { model.editHost.pdfSession }
    /// Either kind of edit has unsaved changes / is being written.
    var hasUnsavedEdits: Bool { editSession?.isDirty == true || pdfSession?.isDirty == true }
    var isSavingEdits: Bool { editSession?.isSaving == true || pdfSession?.isSaving == true }
    var editedFileName: String? { (editSession?.url ?? pdfSession?.url)?.lastPathComponent }
    var currentURL: URL? { model.browser?.current }

    init(settings: AppSettings) {
        self.settings = settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = ViewerPalette.nsBackground
        window.contentMinSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        // Native window tabs (File ▸ New Tab, Window ▸ Merge All Windows).
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "PixlokViewer"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.title = "Pixlok"
        super.init(window: window)
        window.delegate = self

        let root = ViewerRootView(model: model, state: state, settings: settings, chrome: chrome, handler: self)
        let hosting = NSHostingView(rootView: root)
        // The content runs under the title bar (our top bar holds the traffic lights); when a tab
        // bar is shown, ViewerRootView pads by `chrome.tabBarInset` instead of the safe area.
        hosting.safeAreaRegions = []
        window.contentView = hosting

        slideshow = SlideshowController(window: window, state: state, settings: settings, chrome: chrome) { [weak self] in
            guard let browser = self?.model.browser, browser.count > 1 else { return false }
            return browser.step(1)
        }
        installKeyMonitor()
        // The tab bar appearing/disappearing changes contentLayoutRect (KVO-compliant).
        layoutRectObservation = window.observe(\.contentLayoutRect, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateTabBarInset() } }
        }
    }

    private func updateTabBarInset() {
        guard let window, let content = window.contentView else { return }
        let tabBarShown = window.tabGroup?.isTabBarVisible == true
        let inset = tabBarShown ? max(0, content.bounds.height - window.contentLayoutRect.maxY) : 0
        if chrome.tabBarInset != inset { chrome.tabBarInset = inset }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Positions a new window: restores the saved frame for the first window,
    /// cascades further windows from `reference`.
    func placeWindow(cascadingFrom reference: NSWindow?) {
        guard let window else { return }
        if let reference {
            let topLeft = NSPoint(x: reference.frame.minX, y: reference.frame.maxY)
            window.setFrame(NSRect(origin: .zero, size: reference.frame.size), display: false)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: topLeft))
        } else {
            window.center()
            window.setFrameUsingName(Self.autosaveName)
            window.setFrameAutosaveName(Self.autosaveName)
        }
    }

    // MARK: - Showing files

    /// Shows `url` (a file or folder) in this window.
    func show(_ url: URL) {
        if isEditing {
            if isSavingEdits { NSSound.beep(); return }
            if hasUnsavedEdits {
                confirmDiscardEdits { [weak self] in
                    self?.endEditing()
                    self?.show(url)
                }
                return
            }
            endEditing()
        }
        let target = url.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else {
            presentError(title: "“\(target.lastPathComponent)” can’t be opened",
                         message: "The file doesn’t exist or can’t be accessed.")
            return
        }
        if slideshow?.isRunning == true { slideshow?.stop() }
        let folder = isDir.boolValue ? target : target.deletingLastPathComponent()
        if let existing = model.browser, !isDir.boolValue,
           existing.folder.standardizedFileURL.path == folder.path {
            existing.reload(selecting: target)
        } else {
            setBrowser(FolderBrowser(opening: target, settings: settings))
        }
    }

    private func setBrowser(_ browser: FolderBrowser) {
        browserSubscriptions.removeAll()
        lastShownURL = nil
        model.browser = browser
        // @Published emits in willSet, and reload/trash assign items and index separately, so
        // read `current` on the next main-queue turn, after both assignments have finished.
        browser.objectWillChange
            .receive(on: DispatchQueue.main)
            .map { [weak browser] _ in browser?.current }
            .removeDuplicates()
            .sink { [weak self] url in self?.currentDidChange(url) }
            .store(in: &browserSubscriptions)
        currentDidChange(browser.current)
    }

    private func currentDidChange(_ url: URL?) {
        guard url != lastShownURL else { return }
        lastShownURL = url
        // The edited file went away (reload, external change): leave edit mode.
        if let session = editSession, session.url != url { endEditing() }
        if let pdf = pdfSession, pdf.url != url { endEditing() }
        state.resetForNewItem()
        // Drop a read-only text selection (Info / STL panel) so focus returns to the window.
        if let window, let text = window.firstResponder as? NSText, !text.isEditable {
            window.makeFirstResponder(nil)
        }
        if let url {
            window?.title = url.lastPathComponent
            window?.representedURL = url
        } else {
            window?.title = model.browser?.folder.lastPathComponent ?? "Pixlok"
            window?.representedURL = nil
        }
        slideshow?.itemDidChange()
        prefetchNeighbours()
    }

    private func prefetchNeighbours() {
        guard let browser = model.browser, browser.count > 1 else { return }
        let items = browser.items
        let i = browser.index
        var urls: [URL] = []
        for delta in [1, -1, 2] {
            let j = i + delta
            if items.indices.contains(j) {
                urls.append(items[j])
            } else if settings.wrapAround {
                urls.append(items[((j % items.count) + items.count) % items.count])
            }
        }
        ImageCanvasView.prefetch(urls)
    }

    // MARK: - ViewerCommandHandler

    func viewerRequestTrash() {
        guard let window, window.attachedSheet == nil,
              let browser = model.browser, let url = browser.current else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move “\(url.lastPathComponent)” to the Trash?"
        alert.informativeText = "You can restore it from the Trash in Finder."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self, weak browser] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self, let browser else { return }
                // The folder may have changed while the sheet was up; only trash what was confirmed.
                guard browser.current == url else { return }
                do {
                    try browser.trashCurrent()
                } catch {
                    self.presentError(title: "“\(url.lastPathComponent)” couldn’t be moved to the Trash",
                                      message: error.localizedDescription)
                }
            }
        }
    }

    func viewerToggleSlideshow() {
        guard let slideshow else { return }
        if slideshow.isRunning {
            slideshow.stop()
        } else if model.browser?.current != nil {
            slideshow.start()
        }
    }

    func viewerOpenInPrimaryEditor() {
        guard !isEditing, let url = currentURL else { return }
        // The image editor is only offered for images; STL / video / PDF open in their first capable app.
        guard currentCategory == .raster || currentCategory == .svg else {
            if let app = EditorService.installedApps(for: url).first {
                EditorService.open(url, with: app)
            } else {
                viewerChooseApplication()
            }
            return
        }
        if let editor = settings.primaryEditor {
            EditorService.open(url, with: editor.url)
        } else {
            viewerChooseApplication()
        }
    }

    func viewerOpen(with app: URL) {
        guard !isEditing, let url = currentURL else { return }
        EditorService.open(url, with: app)
    }

    func viewerChooseApplication() {
        guard !isEditing, let url = currentURL, let window else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose an app to open “\(url.lastPathComponent)”"
        panel.prompt = "Open"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard response == .OK, let app = panel.url else { return }
                EditorService.open(url, with: app)
            }
        }
    }

    func viewerShowSettings() { onRequestSettings?() }

    func viewerOpenFiles(_ urls: [URL]) {
        guard let first = urls.first else { return }
        show(first)
        window?.makeKeyAndOrderFront(nil)
    }

    func viewerShowOpenPanel() { onRequestOpenAction?(self, .openHere) }

    func viewerPerform(_ action: ViewerOpenAction) { onRequestOpenAction?(self, action) }

    // MARK: - Menu actions (reached through the responder chain)

    @objc func pixlokOpenInPrimaryEditor(_ sender: Any?) { viewerOpenInPrimaryEditor() }
    @objc func pixlokOpenWithApp(_ sender: Any?) {
        if let app = (sender as? NSMenuItem)?.representedObject as? URL { viewerOpen(with: app) }
    }
    @objc func pixlokChooseApplication(_ sender: Any?) { viewerChooseApplication() }
    @objc func pixlokShowInFinder(_ sender: Any?) {
        if let url = currentURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    @objc func pixlokMoveToTrash(_ sender: Any?) { if !isEditing { viewerRequestTrash() } }
    /// Zoom works in view mode and while editing a PDF (the image editor has its own zoom).
    private var canZoom: Bool { canTransform && editSession == nil }
    @objc func pixlokZoomIn(_ sender: Any?) { if canZoom { state.zoomIn() } }
    @objc func pixlokZoomOut(_ sender: Any?) { if canZoom { state.zoomOut() } }
    @objc func pixlokActualSize(_ sender: Any?) { if canZoom { state.actualSize() } }
    @objc func pixlokZoomToFit(_ sender: Any?) { if canZoom { state.fit() } }
    @objc func pixlokRotateLeft(_ sender: Any?) {
        if let session = editSession { if session.source != nil { session.rotate(clockwise: false) } }
        else if let pdf = pdfSession { pdf.rotatePages(clockwise: false) }
        else if canTransform { state.rotateLeft() }
    }
    @objc func pixlokRotateRight(_ sender: Any?) {
        if let session = editSession { if session.source != nil { session.rotate(clockwise: true) } }
        else if let pdf = pdfSession { pdf.rotatePages(clockwise: true) }
        else if canTransform { state.rotateRight() }
    }
    @objc func pixlokPrint(_ sender: Any?) { printCurrentFile() }
    @objc func pixlokFind(_ sender: Any?) {
        guard let pdf = editHost.livePDF else { NSSound.beep(); return }
        NotificationCenter.default.post(name: .pixlokFind, object: pdf)
    }
    @objc func pixlokFindNext(_ sender: Any?) { editHost.livePDF?.step(1) }
    @objc func pixlokFindPrevious(_ sender: Any?) { editHost.livePDF?.step(-1) }
    @objc func pixlokToggleInfo(_ sender: Any?) { if currentURL != nil && !isEditing { state.showInfo.toggle() } }
    @objc func pixlokToggleSlideshow(_ sender: Any?) { if !isEditing { viewerToggleSlideshow() } }
    @objc func pixlokNext(_ sender: Any?) { if !isEditing { model.browser?.next() } }
    @objc func pixlokPrevious(_ sender: Any?) { if !isEditing { model.browser?.previous() } }
    @objc func pixlokFirst(_ sender: Any?) { if !isEditing { model.browser?.first() } }
    @objc func pixlokLast(_ sender: Any?) { if !isEditing { model.browser?.last() } }
    @objc func pixlokEditImage(_ sender: Any?) { editBegin() }
    @objc func pixlokSaveEdits(_ sender: Any?) { editSave() }
    @objc func pixlokCancelEditing(_ sender: Any?) { editRequestCancel() }
    @objc func pixlokRevertToOriginal(_ sender: Any?) { editRequestRevert() }

    var isEditing: Bool { editSession != nil || pdfSession != nil }

    /// Edit mode is offered for single-frame raster images ImageEditPipeline can read.
    var canEditCurrent: Bool {
        guard let url = currentURL else { return false }
        return editHost.canEdit(url)
    }

    private var currentCategory: MediaCategory? {
        currentURL.flatMap { FormatRegistry.format(for: $0)?.category }
    }

    /// Zoom / rotate apply to images, SVG and PDF.
    var canTransform: Bool { currentCategory == .raster || currentCategory == .svg || currentCategory == .pdf }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let hasFile = currentURL != nil
        let editing = isEditing
        switch item.action {
        case #selector(pixlokZoomIn(_:)), #selector(pixlokZoomOut(_:)), #selector(pixlokActualSize(_:)),
             #selector(pixlokZoomToFit(_:)):
            return canZoom
        case #selector(pixlokRotateLeft(_:)), #selector(pixlokRotateRight(_:)):
            if let session = editSession { return session.source != nil && !session.isSaving }
            if let pdf = pdfSession { return !pdf.isSaving }
            return canTransform
        case #selector(pixlokPrint(_:)):
            return canPrintCurrent
        case #selector(pixlokPageSetup(_:)):
            return true
        case #selector(pixlokFind(_:)):
            return currentCategory == .pdf && editHost.livePDF?.document?.isLocked == false
        case #selector(pixlokFindNext(_:)), #selector(pixlokFindPrevious(_:)):
            return currentCategory == .pdf && !(editHost.livePDF?.matches.isEmpty ?? true)
        case #selector(pixlokToggleInfo(_:)):
            item.title = state.showInfo ? "Hide Info" : "Show Info"
            return hasFile && !editing
        case #selector(pixlokToggleSlideshow(_:)):
            item.title = state.isSlideshowRunning ? "Stop Slideshow" : "Start Slideshow"
            return hasFile && !editing
        case #selector(pixlokNext(_:)), #selector(pixlokPrevious(_:)), #selector(pixlokFirst(_:)), #selector(pixlokLast(_:)):
            return (model.browser?.count ?? 0) > 1 && !editing
        case #selector(pixlokMoveToTrash(_:)):
            return hasFile && !editing
        case #selector(pixlokEditImage(_:)):
            item.title = currentCategory == .pdf ? "Edit PDF (Annotate, Sign, Fill In)…" : "Edit Image…"
            return !editing && !state.isSlideshowRunning && canEditCurrent
        case #selector(pixlokSaveEdits(_:)):
            if let pdf = pdfSession { return !pdf.isSaving }
            return editSession?.canSave ?? false
        case #selector(pixlokCancelEditing(_:)):
            return editing && !isSavingEdits
        case #selector(pixlokRevertToOriginal(_:)):
            guard let url = currentURL, !isSavingEdits else { return false }
            return EditSaveService.hasOriginal(for: url)
        case #selector(pixlokOpenInPrimaryEditor(_:)), #selector(pixlokOpenWithApp(_:)), #selector(pixlokChooseApplication(_:)):
            // Another app changing the file under unsaved edits would make Save apply them to
            // content the user never previewed.
            return hasFile && !editing
        case #selector(pixlokShowInFinder(_:)):
            return hasFile
        default:
            return true
        }
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyUp { return self.handleKeyUp(event) ? nil : event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    /// Returns true when the event was consumed.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil else { return false }
        // Leave typing alone (editable field editor / text views). Read-only selectable
        // text (Info / STL panels) must not swallow ← → Delete Space.
        if let text = window.firstResponder as? NSText, text.isEditable { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let browser = model.browser

        if let session = editSession { return handleEditKeyDown(event, session: session, mods: mods) }
        if let pdf = pdfSession { return handlePDFEditKeyDown(event, session: pdf, mods: mods) }

        if mods.isEmpty {
            switch event.keyCode {
            case 123, 116: browser?.previous(); return browser != nil        // ←, Page Up
            case 124, 121: browser?.next(); return browser != nil            // →, Page Down
            case 115: browser?.first(); return browser != nil                // Home
            case 119: browser?.last(); return browser != nil                 // End
            case 51, 117:                                                    // Delete, Forward Delete
                guard currentURL != nil else { return false }
                viewerRequestTrash(); return true
            case 53:                                                         // Esc
                if state.isSlideshowRunning { slideshow?.stop(); return true }
                if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil); return true }
                return false
            case 96:                                                         // F5
                guard currentURL != nil else { return false }
                viewerToggleSlideshow(); return true
            case 49:                                                         // Space
                // Video uses Space for play/pause; STL leaves it alone too.
                guard canTransform, let browser else { return false }
                browser.next(); return true
            case 14 where event.charactersIgnoringModifiers?.lowercased() == "e":   // E: edit
                guard canEditCurrent, !state.isSlideshowRunning else { return false }
                editBegin(); return true
            default:
                return false
            }
        }
        // ⌘= (unshifted "+") zooms in like ⌘+.
        if mods == [.command], event.charactersIgnoringModifiers == "=" {
            if canTransform { state.zoomIn() }
            return true
        }
        return false
    }

    /// Keys while editing: Esc cancels (crop first), Return applies the crop, "\" shows the
    /// original while held; navigation / delete / slideshow / zoom keys are swallowed.
    private func handleEditKeyDown(_ event: NSEvent, session: EditSession, mods: NSEvent.ModifierFlags) -> Bool {
        // "\" by physical key (ANSI) or by the character it types (⌥⇧7 on German layouts, …).
        let isBackslash = event.keyCode == 42 /* kVK_ANSI_Backslash */
            || event.characters == "\\" || event.charactersIgnoringModifiers == "\\"
        if isBackslash && mods.isDisjoint(with: [.command, .control]) {
            if !session.showingOriginal && session.beforeImage != nil {
                session.showingOriginal = true
                compareKeyCode = event.keyCode
            }
            return true
        }
        if mods.isEmpty {
            switch event.keyCode {
            case 53:                                                         // Esc
                if session.isCropping { session.cancelCrop() } else { editRequestCancel() }
                return true
            case 36, 76:                                                     // Return, Enter
                guard session.isCropping else { return false }
                session.commitCrop(); return true
            case 123, 124, 116, 121, 115, 119, 51, 117, 96, 49:              // nav, delete, F5, Space
                return true
            default:
                return event.charactersIgnoringModifiers?.lowercased() == "e"
            }
        }
        if mods == [.command], event.charactersIgnoringModifiers == "=" { return true }
        return false
    }

    /// Keys while editing a PDF: Delete removes the selected annotation, arrows nudge it
    /// (Shift: 10 pt), Esc steps back (tool → selection → leave edit mode). Folder navigation,
    /// trash and slideshow keys are swallowed; ↑ ↓ Page Up/Down Home/End scroll the document
    /// when nothing is selected.
    private func handlePDFEditKeyDown(_ event: NSEvent, session: PDFEditSession,
                                      mods: NSEvent.ModifierFlags) -> Bool {
        let shiftOnly = mods.subtracting(.shift).isEmpty
        if shiftOnly, let a = session.selected, let page = a.page {
            let step: CGFloat = mods.contains(.shift) ? 10 : 1
            var d = CGVector.zero
            switch event.keyCode {
            case 123: d.dx = -step
            case 124: d.dx = step
            case 125: d.dy = -step
            case 126: d.dy = step
            default: break
            }
            if d != .zero {
                // Arrows move on screen; convert for rotated pages.
                let v = (page.rotation % 360 + 360) % 360
                let dd: CGVector
                switch v {
                case 90: dd = CGVector(dx: -d.dy, dy: d.dx)
                case 180: dd = CGVector(dx: -d.dx, dy: -d.dy)
                case 270: dd = CGVector(dx: d.dy, dy: -d.dx)
                default: dd = d
                }
                let old = a.bounds
                a.bounds = old.offsetBy(dx: dd.dx, dy: dd.dy)
                session.commitBounds(of: a, from: old, name: "Move")
                return true
            }
        }
        guard mods.isEmpty else { return false }
        switch event.keyCode {
        case 53:                                                         // Esc
            if session.tool != .select { session.tool = .select }
            else if session.selected != nil { session.selected = nil }
            else { editRequestCancel() }
            return true
        case 51, 117:                                                    // Delete, Forward Delete
            if session.selected != nil { session.deleteSelected() }
            return true
        case 123, 124, 96:                                               // ← → F5: no folder navigation
            return true
        default:
            return false
        }
    }

    /// Ends the compare hold on key-up of the physical key that started it, whatever the
    /// modifiers are at release (Shift pressed mid-hold would otherwise report "|").
    private func handleKeyUp(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let session = editSession,
              let code = compareKeyCode, event.keyCode == code else { return false }
        compareKeyCode = nil
        session.showingOriginal = false
        return true
    }

    // MARK: - Edit mode (EditCommandHandler)

    func editBegin() {
        guard !isEditing, let url = currentURL, editHost.canEdit(url), let window, window.attachedSheet == nil else { return }
        if slideshow?.isRunning == true { slideshow?.stop() }
        if currentCategory == .pdf { pdfEditBegin(url: url); return }
        // What you see is what gets saved: seed the edit with the current view rotation.
        var seed = EditRecipe()
        seed.rotationQuarterTurns = ((state.rotationQuarterTurns % 4) + 4) % 4
        let session = EditSession(url: url, initialRecipe: seed)
        editHost.session = session
        session.load()
        // Drop a read-only text selection so the window keeps the keyboard.
        if let text = window.firstResponder as? NSText, !text.isEditable { window.makeFirstResponder(nil) }
    }

    func editRequestCancel() {
        guard isEditing, !isSavingEdits else { return }
        if hasUnsavedEdits {
            confirmDiscardEdits { [weak self] in self?.endEditing() }
        } else {
            endEditing()
        }
    }

    func editSave() {
        if pdfSession != nil { pdfSave(); return }
        guard let session = editSession, !session.isSaving, session.source != nil else { return }
        if session.isCropping { session.commitCrop() }
        guard !session.recipe.isIdentity else { endEditing(); return }
        Task { [weak self] in
            do {
                let result = try await session.save()
                guard let self, self.editSession === session else { return }
                self.finishEditing(selecting: result.savedURL, changed: [session.url, result.savedURL, result.originalURL])
            } catch {
                guard let self, self.editSession === session else { return }
                self.presentError(title: "“\(session.url.lastPathComponent)” couldn’t be saved",
                                  message: error.localizedDescription)
            }
        }
    }

    func editRequestRevert() {
        guard let url = currentURL, let window, window.attachedSheet == nil,
              !isSavingEdits, EditSaveService.hasOriginal(for: url) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Revert “\(url.lastPathComponent)” to the original?"
        alert.informativeText = "The edited version will be moved to the Trash and the untouched file from the “\(EditSaveService.originalFolderName)” folder put back."
        alert.addButton(withTitle: "Revert").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self, self.currentURL == url else { return }
                self.performRevert(of: url)
            }
        }
    }

    private func performRevert(of url: URL) {
        let original = EditSaveService.existingOriginal(for: url)
        let restored: URL
        do {
            restored = try EditSaveService.revert(url)
        } catch {
            presentError(title: "“\(url.lastPathComponent)” couldn’t be reverted", message: error.localizedDescription)
            return
        }
        let changed = [url, restored] + (original.map { [$0] } ?? [])
        EditSession.postFileDidChange(changed)
        finishEditing(selecting: restored, changed: changed)
    }

    /// Leaves edit mode without saving.
    func endEditing() {
        if let pdf = pdfSession {
            pdf.selected = nil
            let reload = pdf.isDirty || pdf.changeCount != 0
            editHost.pdfSession = nil
            // Unsaved changes live in the shown document: reload it from disk to drop them.
            if reload {
                editHost.contentRevision += 1
            }
            return
        }
        guard let session = editSession else { return }
        session.cancel()
        session.showingOriginal = false
        compareKeyCode = nil
        editHost.session = nil
    }

    /// After a save / revert: drop stale decodes, leave edit mode and show `url` (selection follows it).
    private func finishEditing(selecting url: URL, changed: [URL]) {
        ImageCache.shared.invalidate(changed)
        editHost.forgetEditability(changed)
        endEditing()
        editHost.contentRevision += 1
        state.resetForNewItem()
        model.browser?.reload(selecting: url)
    }

    /// "Discard changes?" sheet; runs `discard` when confirmed.
    func confirmDiscardEdits(_ discard: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard changes?"
        if let name = editedFileName {
            alert.informativeText = "Your edits to “\(name)” haven’t been saved."
        }
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated { if response == .alertFirstButtonReturn { discard() } }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            discard()
        }
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isEditing else { return true }
        if isSavingEdits { NSSound.beep(); return false }
        guard hasUnsavedEdits else { endEditing(); return true }
        confirmDiscardEdits { [weak self] in
            self?.endEditing()
            self?.window?.close()
        }
        return false
    }

    /// ⌘Z / ⇧⌘Z in PDF edit mode undo annotation and page changes (text fields keep their own).
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        pdfSession?.undoManager ?? windowUndoManager
    }

    func windowDidResignKey(_ notification: Notification) {
        editSession?.showingOriginal = false
        compareKeyCode = nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Pick up files added/removed in Finder while we were in the background.
        // Debounced: focus also returns after every sheet (Delete confirmation, Choose app).
        if let browser = model.browser, !state.isSlideshowRunning,
           Date().timeIntervalSince(browser.lastReloadDate) > 1.5 {
            browser.reload()
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        chrome.isFullScreen = true
        slideshow?.windowDidEnterFullScreen()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        chrome.isFullScreen = false
        if state.isSlideshowRunning { slideshow?.stop(leaveFullScreen: false) }
    }

    func windowWillClose(_ notification: Notification) {
        slideshow?.stop(leaveFullScreen: false)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        browserSubscriptions.removeAll()
        layoutRectObservation = nil
        onClose?(self)
    }

    // MARK: - Errors

    func presentError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }
}
