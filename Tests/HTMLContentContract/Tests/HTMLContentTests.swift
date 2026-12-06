import XCTest
import SwiftUI
@preconcurrency import WebKit
@testable import HTMLContentContract

@MainActor
final class HTMLContentTests: XCTestCase {
    final class PendingImage: NSObject, WKURLSchemeHandler {
        var requests = 0
        var tasks: [WKURLSchemeTask] = []
        func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) { requests += 1; tasks.append(urlSchemeTask) }
        func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
    }

    func testTextExpandsBeforeSlowImageFinishesAndHeightChangesDoNotReload() async throws {
        var height: CGFloat = 100
        let binding = Binding<CGFloat>(get: { height }, set: { height = $0 })
        let html = "<img src='slow-image://fixture/first.jpg'>" + String(repeating: "<p>Design Philosophy and Specifications</p>", count: 50)
        let parent = HTMLContentWebView(html: html, contentHeight: binding)
        let coordinator = parent.makeCoordinator()
        let handler = PendingImage()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: "slow-image")
        let view = HTMLContentWebView.makeWebView(coordinator: coordinator, configuration: config)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 100)
        controller.view.addSubview(view)
        coordinator.load(html: html, into: view)
        for _ in 0..<800 where height <= 100 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThan(height, 1000, "Text must be visible while the image is still pending")
        XCTAssertGreaterThan(handler.requests, 0)
        XCTAssertTrue(view.isLoading, "The fixture intentionally never completes the image")
        XCTAssertEqual(coordinator.loadCount, 1)
        view.frame.size.height = height
        coordinator.load(html: html, into: view) // SwiftUI's height-triggered update
        XCTAssertEqual(coordinator.loadCount, 1)
        let body = try await view.evaluateJavaScript("document.body.innerText") as? String
        XCTAssertTrue(body?.contains("Design Philosophy and Specifications") == true)
        let beforeGrowth = height
        _ = try await view.evaluateJavaScript("document.getElementById('ka-content-root').insertAdjacentHTML('beforeend', '<div style=\"height:1000px\">Late image area</div>')")
        for _ in 0..<100 where height <= beforeGrowth { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThan(height, beforeGrowth + 900, "Late-loading image size changes must resize the document")
        coordinator.load(html: html, into: view)
        XCTAssertEqual(coordinator.loadCount, 1)
        coordinator.load(html: "<p>New short content</p>", into: view)
        for _ in 0..<400 where height >= 100 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(coordinator.loadCount, 2)
        XCTAssertLessThan(height, 100, "Changing to shorter content must shrink the frame")
        let textBottom = try await view.evaluateJavaScript("document.querySelector('p').getBoundingClientRect().bottom") as! Double
        XCTAssertLessThanOrEqual(textBottom, Double(height), "Reported height must contain the last paragraph including collapsed margins")
        let wideHTML = "<div style='width:480px'>" + String(repeating: "https://example.com/long-unbroken-url", count: 8) + "</div>"
        coordinator.load(html: wideHTML, into: view)
        for _ in 0..<100 {
            if (try? await view.evaluateJavaScript("document.body.innerText.includes('long-unbroken-url')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let wideContentLoaded = try await view.evaluateJavaScript("document.body.innerText.includes('long-unbroken-url')") as! Bool
        XCTAssertTrue(wideContentLoaded, "Width must be measured on the new fixed-width content, not the previous document")
        let documentWidth = try await view.evaluateJavaScript("document.documentElement.scrollWidth") as! Double
        XCTAssertLessThanOrEqual(documentWidth, 390, "Imported fixed-width wrappers and long URLs must fit the viewport")
        view.stopLoading()
        window.isHidden = true
    }
}
