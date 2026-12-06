@preconcurrency import WebKit
import SwiftUI

// MARK: - RichTextEditorView

/// A SwiftUI view wrapping WKWebView that provides rich-text (HTML) editing.
///
/// It loads `rich-text-editor.html` from the app bundle, injects the initial
/// HTML content via `window.setHTML(...)`, and receives updated HTML back
/// through a WKScriptMessageHandler.  The view auto-expands its height to
/// fit content so it works naturally inside a SwiftUI `Form`/`List`.
struct RichTextEditorView: UIViewRepresentable {

    @Binding var html: String

    // Minimum rendered height (matches the old TextEditor frame)
    var minHeight: CGFloat = 200

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {

        var parent: RichTextEditorView
        /// The WebView we manage — kept weak to avoid retain cycles.
        weak var webView: WKWebView?
        /// Tracks whether the initial HTML has been injected.
        var isLoaded = false
        /// Pending HTML to inject once the page finishes loading.
        var pendingHTML: String?

        init(_ parent: RichTextEditorView) {
            self.parent = parent
        }

        // MARK: WKScriptMessageHandler

        nonisolated func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            Task { @MainActor in
                switch message.name {
                case "contentChanged":
                    if let html = message.body as? String {
                        self.parent.html = html
                    }
                case "editorHeight":
                    if let raw = message.body as? Double {
                        let newHeight = max(self.parent.minHeight, CGFloat(raw) + 24)
                        if let wv = self.webView {
                            wv.invalidateIntrinsicContentSize()
                            // Notify the hosting SwiftUI hierarchy that layout changed
                            (wv as UIView).setNeedsLayout()
                            _ = newHeight  // height is handled via intrinsicContentSize override
                        }
                        // Store for intrinsic size
                        self.lastReportedHeight = newHeight
                        self.webView?.invalidateIntrinsicContentSize()
                    }
                default:
                    break
                }
            }
        }

        var lastReportedHeight: CGFloat = 200

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            if let html = pendingHTML {
                injectHTML(html, into: webView)
                pendingHTML = nil
            }
        }

        func injectHTML(_ html: String, into webView: WKWebView) {
            // Escape backtick and backslash so we can embed inside a template literal
            let safe = html
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
                .replacingOccurrences(of: "$", with: "\\$")
            let js = "window.setHTML(`\(safe)`);"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - UIViewRepresentable

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(
            context.coordinator, name: "contentChanged"
        )
        config.userContentController.add(
            context.coordinator, name: "editorHeight"
        )
        // Allow inline media (needed for images in content)
        config.allowsInlineMediaPlayback = true

        let webView = AutoHeightWebView(minHeight: minHeight, coordinator: context.coordinator)

        // Appearance
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false   // parent Form scrolls
        webView.scrollView.bounces = false

        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView

        // Load the HTML file from the bundle.
        // Works in both SPM (Bundle.module) and Xcode project (Bundle.main) builds.
        let bundle: Bundle
        #if SWIFT_PACKAGE
        bundle = Bundle.module
        #else
        bundle = Bundle.main
        #endif
        if let htmlURL = bundle.url(forResource: "rich-text-editor", withExtension: "html") {
            webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
            context.coordinator.pendingHTML = html
        }

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.isLoaded else {
            // Page not ready yet; queue the content
            coordinator.pendingHTML = html
            return
        }
        // Only push content into the WebView if it changed externally
        // (e.g. parent resets the binding).  We compare against what JS last posted.
        // To avoid an update loop we rely on the fact that JS debounces its posts:
        // if the parent's binding value equals what we last received, skip the inject.
        if html != coordinator.parent.html {
            coordinator.injectHTML(html, into: webView)
        }
    }
}

// MARK: - AutoHeightWebView

/// A WKWebView subclass that reports its intrinsic size based on the
/// HTML content height so SwiftUI can size the frame correctly.
private final class AutoHeightWebView: WKWebView {

    private let minHeight: CGFloat
    private weak var coordinator: RichTextEditorView.Coordinator?

    init(minHeight: CGFloat, coordinator: RichTextEditorView.Coordinator) {
        self.minHeight = minHeight
        self.coordinator = coordinator

        // Build the configuration here — we can't call super.init then set config
        let config = WKWebViewConfiguration()
        config.userContentController.add(coordinator, name: "contentChanged")
        config.userContentController.add(coordinator, name: "editorHeight")
        config.allowsInlineMediaPlayback = true

        super.init(frame: .zero, configuration: config)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var intrinsicContentSize: CGSize {
        let height = coordinator?.lastReportedHeight ?? minHeight
        return CGSize(width: UIView.noIntrinsicMetric, height: max(minHeight, height))
    }
}

struct HTMLContentView: View {
    let html: String
    @State private var contentHeight: CGFloat = 100

