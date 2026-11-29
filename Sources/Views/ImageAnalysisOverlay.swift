import AppKit
import VisionKit

/// Preview-style interaction on a picture: Live Text selection, subject lifting ("Copy Subject")
/// and Look Up, through VisionKit's overlay. Also supplies "Copy Subject" for the viewer's own
/// context menu when the right-click lands outside the recognised subject.
@MainActor
final class ImageAnalysisController: NSObject, ImageAnalysisOverlayViewDelegate {
    static var isSupported: Bool { ImageAnalyzer.isSupported }

    let overlay = ImageAnalysisOverlayView()
    /// Items appended to VisionKit's own context menu (file actions).
    var extraMenuItems: () -> [NSMenuItem] = { [] }

    private let analyzer: ImageAnalyzer? = ImageAnalyzer.isSupported ? ImageAnalyzer() : nil
    private var task: Task<Void, Never>?
    private var analyzedImage: CGImage?
    private(set) var subjects: Set<ImageAnalysisOverlayView.Subject> = []

    override init() {
        super.init()
        overlay.delegate = self
        overlay.preferredInteractionTypes = [.textSelection, .imageSubject, .visualLookUp]
        overlay.isSupplementaryInterfaceHidden = false
    }

    var hasSubject: Bool { !subjects.isEmpty }

    /// Analyses `image` (nil clears). Re-analysing the same bitmap is skipped.
    func analyze(_ image: CGImage?) {
        guard let analyzer else { return }
        if let image, image === analyzedImage { return }
        task?.cancel()
        task = nil
        subjects = []
        analyzedImage = image
        overlay.analysis = nil
        guard let image else { return }
        task = Task { [weak self] in
            let configuration = ImageAnalyzer.Configuration([.text, .visualLookUp])
            let analysis = try? await analyzer.analyze(image, orientation: .up, configuration: configuration)
            guard let self, !Task.isCancelled, self.analyzedImage === image else { return }
            self.overlay.analysis = analysis
            guard analysis != nil else { return }
            let found = await self.overlay.subjects
            guard !Task.isCancelled, self.analyzedImage === image else { return }
            self.subjects = found
        }
    }

    /// The recognised subject(s) on a transparent background, at the analysed image's resolution.
    func subjectImage() async -> NSImage? {
        guard !subjects.isEmpty else { return nil }
        return try? await overlay.image(for: subjects)
    }

    // MARK: ImageAnalysisOverlayViewDelegate

    func overlayView(_ overlayView: ImageAnalysisOverlayView, updatedMenuFor menu: NSMenu, for event: NSEvent,
                     at point: CGPoint) -> NSMenu {
        let extra = extraMenuItems()
        guard !extra.isEmpty else { return menu }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        extra.forEach { menu.addItem($0) }
        return menu
    }
}
