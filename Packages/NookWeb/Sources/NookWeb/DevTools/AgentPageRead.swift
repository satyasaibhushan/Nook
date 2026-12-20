// Licensed under GPL-3.0. See LICENSE.

import WebKit

public struct AgentPageRead: Sendable {
    public let url: String
    public let title: String
    public let text: String
    public let truncated: Bool

    public enum Failure: Error {
        case invalidSelector
        case noMatch
        case unavailable
    }

    @MainActor
    public static func read(_ view: WKWebView, selector: String?, limit: Int) async throws -> Self {
        let result = try await view.callAsyncJavaScript(
            #"""
            let element;
            try {
                element = selector ? document.querySelector(selector) : document.body;
            } catch {
                return {error: "invalidSelector"};
            }
            if (!element) return {error: "noMatch"};
            const text = element.innerText ?? "";
            let end = Math.min(text.length, limit);
            // Keep surrogate pairs intact when cutting at the UTF-16 boundary.
            if (end < text.length && /[\uD800-\uDBFF]/.test(text.charAt(end - 1))) end--;
            return {
                url: document.URL.slice(0, 4096),
                title: document.title.slice(0, 512),
                text: text.slice(0, end),
                truncated: end < text.length
            };
            """#,
            arguments: ["selector": selector ?? "", "limit": limit],
            in: nil, contentWorld: .defaultClient
        )
        guard let payload = result as? [String: Any] else { throw Failure.unavailable }
        switch payload["error"] as? String {
        case "invalidSelector": throw Failure.invalidSelector
        case "noMatch": throw Failure.noMatch
        default: break
        }
        guard let url = payload["url"] as? String, let title = payload["title"] as? String,
              let text = payload["text"] as? String, let truncated = payload["truncated"] as? Bool else {
            throw Failure.unavailable
        }
        return Self(url: url, title: title, text: text, truncated: truncated)
    }
}
