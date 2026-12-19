// Licensed under GPL-3.0. See LICENSE.
import Foundation
import Testing
import WebKit
@testable import NookBlocker

@MainActor
struct ConnectivityExceptionTests {
    @Test func gmailConnectivityExceptionCompilesAndOnlyMatchesTheProbe() async throws {
        let exceptions = ContentRuleListCompiler.gmailConnectivityExceptions
        let filters = try exceptions.map { exception in
            let trigger = try #require(exception["trigger"] as? [String: Any])
            let pattern = try #require(trigger["url-filter"] as? String)
            let options: NSRegularExpression.Options = trigger["url-filter-is-case-sensitive"] as? Bool == true
                ? [] : [.caseInsensitive]
            return try NSRegularExpression(pattern: pattern, options: options)
        }
        func matches(_ url: String) -> Bool {
            filters.contains { $0.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil }
        }

        #expect(matches("https://mail.google.com/generate_204"))
        #expect(matches("https://mail.google.com/generate_204?zx=123"))
        #expect(!matches("https://mail.google.com/generate_204/other"))
        #expect(!matches("https://mail.google.com/generate_204_extra"))
        #expect(!matches("https://mail.google.com.example.com/generate_204"))
        #expect(!matches("https://www.google.com/generate_204"))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try #require(WKContentRuleListStore(url: directory))
        let entries = RustContentBlockingConverter.convert(rules: ["/generate_204?$image"]).entries
        #expect(!entries.isEmpty)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: entries + exceptions), as: UTF8.self)
        _ = try await store.compileContentRuleList(forIdentifier: "gmail-connectivity", encodedContentRuleList: json)
    }
}
