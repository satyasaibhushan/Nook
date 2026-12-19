// Licensed under GPL-3.0. See LICENSE.

import Foundation
import Security
import WebKit

struct ATSSecretOrigin: Equatable {
    let host: String
    var serialized: String { "https://\(host)" }
    var service: String { "job-prep-ats:\(host)" }

    init?(_ value: String, originOnly: Bool = false) {
        guard let url = URLComponents(string: value),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.encodedHost?.lowercased(), host.count <= 253,
              host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }) else { return nil }
        // The vault keys by DNS hostname. Reject aliases, IP literals and nondefault ports.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.last?.first?.isLetter == true,
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" }) else { return nil }
        if originOnly {
            guard url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil else { return nil }
        }
        self.host = host
    }
}

enum ATSSecretFill {
    typealias Source = @Sendable (ATSSecretOrigin, String) async -> String?

    static func validAccount(_ account: String) -> Bool {
        let parts = account.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } &&
            account.utf8.count <= 254 && account.utf8.allSatisfy { (33...126).contains($0) }
    }

    static let keychain: Source = { origin, account in
        // Authorization of a legacy Keychain item can require macOS UI. Keep the lookup
        // off the main actor and revalidate the page after it completes.
        await Task.detached {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: origin.service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data, let secret = String(data: data, encoding: .utf8),
                  !secret.isEmpty else { return nil as String? }
            return secret
        }.value
    }

    // Both invocations run in a private WebKit world, in the main frame. The second
    // requires the same live document and field and repeats the checks in the same turn
    // as the write. Neither invocation returns a DOM value or echoes a script exception.
    static let script = """
    const saved = globalThis.__nookATSFill;
    delete globalThis.__nookATSFill;
    if (Date.now() >= deadline || window.top !== window ||
        location.origin !== origin || document.readyState !== "complete") return false;

    let field;
    try {
        const matches = document.querySelectorAll(selector);
        if (matches.length !== 1) return false;
        field = matches[0];
    } catch (_) {
        return false;
    }
    if (!(field instanceof HTMLInputElement) || field.ownerDocument !== document ||
        !field.isConnected || field.type !== "password" || field.readOnly ||
        field.matches(":disabled") || field.closest("[inert]") || field.value !== "") return false;
    for (let node = field; node; node = node.parentElement) {
        const style = getComputedStyle(node);
        if (style.display === "none" || style.visibility !== "visible" ||
            Number(style.opacity) === 0 || style.contentVisibility === "hidden") return false;
    }
    const rect = field.getBoundingClientRect();
    const left = Math.max(0, rect.left), right = Math.min(innerWidth, rect.right);
    const top = Math.max(0, rect.top), bottom = Math.min(innerHeight, rect.bottom);
    if (right <= left || bottom <= top ||
        document.elementFromPoint((left + right) / 2, (top + bottom) / 2) !== field) return false;

    if (secret === null) {
        globalThis.__nookATSFill = { token, document, field, url: location.href };
        return true;
    }
    if (!saved || saved.token !== token || saved.document !== document ||
        saved.field !== field || saved.url !== location.href) return false;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(field, secret);
    if (field.value !== secret) {
        field.value = "";
        return false;
    }
    field.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
    return true;
    """

    @MainActor
    static func run(
        origin: ATSSecretOrigin, account: String, selector: String, view: WKWebView,
        isCurrent: () -> Bool, beforeWrite: () -> Void, source: Source = keychain
    ) async -> String? {
        guard validAccount(account), !selector.isEmpty, selector.utf8.count <= 1024 else {
            return "Pass an account email and a CSS selector for one password field."
        }
        guard isCurrent(), let url = view.url, ATSSecretOrigin(url.absoluteString) == origin else {
            return "The loaded tab must match the requested HTTPS origin exactly."
        }
        let world = WKContentWorld.world(name: "NookATSSecretFill")
        // WebKit calls cannot be cancelled once sent. Expire the write before the
        // MCP tool's 30-second timeout even if the WebKit process stalls.
        let deadline = Date().addingTimeInterval(25)
        var args: [String: Any] = [
            "token": UUID().uuidString, "origin": origin.serialized,
            "deadline": deadline.timeIntervalSince1970 * 1000,
            "selector": selector, "secret": NSNull()
        ]
        func invoke(_ args: [String: Any]) async -> Bool {
            (try? await view.callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: world)) as? Bool == true
        }
        guard await invoke(args) else { return "Select one empty, visible, editable password field in the main document." }
        guard !Task.isCancelled, isCurrent(), view.url == url else { return "The tab navigated during the fill." }
        guard let secret = await source(origin, account), !secret.isEmpty else {
            return "No usable Job-Prep ATS Keychain entry for this origin and account."
        }
        guard !Task.isCancelled, isCurrent(), view.url == url else { return "The tab navigated during the fill." }
        guard Date() < deadline else { return "The fill expired before it could write." }
        beforeWrite()
        args["secret"] = secret
        guard await invoke(args) else { return "The original password field could not be filled." }
        return nil
    }
}
