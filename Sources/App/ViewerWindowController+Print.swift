import AppKit
import PDFKit

/// Print… (⌘P) for every kind of file the window shows, and Page Setup… (⇧⌘P).
extension ViewerWindowController {
    /// Whether File ▸ Print… is enabled for the current file.
    var canPrintCurrent: Bool {
        guard let url = currentURL, let category = FormatRegistry.format(for: url)?.category else { return false }
        if isSavingEdits { return false }
        switch category {
        case .pdf:
            guard let pdf = editHost.livePDF else { return false }
            guard let doc = pdf.document else { return false }
            return !doc.isLocked && doc.allowsPrinting
        case .raster, .svg, .model3D, .video:
            return true
        }
    }

    @objc func pixlokPageSetup(_ sender: Any?) {
        guard let window else { return }
        PrintService.configure(NSPrintInfo.shared)
        NSPageLayout().beginSheet(with: NSPrintInfo.shared, modalFor: window, delegate: nil, didEnd: nil, contextInfo: nil)
    }

    /// Gathers what's on screen (full-resolution picture, pending edits, SVG, 3D view, video frame
    /// or PDF with its in-memory edits) and runs the print panel.
    func printCurrentFile() {
        guard let url = currentURL, canPrintCurrent, let window else { NSSound.beep(); return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let content = try await self.printContent(for: url) else { NSSound.beep(); return }
                guard self.currentURL == url else { return }   // the user moved on meanwhile
                PrintService.run(content: content, jobTitle: url.deletingPathExtension().lastPathComponent, in: window)
            } catch {
                let alert = NSAlert()
                alert.messageText = "“\(url.lastPathComponent)” couldn’t be prepared for printing."
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }

    enum PrintPrepareError: LocalizedError {
        case unreadable, noSnapshot, locked
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The file could not be decoded."
            case .noSnapshot: return "The view hasn’t finished loading yet. Try again in a moment."
            case .locked: return "The PDF is locked or doesn’t allow printing."
            }
        }
    }

    private func printContent(for url: URL) async throws -> PrintContent? {
        guard let category = FormatRegistry.format(for: url)?.category else { return nil }
        let title = url.lastPathComponent
        let turns = state.rotationQuarterTurns
        switch category {
        case .pdf:
            guard let doc = editHost.livePDF?.document, !doc.isLocked, doc.allowsPrinting else { throw PrintPrepareError.locked }
            return .pdf(doc)

        case .raster:
            let picture: PrintPicture
            if let session = editSession, let source = session.source {
                // Print the edits as they are on screen (unsaved ones included).
                let recipe = session.recipe
                let full = source.full
                let rendered = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                    ImageEditPipeline.render(ImageEditPipeline.apply(recipe, to: full))
                }.value
                guard let rendered else { throw PrintPrepareError.unreadable }
                picture = PrintPicture(bitmap: rendered, title: title, dpi: PrintPicture.dpi(of: url), quarterTurns: 0, url: url)
            } else {
                guard case .success(let content) = await ImageCache.shared.load(url, full: true) else {
                    throw PrintPrepareError.unreadable
                }
                let bitmap = content.cgImage ?? content.animatedImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                guard let bitmap else { throw PrintPrepareError.unreadable }
                picture = PrintPicture(bitmap: bitmap, title: title, dpi: PrintPicture.dpi(of: url), quarterTurns: turns, url: url)
            }
            return .pictures(current: [.picture(picture)], folder: folderPictures(replacing: url, with: picture))

        case .svg:
            let picture: PrintPicture
            if let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0, image.size.height > 0 {
                picture = PrintPicture(vector: image, title: title, quarterTurns: turns, url: url)
            } else if let snapshot = await editHost.liveSnapshot?.snapshotForPrint() {
                picture = PrintPicture(bitmap: snapshot, title: title, dpi: 144, quarterTurns: 0, url: url)
            } else {
                throw PrintPrepareError.unreadable
            }
            return .pictures(current: [.picture(picture)], folder: folderPictures(replacing: url, with: picture))

        case .model3D, .video:
            guard let snapshot = await editHost.liveSnapshot?.snapshotForPrint() else { throw PrintPrepareError.noSnapshot }
            let picture = PrintPicture(bitmap: snapshot, title: title, dpi: 144, quarterTurns: 0, url: url)
            return .pictures(current: [.picture(picture)], folder: [])
        }
    }

    /// Every picture (raster / SVG) in the folder, decoded lazily, with the current one already loaded.
    private func folderPictures(replacing url: URL, with picture: PrintPicture) -> [PrintItem] {
        guard let browser else { return [] }
        let printable = browser.items.filter {
            let c = FormatRegistry.format(for: $0)?.category
            return c == .raster || c == .svg
        }
        guard printable.count > 1 else { return [] }
        return printable.map { $0 == url ? .picture(picture) : .picture(PrintPicture(lazy: $0)) }
    }
}