    var body: some View {
        HTMLContentWebView(html: html, contentHeight: $contentHeight)
            .frame(height: contentHeight)
    }
}

struct HTMLContentWebView: UIViewRepresentable {
    let html: String
    @Binding var contentHeight: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        return Self.makeWebView(coordinator: context.coordinator)
    }

    static func makeWebView(coordinator: Coordinator, configuration: WKWebViewConfiguration = WKWebViewConfiguration()) -> WKWebView {
        let config = configuration
        config.userContentController.add(coordinator, name: "contentHeight")
        config.userContentController.addUserScript(WKUserScript(source: heightReporter, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.navigationDelegate = coordinator
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.load(html: html, into: webView)
    }

    static func document(html: String) -> String {
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0">
        <style>
            * { margin: 0; padding: 0; box-sizing: border-box; }
            body {
                font-family: -apple-system, BlinkMacSystemFont, sans-serif;
                font-size: 16px;
                line-height: 1.6;
                color: #1a1a1a;
                padding: 0;
                -webkit-text-size-adjust: 100%;
                word-break: break-word;
                overflow-wrap: anywhere;
            }
            @media (prefers-color-scheme: dark) {
                body { color: #e5e5e5; }
                h1, h2, h3 { color: #ffffff; }
                details { background: rgba(255,255,255,0.06); border-color: rgba(255,255,255,0.12); }
            }
            h1 { font-size: 24px; font-weight: 700; margin: 24px 0 12px 0; }
            h2 { font-size: 20px; font-weight: 700; margin: 24px 0 12px 0; }
            h3 { font-size: 17px; font-weight: 600; margin: 20px 0 8px 0; }
            #ka-content-root { display: flow-root; }
            #ka-content-root :is(div, figure, img, iframe, video) { max-width: 100% !important; }
            p { margin: 8px 0; }
            ul, ol { margin: 8px 0; padding-left: 24px; }
            li { margin: 4px 0; }
            blockquote {
                margin: 12px 0;
                padding: 10px 14px;
                border-left: 3px solid #0a84ff;
                background: rgba(10,132,255,0.08);
                border-radius: 0 8px 8px 0;
            }
            img { max-width: 100%; height: auto; border-radius: 8px; margin: 8px 0; display: block; }
            a { color: #0a84ff; text-decoration: underline; }
            details {
                margin: 12px 0;
                border: 1px solid rgba(60,60,67,0.18);
                border-radius: 12px;
                background: rgba(120,120,128,0.08);
                overflow: hidden;
            }
            summary {
                cursor: pointer;
                padding: 12px 14px;
                font-weight: 600;
                list-style-position: inside;
            }
            details > :not(summary) {
                padding: 0 14px 14px;
            }
        </style>
        </head>
        <body><div id="ka-content-root">\(html)</div></body>
        </html>
        """

    }

    // Installed at DOM-ready, not didFinish: slow third-party images must not
    // keep the complete text clipped to the initial 100-point frame.
    static let heightReporter = """
    (() => {
        const root = document.getElementById('ka-content-root');
        if (!root) return;
        let lastHeight = 0;
        let pending = false;
        const postHeight = () => {
            pending = false;
            // Measuring content, not the viewport, also allows content to shrink.
            const height = Math.ceil(Math.max(root.scrollHeight, root.getBoundingClientRect().height));
            if (height > 0 && height !== lastHeight) {
                lastHeight = height;
                window.webkit.messageHandlers.contentHeight.postMessage(height);
            }
        };
        const schedule = () => {
            if (!pending) { pending = true; requestAnimationFrame(postHeight); }
        };
        new ResizeObserver(schedule).observe(root);
        window.addEventListener('resize', schedule);
        root.addEventListener('load', schedule, true);
        root.addEventListener('error', schedule, true);
        root.addEventListener('toggle', schedule, true);
        // Defer images below the viewport; the first height report exposes text
        // immediately and later image/expand events resize without navigation.
        root.querySelectorAll('img').forEach((img, index) => {
            img.decoding = 'async';
            if (index > 0) img.loading = 'lazy';
        });
        postHeight();
    })();
    """

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: HTMLContentWebView
        private(set) var loadedHTML: String?
        private(set) var loadCount = 0
        init(parent: HTMLContentWebView) { self.parent = parent }

        func load(html: String, into webView: WKWebView) {
            // A height update re-enters updateUIView. Reload only new content,
            // otherwise every image/resize notification starts the page again.
            guard loadedHTML != html else { return }
            loadedHTML = html
            loadCount += 1
            webView.loadHTMLString(HTMLContentWebView.document(html: html), baseURL: URL(string: "https://keyatlas.io"))
        }

        nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            Task { @MainActor in
                guard message.name == "contentHeight", let number = message.body as? NSNumber else { return }
                let height = number.doubleValue
                guard height.isFinite, height > 0 else { return }
                let next = CGFloat(height)
                guard abs(self.parent.contentHeight - next) > 0.5 else { return }
                self.parent.contentHeight = next
            }
        }
    }
}
