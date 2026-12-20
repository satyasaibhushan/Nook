// Licensed under GPL-3.0. See LICENSE.

import Foundation
import Network
import Testing
import WebKit
@testable import NookWeb

@MainActor
struct AgentFrameInspectionTests {
    @Test func reportsCommittedOriginsAcrossRedirectsAndDropsRemovedFrames() async throws {
        let embedded = try await FrameTestOrigin { _ in
            "<p>Frame fixture</p>"
        }
        let top = try await FrameTestOrigin { path in
            if path.hasPrefix("/blank") { return "<p>New top document</p>" }
            return """
                <iframe id="remote" src="/redirect?fixture=private"></iframe>
                <iframe id="local" src="/blank"></iframe>
                <iframe id="opaque" sandbox="allow-scripts" src="/blank"></iframe>
                """
        } redirect: { path in
            path.hasPrefix("/redirect") ? "\(embedded.origin)/frame?fixture=private" : nil
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        let inspection = AgentFrameInspection(webView: view)
        defer { withExtendedLifetime((top, embedded)) {} }

        view.load(URLRequest(url: try #require(URL(string: top.origin))))
        let initial = try await waitForInventory(inspection, in: view) {
            $0.frames.count == 3
        }
        #expect(initial.frames.filter { $0.relationship == .crossOrigin }.map(\.origin) == [embedded.origin])
        #expect(initial.frames.filter { $0.relationship == .sameOrigin }.map(\.origin) == [top.origin])
        #expect(initial.frames.filter { $0.relationship == .opaque }.map(\.origin) == [nil])
        #expect(!initial.truncated)

        let canReadRemote = try await view.callAsyncJavaScript(
            "return document.getElementById('remote').contentDocument !== null;", contentWorld: .page)
        #expect(canReadRemote as? Bool == false)

        _ = try await view.callAsyncJavaScript(
            "document.getElementById('remote').src = '/blank?replacement';", contentWorld: .page)
        _ = try await waitForInventory(inspection, in: view) {
            $0.frames.count == 3 && $0.frames.filter { $0.relationship == .sameOrigin }.count == 2
        }

        _ = try await view.callAsyncJavaScript(
            "document.getElementById('remote').remove();", contentWorld: .page)
        _ = try await waitForInventory(inspection, in: view) { $0.frames.count == 2 }

        view.load(URLRequest(url: try #require(URL(string: top.origin + "/blank"))))
        _ = try await waitForInventory(inspection, in: view) { $0.frames.isEmpty }

        let staleView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        #expect(await inspection.inventory(in: staleView) == nil)
    }

    private func waitForInventory(_ inspection: AgentFrameInspection, in view: WKWebView,
                                  matching: (AgentFrameInspection.Inventory) -> Bool) async throws
        -> AgentFrameInspection.Inventory {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let inventory = await inspection.inventory(in: view), matching(inventory) {
                return inventory
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw FrameTestError.inventoryTimedOut
    }
}

private enum FrameTestError: Error {
    case missingPort
    case inventoryTimedOut
}

private final class FrameTestOrigin: Sendable {
    let origin: String
    private let listener: NWListener

    init(body: @escaping @Sendable (String) -> String,
         redirect: @escaping @Sendable (String) -> String? = { _ in nil }) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "NookWeb.FrameTestOrigin")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first
                let request = path.map(String.init) ?? "/"
                let payload: String
                let response: String
                if let location = redirect(request) {
                    payload = ""
                    response = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\n"
                } else {
                    payload = body(request)
                    response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(payload.utf8.count)\r\n"
                }
                let bytes = Data((response + "Connection: close\r\n\r\n" + payload).utf8)
                connection.send(content: bytes, completion: .contentProcessed { _ in connection.cancel() })
            }
        }

        let port = try await withCheckedThrowingContinuation { (ready: CheckedContinuation<UInt16, Error>) in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    listener?.stateUpdateHandler = nil
                    if let port = listener?.port {
                        ready.resume(returning: port.rawValue)
                    } else {
                        ready.resume(throwing: FrameTestError.missingPort)
                    }
                case .failed(let error):
                    listener?.stateUpdateHandler = nil
                    ready.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        origin = "http://127.0.0.1:\(port)"
    }

    deinit { listener.cancel() }
}
