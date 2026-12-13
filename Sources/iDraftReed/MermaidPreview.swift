import AppKit
import WebKit

@MainActor
final class MermaidPreview: NSObject, WKNavigationDelegate {
    static let shared = MermaidPreview()
    nonisolated static let maximumLength = 32 * 1024

    private var images: [String: (image: NSImage, cost: Int)] = [:]
    private var imageOrder: [String] = []
    private var imageCost = 0
    private var failed: Set<String> = []
    private var requests: [(source: String, entry: EngineDiagramCache.Entry?, refresh: [ObjectIdentifier: () -> Void])] = []
    private let rendererURL = Bundle.main.url(forResource: "renderer", withExtension: "html", subdirectory: "Mermaid")
    private var webView: WKWebView?
    private var ready = false
    private var timeout: DispatchWorkItem?
    private var idle: DispatchWorkItem?

    private override init() { super.init() }

    func cachedImage(for source: String) -> NSImage? { images[source]?.image }

    // A completed batch of vector previews no longer needs its WebKit
    // renderer while the editor is building its display surfaces.
    func releaseIdleRenderer() {
        guard ready, requests.isEmpty else { return }
        idle?.cancel()
        idle = nil
        timeout?.cancel()
        timeout = nil
        webView?.navigationDelegate = nil
        webView = nil
        ready = false
    }

    func requestImage(for source: String, owner: AnyObject, entry: EngineDiagramCache.Entry? = nil,
                      refresh: @escaping () -> Void) {
        guard !failed.contains(source), cachedImage(for: source) == nil else { return }
        let id = ObjectIdentifier(owner)
        if let index = requests.firstIndex(where: { $0.source == source }) {
            requests[index].refresh[id] = refresh
            return
        }
        guard requests.count < 24 else { return }
        requests.append((source, entry, [id: refresh]))
        idle?.cancel()
        if webView == nil, requests.count == 1 {
            // TextKit can request the image while laying out the first viewport.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.webView == nil, !self.requests.isEmpty else { return }
                self.loadRenderer()
            }
        } else if ready && requests.count == 1 {
            renderNext()
        }
    }

    @discardableResult
    func cancelRequests(for owner: AnyObject) -> Bool {
        let id = ObjectIdentifier(owner)
        var cancelled = false
        for index in requests.indices.reversed() {
            if requests[index].refresh.removeValue(forKey: id) != nil { cancelled = true }
            // The first request may already be in WebKit.
            if index > 0 && requests[index].refresh.isEmpty { requests.remove(at: index) }
        }
        return cancelled
    }

    private func loadRenderer() {
        guard let rendererURL else {
            while !requests.isEmpty { rememberFailure(requests.removeFirst().source) }
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 640), configuration: configuration)
        self.webView = webView
        webView.navigationDelegate = self
        setTimeout(for: webView)
        webView.loadFileURL(rendererURL, allowingReadAccessTo: rendererURL.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let isRenderer = action.targetFrame?.isMainFrame == true && action.request.url == rendererURL
        decisionHandler(isRenderer ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, !ready else { return }
        ready = true
        renderNext()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        resetRenderer(webView)
    }

    private func renderNext() {
        guard let webView, let request = requests.first else {
            timeout?.cancel()
            let release = DispatchWorkItem { [weak self] in
                self?.webView = nil
                self?.ready = false
            }
            idle = release
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: release)
            return
        }
        setTimeout(for: webView)
        webView.callAsyncJavaScript("return await renderDiagram(source)", arguments: ["source": request.source],
                                    in: nil, in: .page) { [weak self, weak webView] result in
            guard let self, let webView, webView === self.webView else { return }
            guard let size = (try? result.get()) as? [String: CGFloat],
                  let width = size["width"], let height = size["height"],
                  (1...4096).contains(width), (1...4096).contains(height) else {
                self.finishRender(nil)
                return
            }
            let configuration = WKPDFConfiguration()
            configuration.rect = CGRect(x: 0, y: 0, width: width, height: height)
            webView.createPDF(configuration: configuration) { [weak self, weak webView] result in
                guard let self, let webView, webView === self.webView else { return }
                self.finishRender(try? result.get())
            }
        }
    }

    func restore(_ pdf: Data, for source: String) -> NSImage? {
        if let image = cachedImage(for: source) { return image }
        guard pdf.count <= 4 * 1024 * 1024, let representation = NSPDFImageRep(data: pdf) else { return nil }
        let image = NSImage(size: representation.size)
        image.cacheMode = .never
        image.addRepresentation(representation)
        cache(image, for: source, cost: pdf.count)
        return image
    }

    private func finishRender(_ pdf: Data?) {
        let completed = requests.removeFirst()
        if let pdf, restore(pdf, for: completed.source) != nil {
            completed.entry?.save(pdf)
            for refresh in completed.refresh.values { refresh() }
        } else {
            rememberFailure(completed.source)
        }
        renderNext()
    }

    private func setTimeout(for webView: WKWebView) {
        timeout?.cancel()
        let deadline = DispatchWorkItem { [weak self, weak webView] in
            if let webView { self?.resetRenderer(webView) }
        }
        timeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: deadline)
    }

    private func resetRenderer(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        timeout?.cancel()
        self.webView = nil
        ready = false
        if !requests.isEmpty { rememberFailure(requests.removeFirst().source) }
        if !requests.isEmpty { loadRenderer() }
    }

    private func cache(_ image: NSImage, for source: String, cost: Int) {
        let byteLimit = 24 * 1024 * 1024
        while !imageOrder.isEmpty, imageOrder.count >= 24 || imageCost + cost > byteLimit {
            let oldest = imageOrder.removeFirst()
            imageCost -= images.removeValue(forKey: oldest)?.cost ?? 0
        }
        imageOrder.append(source)
        images[source] = (image, cost)
        imageCost += cost
    }

    private func rememberFailure(_ source: String) {
        if failed.count >= 32 { failed.removeAll(keepingCapacity: true) }
        failed.insert(source)
    }
}

final class MermaidDiagramAttachment: NSTextAttachment {
    init(image: NSImage) {
        super.init(data: nil, ofType: nil)
        self.image = image
        bounds = CGRect(origin: .zero, size: image.size)
        attachmentCell = NSTextAttachmentCell(imageCell: image)
        allowsTextAttachmentView = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Diagram attachments are created from rendered images.") }

    override var usesTextAttachmentView: Bool { true }

    override func viewProvider(for parentView: NSView?, location: any NSTextLocation,
                               textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        MermaidDiagramViewProvider(textAttachment: self, parentView: parentView,
                                   textLayoutManager: textContainer?.textLayoutManager, location: location)
    }
}

private final class MermaidDiagramViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        guard let image = textAttachment?.image else { return }
        let surface = MermaidDiagramView(frame: CGRect(origin: .zero, size: image.size))
        surface.image = image
        surface.wantsLayer = true
        view = surface
    }
}

private final class MermaidDiagramView: NSView {
    var image: NSImage?
    // Keep attachment clicks, selection and editing on the text view.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let image, let layer else { return }
        let scale = (window?.backingScaleFactor ?? 1) * (enclosingScrollView?.magnification ?? 1)
        layer.contentsScale = image.recommendedLayerContentsScale(scale)
        layer.contents = image.layerContents(forContentsScale: layer.contentsScale)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        image?.draw(in: bounds)
    }
}
