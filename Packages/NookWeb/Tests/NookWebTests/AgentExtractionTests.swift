// Licensed under GPL-3.0. See LICENSE.
import Foundation
import Testing
import WebKit
@testable import NookWeb

@MainActor
struct AgentExtractionTests {
    private func extract(_ operation: String, request: [String: Any], from view: WKWebView) async throws -> [String: Any] {
        let output = try await view.callAsyncJavaScript(
            DevPickerScript.source + "\n" + AgentExtractionScript.source,
            arguments: ["operation": operation, "request": request, "token": UUID().uuidString],
            in: nil, contentWorld: DevPickerScript.world
        )
        return try #require(output as? [String: Any])
    }

    @Test func reportsFormValidityAndRedactsSensitiveFieldsAcrossBoundaries() async throws {
        let view = WKWebView()
        _ = try await view.callAsyncJavaScript("""
        document.body.innerHTML = '<iframe></iframe>';
        const doc = document.querySelector('iframe').contentDocument;
        const host = doc.body.appendChild(doc.createElement('div'));
        host.attachShadow({mode: 'open'}).innerHTML = `
          <form><label>Email <input type=email required></label>
          <input type=password value=private aria-label=private>
          <select><option value=private>Public choice</option></select>
          <button>Continue</button></form>`;
        """, arguments: [:], in: nil, contentWorld: .page)
        let result = try await extract("inspect_form", request: [:], from: view)
        let forms = try #require(result["forms"] as? [[String: Any]])
        let form = try #require(forms.first)
        let fields = try #require(form["fields"] as? [[String: Any]])
        #expect(fields.count == 3)
        #expect(fields.first?["label"] as? String == "Email")
        #expect(fields.first?["missing"] as? Bool == true)
        #expect(fields.first?["ref"] is String)
        #expect(fields.first?["errors"] as? [String] == ["valueMissing"])
        #expect(form["ready"] as? Bool == false)
        #expect(!String(describing: result).contains("private"))
    }

    @Test func extractsVirtualRowsAndRestoresScroll() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        _ = try await view.callAsyncJavaScript("""
        document.body.innerHTML = `
          <div id="list" style="height:100px;overflow:auto">
            <div style="height:1000px">
              <div class="row"><a href="https://example.com/item?token=private">0</a></div>
              <div class="row"><a href="https://example.com/static">Static</a></div>
            </div>
          </div>`;
        const list = document.querySelector('#list');
        list.addEventListener('scroll', () => {
          list.querySelector('a').textContent = String(Math.floor(list.scrollTop / 50));
        });
        """, arguments: [:], in: nil, contentWorld: .page)
        let result = try await extract("query_rows", request: [
            "selector": "#list", "rowSelector": ".row", "limit": 10,
            "fields": [["name": "link", "selector": "a", "href": true],
                       ["name": "missing", "selector": ".absent"]],
            "scroll": ["steps": 3, "waitMs": 100],
        ], from: view)
        let rows = try #require(result["rows"] as? [[String: Any]])
        #expect(rows.count > 2)
        #expect(rows.filter { ($0["link"] as? [String: Any])?["text"] as? String == "Static" }.count == 1)
        #expect(rows.first?["missing"] is NSNull)
        #expect((rows.first?["link"] as? [String: Any])?["href"] as? String == "https://example.com/item")
        let restored = try await view.evaluateJavaScript("document.querySelector('#list').scrollTop")
        #expect(restored as? Int == 0)
    }
}
