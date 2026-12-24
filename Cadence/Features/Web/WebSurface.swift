import AppKit
import SwiftUI
import WebKit

/// The window's content when the page draws it.
///
/// Everything here is what a page cannot do for itself: be handed the model,
/// own the undo manager, raise an alert. The interface is in `WebUI/`.
struct WebRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(NotificationService.self) private var notifications
    @Environment(WebSharing.self) private var sharing
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var model = model

        WebSurface(sharing: sharing)
            .ignoresSafeArea()
            // The blur and its wash are the window's, as they always were;
            // the page is told to leave them showing (`prefs.translucent`).
            .windowBackground(preferences.background)
            // 660 is what the split layout needs with the sidebar given up: a
            // 280-point list beside a 360-point calendar, and the rule between.
            .frame(minWidth: 660, minHeight: 440)
            .overlay(alignment: .bottom) {
                UpdateBanner()
                    .frame(maxWidth: 560)
                    .padding(Metrics.comfortable)
            }
            .onAppear {
                model.undoManager = undoManager
                model.publishToCalendar()
                model.scheduleRemindersSync()
            }
            .onChange(of: undoManager) { _, newValue in model.undoManager = newValue }
            .task(id: model.agendaItems) {
                await notifications.reschedule(from: model.agendaItems)
            }
            .alert(
                "Something went wrong",
                isPresented: Binding(
                    get: { model.errorMessage != nil },
                    set: { if !$0 { model.errorMessage = nil } }
                ),
                presenting: model.errorMessage
            ) { _ in
                Button("OK", role: .cancel) { model.errorMessage = nil }
            } message: { message in
                Text(message)
            }
    }
}

private struct WebSurface: NSViewRepresentable {
    var sharing: WebSharing

    func makeCoordinator() -> WebHost { WebHost(sharing: sharing) }

    func makeNSView(context: Context) -> CadenceWebView { context.coordinator.webView }
    func updateNSView(_ view: CadenceWebView, context: Context) {}
}

