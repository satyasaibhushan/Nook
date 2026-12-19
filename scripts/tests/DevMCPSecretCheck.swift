// Licensed under GPL-3.0. See LICENSE.
//
// swiftc -parse-as-library Nook/Managers/DevMCPServer/DevMCPSecret.swift scripts/tests/DevMCPSecretCheck.swift -o /tmp/secretcheck && /tmp/secretcheck

import Foundation
import WebKit

@MainActor
private final class Fixture: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                         configuration: WKWebViewConfiguration())
    private var loaded: CheckedContinuation<Void, Never>?

    func load(_ html: String) async {
        await withCheckedContinuation {
            loaded = $0
            view.navigationDelegate = self
            view.loadHTMLString(html, baseURL: URL(string: "https://ats.example.test/login")!)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }
}

@main
struct DevMCPSecretCheck {
    @MainActor
    static func main() async throws {
        let origin = ATSSecretOrigin("https://ats.example.test", originOnly: true)!
        precondition(origin.service == "job-prep-ats:ats.example.test")
        precondition(ATSSecretOrigin("https://ATS.EXAMPLE.TEST:443") == origin)
        precondition(ATSSecretOrigin("https://other.example.test") != origin)
        for unsafe in ["http://ats.example.test", "https://ats.example.test:444", "https://user@ats.example.test",
                       "https://ats.example.test.", "https://127.0.0.1", "https://ats.example.test/path",
                       "https://ats.example.test?q=1", "https://ats.example.test#two"] {
            precondition(ATSSecretOrigin(unsafe, originOnly: true) == nil)
        }

        let fixture = Fixture()
        let html = """
        <form onsubmit="window.submitted = true; return false">
          <input id="password" type="password" oninput="window.inputSeen = true">
          <input id="hidden" type="password" style="opacity:0">
          <input id="plain" type="text">
          <input id="disabled" type="password" disabled>
        </form>
        """
        await fixture.load(html)
        let account = "test@example.test"
        let noLookup: ATSSecretFill.Source = { _, _ in fatalError("Invalid targets must not reach the source") }
        for selector in ["#hidden", "#plain", "#disabled", "input", "#missing", "["] {
            let error = await ATSSecretFill.run(origin: origin, account: account, selector: selector, view: fixture.view,
                                                isCurrent: { true }, beforeWrite: {}, source: noLookup)
            precondition(error != nil)
        }
        let otherOrigin = ATSSecretOrigin("https://other.example.test")!
        let wrongOrigin = await ATSSecretFill.run(origin: otherOrigin, account: account, selector: "#password",
                                                   view: fixture.view, isCurrent: { true }, beforeWrite: {}, source: noLookup)
        precondition(wrongOrigin != nil)

        let wrongField = await ATSSecretFill.run(origin: origin, account: account, selector: "#password",
                                                 view: fixture.view, isCurrent: { true }, beforeWrite: {}, source: { _, _ in
            _ = try? await fixture.view.evaluateJavaScript(
                "document.querySelector('#password').replaceWith(document.querySelector('#password').cloneNode())")
            return "synthetic-only"
        })
        precondition(wrongField != nil)
        let remainedEmpty = try await fixture.view.evaluateJavaScript("document.querySelector('#password').value === ''")
        precondition(remainedEmpty as? Bool == true)

        let navigated = await ATSSecretFill.run(origin: origin, account: account, selector: "#password",
                                                view: fixture.view, isCurrent: { true }, beforeWrite: {}, source: { _, _ in
            await fixture.load(html)
            return "synthetic-only"
        })
        precondition(navigated != nil)

        var capturePaused = false
        let filled = await ATSSecretFill.run(origin: origin, account: account, selector: "#password",
                                              view: fixture.view, isCurrent: { true }, beforeWrite: { capturePaused = true },
                                              source: { requested, name in
            precondition(requested.service == origin.service && name == account)
            return "synthetic-only"
        })
        precondition(filled == nil && capturePaused)
        let successful = try await fixture.view.evaluateJavaScript(
            "document.querySelector('#password').value === 'synthetic-only' && window.inputSeen === true && !window.submitted")
        precondition(successful as? Bool == true)
        print("Dev MCP secret checks passed")
    }
}
