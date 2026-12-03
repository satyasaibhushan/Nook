// Licensed under GPL-3.0. See LICENSE.
//
//  WebNotifications+macOS.swift
//  NookWeb
//
//  A site's notification permission inside each web process. WebKit keeps the answer only in
//  the process that asked, so every new process would report the site as undecided again. The
//  stored answers reach a process through WebKit's notification provider, which is C API only,
//  so nothing here is set up when this WebKit lacks one of the calls.
//

#if os(macOS)
import WebKit

public final class WebNotifications {
    public static let shared = WebNotifications()

    fileprivate typealias Ref = UnsafeRawPointer
    fileprivate struct Calls {
        let manager: @convention(c) (Ref) -> Ref?
        let setProvider: @convention(c) (Ref, Ref) -> Void
        let didUpdatePolicy: @convention(c) (Ref, Ref, Bool) -> Void
        let origin: @convention(c) (Ref) -> Ref
        let string: @convention(c) (CFString) -> Ref
        let boolean: @convention(c) (Bool) -> Ref
        let dictionary: @convention(c) () -> Ref
        let setItem: @convention(c) (Ref, Ref, Ref) -> Bool
        let release: @convention(c) (Ref) -> Void

        init?() {
            let webKit = dlopen(nil, RTLD_LAZY)
            func call<T>(_ name: String) -> T? { dlsym(webKit, name).map { unsafeBitCast($0, to: T.self) } }
            guard let manager: @convention(c) (Ref) -> Ref? = call("WKContextGetNotificationManager"),
                  let setProvider: @convention(c) (Ref, Ref) -> Void = call("WKNotificationManagerSetProvider"),
                  let didUpdatePolicy: @convention(c) (Ref, Ref, Bool) -> Void = call("WKNotificationManagerProviderDidUpdateNotificationPolicy"),
                  let origin: @convention(c) (Ref) -> Ref = call("WKSecurityOriginCreateFromString"),
                  let string: @convention(c) (CFString) -> Ref = call("WKStringCreateWithCFString"),
                  let boolean: @convention(c) (Bool) -> Ref = call("WKBooleanCreate"),
                  let dictionary: @convention(c) () -> Ref = call("WKMutableDictionaryCreate"),
                  let setItem: @convention(c) (Ref, Ref, Ref) -> Bool = call("WKDictionarySetItem"),
                  let release: @convention(c) (Ref) -> Void = call("WKRelease")
            else { return nil }
            self.manager = manager
            self.setProvider = setProvider
            self.didUpdatePolicy = didUpdatePolicy
            self.origin = origin
            self.string = string
            self.boolean = boolean
            self.dictionary = dictionary
            self.setItem = setItem
            self.release = release
        }
    }

    private var calls: Calls?
    private var manager: UnsafeRawPointer?
    /// The origins the person allowed, as WebKit writes one: "https://example.com".
    private var allowedOrigins: () -> [String] = { [] }

    /// Makes this the notification provider of `pool`, a WKContextRef, before it starts a process.
    func attach(to pool: NSObject) {
        guard manager == nil, let calls = Calls(),
              let manager = calls.manager(Unmanaged.passUnretained(pool).toOpaque())
        else { return }
        self.calls = calls
        self.manager = manager
        // WKNotificationProviderV0, which WebKit copies: a version and a client pointer, both
        // zero, then seven callbacks. The sixth returns the permissions a new process starts with.
        var provider = [UnsafeRawPointer?](repeating: nil, count: 9)
        provider[7] = unsafeBitCast(permissionsForNewProcess, to: UnsafeRawPointer.self)
        provider.withUnsafeBytes { calls.setProvider(manager, $0.baseAddress!) }
    }

    /// Where the stored answers are read from. A process started before this call got none, so
    /// the answers are sent to the ones already running.
    public func use(allowedOrigins: @escaping () -> [String]) {
        self.allowedOrigins = allowedOrigins
        allowedOrigins().forEach { update($0, allowed: true) }
    }

    /// Tells every running web process the person's answer for `origin`. The page that asked
    /// hears it from WebKit; this reaches the others, among them the spare process WebKit keeps
    /// warm for the next page.
    public func update(_ origin: String, allowed: Bool) {
        guard let calls, let manager else { return }
        let text = calls.string(origin as CFString)
        let securityOrigin = calls.origin(text)
        calls.didUpdatePolicy(manager, securityOrigin, allowed)
        calls.release(securityOrigin)
        calls.release(text)
    }

    /// A WKDictionary of origin to allowed, which WebKit takes ownership of. Only allowed sites
    /// are listed: a process that is told "blocked" reports the site as undecided all the same.
    fileprivate func permissions() -> UnsafeRawPointer? {
        guard let calls else { return nil }
        let permissions = calls.dictionary()
        let allowed = calls.boolean(true)
        for origin in allowedOrigins() {
            let key = calls.string(origin as CFString)
            _ = calls.setItem(permissions, key, allowed)
            calls.release(key)
        }
        calls.release(allowed)
        return permissions
    }
}

private let permissionsForNewProcess: @convention(c) (UnsafeRawPointer?) -> UnsafeRawPointer? = { _ in
    WebNotifications.shared.permissions()
}
#endif