/// Owns the web view and both directions of the conversation with it.
@MainActor
final class WebHost: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    let bridge: WebBridge
    let webView: CadenceWebView

    private var isReady = false
    private var composerObserver: (any NSObjectProtocol)?
    private var commandObserver: (any NSObjectProtocol)?

    /// The bridge is the app's, not the window's: a browser is shown the same
    /// one, and goes on being shown it with the window closed.
    init(sharing: WebSharing) {
        bridge = sharing.bridge

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(WebAssets(), forURLScheme: WebAssets.scheme)
        webView = CadenceWebView(frame: .zero, configuration: configuration)
        super.init()

        configuration.userContentController.addScriptMessageHandler(
            self, contentWorld: .page, name: "cadence"
        )
        webView.navigationDelegate = self
        // Until the page has painted, show the window rather than a white
        // rectangle the size of it.
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        #if DEBUG
        webView.isInspectable = true
        #endif

        bridge.onChange = { [weak self] in self?.push() }

        composerObserver = NotificationCenter.default.addObserver(
            forName: .focusComposer, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // A field focused in the page takes no typing until the web
                // view itself is where the window sends keys.
                self?.webView.takeKeyboard()
                self?.run("C.focusComposer()")
            }
        }
        commandObserver = NotificationCenter.default.addObserver(
            forName: .webCommand, object: nil, queue: .main
        ) { [weak self] note in
            let name = note.object as? String ?? ""
            MainActor.assumeIsolated {
                self?.webView.takeKeyboard()
                self?.run("C.command(\(WebHost.quoted(name)))")
            }
        }

        webView.load(URLRequest(url: WebAssets.indexURL))

        #if DEBUG
        // A scripted copy is started behind everything else and is asked
        // for pictures of itself there. WebKit stops painting a window it
        // believes nobody can see, so the pictures came back empty.
        if ProcessInfo.processInfo.environment["CADENCE_WEB_PORT"] != nil {
            webView.keepsPaintingWhenCovered()
        }
        sharing.debugEvaluate = { [weak self] source, reply in
            guard let self else { return reply("null") }
            self.webView.evaluateJavaScript(source) { value, error in
                if let error { return reply("{\"error\":\(WebHost.quoted(error.localizedDescription))}") }
                reply(WebHost.quoted(value as? String ?? "\(value ?? "null")"))
            }
        }
        sharing.debugInspect = { [weak self] what, reply in
            guard let self else { return reply("text/plain", Data()) }
            if what == "snapshot" {
                self.webView.takeSnapshot(with: nil) { image, _ in
                    let png = image?.tiffRepresentation
                        .flatMap(NSBitmapImageRep.init(data:))?
                        .representation(using: .png, properties: [:])
                    reply("image/png", png ?? Data())
                }
            } else if what == "close" || what == "minimise" {
                reply("application/json", Data("{\"ok\":true}".utf8))
                let window = self.webView.window
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
                    if what == "close" { window?.performClose(nil) } else { window?.miniaturize(nil) }
                }
            } else if what.hasPrefix("hit:") {
                let numbers = what.dropFirst(4).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                let report = numbers.count == 2 ? self.webView.hitReport(x: numbers[0], y: numbers[1]) : [:]
                reply("application/json", (try? JSONSerialization.data(withJSONObject: report)) ?? Data("{}".utf8))
            } else {
                let data = try? JSONSerialization.data(withJSONObject: self.webView.windowReport(), options: [.prettyPrinted, .sortedKeys])
                reply("application/json", data ?? Data("{}".utf8))
            }
        }
        #endif
    }

    deinit {
        if let composerObserver { NotificationCenter.default.removeObserver(composerObserver) }
        if let commandObserver { NotificationCenter.default.removeObserver(commandObserver) }
    }

    private static func quoted(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    // MARK: - To the page

    private func push() {
        guard isReady else { return }
        run("C.receive(\(bridge.stateJSON))")
    }

    private func run(_ source: String) {
        webView.evaluateJavaScript(source, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        push()
        self.webView.chromeChanged()
    }

    /// The page is the whole application; a link in a task's notes is not a
    /// reason to navigate it away.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == WebAssets.scheme { return .allow }
        if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    // MARK: - From the page

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            return (WebHost.reply(error: "The page sent something that is not an action."), nil)
        }
        let args = body["args"] as? [String: Any] ?? [:]

        // What only the window can do.
        switch action {
        case "window.regions":
            webView.dragRegions = WebHost.rects(args["drag"])
            webView.solidRegions = WebHost.rects(args["solid"])
            return (WebHost.reply(result: NSNull()), nil)
        default:
            break
        }

        do {
            return (WebHost.reply(result: try bridge.perform(action, args)), nil)
        } catch {
            return (WebHost.reply(error: error.localizedDescription), nil)
        }
    }

    private static func rects(_ value: Any?) -> [CGRect] {
        (value as? [[NSNumber]] ?? []).compactMap { numbers in
            guard numbers.count == 4 else { return nil }
            return CGRect(
                x: numbers[0].doubleValue, y: numbers[1].doubleValue,
                width: numbers[2].doubleValue, height: numbers[3].doubleValue
            )
        }
    }

    /// Replies are JSON text rather than bridged objects, so the page parses
    /// one format whichever transport it is on.
    static func reply(result: Any) -> String { encode(["ok": true, "result": result]) }
    static func reply(error: String) -> String { encode(["ok": false, "error": error]) }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]) else {
            return "{\"ok\":false,\"error\":\"Could not encode the reply.\"}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A web view that is also the window's title bar.
///
/// The page runs to the top edge, so there is no title bar left to drag the
/// window by — a web view does not let a mouse-down move the window, which is
/// also what lets a button up there be clicked at all. The page reports which
/// parts of itself are chrome (`dragRegions`) and which parts within those are
/// controls (`solidRegions`), and a press on the first but not the second
/// moves the window. Decided here, synchronously on the real event, because
/// asking the page would answer after the drag should have begun.
final class CadenceWebView: WKWebView {
    var dragRegions: [CGRect] = []
    var solidRegions: [CGRect] = []

    /// The height of the page's header. The traffic lights are centred in it.
    static let headerHeight: CGFloat = 52

    private var observers: [any NSObjectProtocol] = []

    override var mouseDownCanMoveWindow: Bool { false }

    /// A click on a background window should land, not merely bring the
    /// window forward: completing a task from another app is one click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Makes this the view the window sends keys to.
    func takeKeyboard() {
        guard let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    /// Whether a press here — in the page's coordinates — is on the window's
    /// chrome and not on a control within it.
    func movesWindow(at point: CGPoint) -> Bool {
        dragRegions.contains { $0.contains(point) } && !solidRegions.contains { $0.contains(point) }
    }

    override func mouseDown(with event: NSEvent) {
        var point = convert(event.locationInWindow, from: nil)
        if !isFlipped { point.y = bounds.height - point.y }

        guard movesWindow(at: point), let window else { return super.mouseDown(with: event) }

        if event.clickCount == 2 {
            // What a double-click on a title bar does is the user's setting.
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
        } else {
            window.performDrag(with: event)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        window.isMovableByWindowBackground = false

        // `didUpdate` is posted on every pass of the event loop, which is the
        // point: see `holdChrome`.
        observers = [
            NotificationCenter.default.addObserver(
                forName: NSWindow.didUpdateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.holdChrome() }
            },
        ]
        holdChrome()
        // The page is the whole window, so the keyboard is the page's from
        // the start. Left alone the window keeps it, and ↓ does nothing until
        // something has been clicked.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder === window else { return }
            window.makeFirstResponder(self)
        }
    }

    /// Tells the page again whether the window is full screen. Called when a
    /// page has just loaded and knows nothing yet.
    func chromeChanged() {
        toldFullScreen = nil
        holdChrome()
    }

    private var toldFullScreen: Bool?

    /// Keeps the window the shape the page was drawn for: no title bar of its
    /// own, and the window buttons centred in the page's header.
    ///
    /// Set once is not enough, for either half. SwiftUI owns this window and
    /// puts `titlebarAppearsTransparent` back to false on a pass of its own —
    /// measured, not guessed: `/debug/window` reported an opaque title bar
    /// over a page that had asked for none, and WebKit insetting the page 28
    /// points to make room for it. And the title bar lays its buttons out
    /// again whenever it likes. So this checks on every update and corrects
    /// only what has drifted, which costs four comparisons when nothing has.
    private func holdChrome() {
        guard let window else { return }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }

        let isFullScreen = window.styleMask.contains(.fullScreen)
        if isFullScreen != toldFullScreen {
            toldFullScreen = isFullScreen
            evaluateJavaScript("window.C && C.setChrome({fullscreen:\(isFullScreen)})", completionHandler: nil)
        }
        guard !isFullScreen else { return }

        // A title bar is 28 points tall and the header is 52, so left alone
        // the buttons sit in the top half of it. Their container is made as
        // tall as the header and they are centred in that.
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        guard buttons.count == 3, let container = buttons[0].superview?.superview else { return }

        let height = Self.headerHeight
        var frame = container.frame
        frame.size.height = height
        frame.origin.y = window.frame.height - height
        if container.frame != frame { container.frame = frame }

        for (index, button) in buttons.enumerated() {
            let origin = NSPoint(x: 20 + CGFloat(index) * 20, y: (height - button.frame.height) / 2)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}

#if DEBUG
extension CadenceWebView {
    /// Debug builds only, and only for the scripted copy: it is not an API
    /// anybody promised, and nothing shipped depends on it.
    func keepsPaintingWhenCovered() {
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, false)
    }

    func hitReport(x: Double, y: Double) -> [String: Any] {
        guard let window, let frameView = window.contentView?.superview else { return [:] }
        let inWindow = NSPoint(x: x, y: window.frame.height - y)
        let hit = frameView.hitTest(frameView.convert(inWindow, from: nil))
        var chain: [String] = []
        var view = hit
        while let current = view, chain.count < 4 { chain.append(String(describing: type(of: current))); view = current.superview }
        return [
            "view": chain,
            "reachesPage": hit === self || (hit?.isDescendant(of: self) ?? false),
            "movesWindow": movesWindow(at: CGPoint(x: x, y: y)),
        ]
    }

    /// Where everything is, in points from the window's top-left corner —
    /// the same way round as the page's own coordinates, so the two can be
    /// laid side by side.
    func windowReport() -> [String: Any] {
        guard let window else { return ["window": false] }
        let height = window.frame.height
        func box(_ rect: CGRect) -> [Double] {
            let values: [CGFloat] = [rect.minX, height - rect.maxY, rect.width, rect.height]
            return values.map { Double(($0 * 10).rounded()) / 10 }
        }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
            .map { box($0.convert($0.bounds, to: nil)) }
        return [
            "frame": [window.frame.width, window.frame.height],
            "fullSizeContent": window.styleMask.contains(.fullSizeContentView),
            "fullScreen": window.styleMask.contains(.fullScreen),
            "titlebarTransparent": window.titlebarAppearsTransparent,
            "titleHidden": window.titleVisibility == .hidden,
            "toolbar": window.toolbar != nil,
            "contentLayout": box(window.contentLayoutRect),
            "webView": box(convert(bounds, to: nil)),
            "safeArea": [safeAreaInsets.top, safeAreaInsets.left, safeAreaInsets.bottom, safeAreaInsets.right],
            "buttons": buttons,
            "visible": window.occlusionState.contains(.visible),
            "key": window.isKeyWindow,
            "identifier": window.identifier?.rawValue ?? "",
            "opaque": window.isOpaque,
            "firstResponder": String(describing: type(of: window.firstResponder as Any)),
            "firstResponderIsPage": window.firstResponder === self,
            "appearance": effectiveAppearance.name.rawValue,
            "dragRegions": dragRegions.map { [$0.minX, $0.minY, $0.width, $0.height] },
            "solidRegions": solidRegions.count,
        ]
    }
}
#endif

/// Serves the page's files to the web view.
///
/// A scheme of our own rather than `file://`, which gives every file its own
/// origin and so refuses the page its own scripts.
final class WebAssets: NSObject, WKURLSchemeHandler {
    static let scheme = "cadence-ui"
    static let indexURL = URL(string: "\(scheme)://app/index.html")!

    /// `CADENCE_WEB_DIR` points at the source folder while working on the
    /// page, so an edit is a reload rather than a build.
    static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["CADENCE_WEB_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
            .appendingPathComponent("WebUI", isDirectory: true)
    }()

    static func file(at path: String) -> (data: Data, type: String)? {
        var name = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if name.isEmpty { name = "index.html" }
        // Nothing outside the folder, however the path is spelled.
        guard !name.split(separator: "/").contains(".."), !name.contains("\\") else { return nil }
        let url = root.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (data, mimeType(for: url.pathExtension))
    }

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "json": "application/json"
        default: "application/octet-stream"
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let file = WebAssets.file(at: url.path) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": file.type,
                "Content-Length": "\(file.data.count)",
                "Cache-Control": "no-store",
            ]
        )!
        task.didReceive(response)
        task.didReceive(file.data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
