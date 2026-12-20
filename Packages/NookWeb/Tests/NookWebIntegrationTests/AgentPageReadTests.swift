// Licensed under GPL-3.0. See LICENSE.

import Testing
import WebKit
import NookWeb

@MainActor
struct AgentPageReadTests {
    @Test func readsJobFixturesWithLocalFilteringAndProjection() async throws {
        let open = try await load("""
            <title>Platform Engineer</title>
            <nav>Careers</nav>
            <main><h1>Platform Engineer</h1><p>Applications open</p>
            <p hidden>Internal draft</p></main>
            """)
        let closed = try await load("""
            <title>Data Engineer</title>
            <main><h1>Data Engineer</h1><p>Applications closed</p></main>
            """)
        var openTitles: [String] = []
        for view in [open, closed] {
            let page = try await AgentPageRead.read(view, selector: "main", limit: 4000)
            #expect(!page.text.contains("Careers"))
            #expect(!page.text.contains("Internal draft"))
            if page.text.contains("Applications open") {
                openTitles.append(page.title)
            }
        }
        #expect(openTitles == ["Platform Engineer"])
    }

    @Test func capsTextAndReportsSelectorErrors() async throws {
        let view = try await load("<main>A🏠B</main>")
        let page = try await AgentPageRead.read(view, selector: nil, limit: 2)
        #expect(page.text == "A")
        #expect(page.truncated)
        let complete = try await AgentPageRead.read(view, selector: "main", limit: 4)
        #expect(complete.text == "A🏠B")
        #expect(!complete.truncated)
        await #expect(throws: AgentPageRead.Failure.invalidSelector) {
            try await AgentPageRead.read(view, selector: "[", limit: 20)
        }
        await #expect(throws: AgentPageRead.Failure.noMatch) {
            try await AgentPageRead.read(view, selector: "aside", limit: 20)
        }
    }

    private func load(_ html: String) async throws -> WKWebView {
        let view = WKWebView()
        let navigation = try #require(view.loadHTMLString(html, baseURL: nil))
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            if !view.isLoading, view.url != nil { return view }
            try await Task.sleep(for: .milliseconds(10))
        }
        withExtendedLifetime(navigation) {}
        Issue.record("Timed out loading HTML fixture")
        throw AgentPageRead.Failure.unavailable
    }
}
