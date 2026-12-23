// Licensed under GPL-3.0. See LICENSE.
//
//  WebNotifications+macOS.swift
//  NookWeb
//
//  A site's notification permission inside each web process, and the notifications its pages
//  post. WebKit keeps the answer only in the process that asked, so every new process would
//  report the site as undecided again, and it shows nothing itself. Both go through WebKit's
//  notification provider, which is C API only, so nothing here is set up when this WebKit lacks
//  one of the calls.
//

#if os(macOS)
@preconcurrency import UserNotifications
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
        let didShow: @convention(c) (Ref, UInt64) -> Void
        let didClick: @convention(c) (Ref, UInt64) -> Void
        let id: @convention(c) (Ref) -> UInt64
        let title: @convention(c) (Ref) -> Ref
        let body: @convention(c) (Ref) -> Ref
        let originOfNotification: @convention(c) (Ref) -> Ref
        let host: @convention(c) (Ref) -> Ref
        let copyString: @convention(c) (CFAllocator?, Ref) -> Unmanaged<CFString>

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
                  let release: @convention(c) (Ref) -> Void = call("WKRelease"),
                  let didShow: @convention(c) (Ref, UInt64) -> Void = call("WKNotificationManagerProviderDidShowNotification"),
                  let didClick: @convention(c) (Ref, UInt64) -> Void = call("WKNotificationManagerProviderDidClickNotification"),
                  let id: @convention(c) (Ref) -> UInt64 = call("WKNotificationGetID"),
                  let title: @convention(c) (Ref) -> Ref = call("WKNotificationCopyTitle"),
                  let body: @convention(c) (Ref) -> Ref = call("WKNotificationCopyBody"),
                  let originOfNotification: @convention(c) (Ref) -> Ref = call("WKNotificationGetSecurityOrigin"),
                  let host: @convention(c) (Ref) -> Ref = call("WKSecurityOriginCopyHost"),
                  let copyString: @convention(c) (CFAllocator?, Ref) -> Unmanaged<CFString> = call("WKStringCopyCFString")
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
            self.didShow = didShow
            self.didClick = didClick
            self.id = id
            self.title = title
            self.body = body
            self.originOfNotification = originOfNotification
            self.host = host
            self.copyString = copyString
        }

        /// Takes over a WKString the caller owns.
        func text(_ string: Ref) -> String {
            defer { release(string) }
            return copyString(nil, string).takeRetainedValue() as String
        }
    }

    private var calls: Calls?
    private var manager: UnsafeRawPointer?
    /// The origins the person allowed, as WebKit writes one: "https://example.com".
    private var allowedOrigins: () -> [String] = { [] }
    private var isAllowed: (_ host: String) -> Bool = { _ in false }
    private var isMuted: (_ host: String) -> Bool = { _ in false }
    /// WebKit numbers notifications from one again at each launch, so one left in Notification
    /// Center by an earlier launch must not pass for one of this launch's.
    private let launchPrefix = WebNotifications.identifierPrefix + UUID().uuidString + "\n"
    /// How a page's notification is told apart in Notification Center.
    public static let identifierPrefix = "web-notification\n"

    /// Makes this the notification provider of `pool`, a WKContextRef, before it starts a process.
    func attach(to pool: NSObject) {
        guard manager == nil, let calls = Calls(),
              let manager = calls.manager(Unmanaged.passUnretained(pool).toOpaque())
        else { return }
        self.calls = calls
        self.manager = manager
        // WKNotificationProviderV0, which WebKit copies: a version and a client pointer, both
        // zero, then seven callbacks. The first shows a notification and the sixth returns the
        // permissions a new process starts with.
        var provider = [UnsafeRawPointer?](repeating: nil, count: 9)
        provider[2] = unsafeBitCast(showNotification, to: UnsafeRawPointer.self)
        provider[7] = unsafeBitCast(permissionsForNewProcess, to: UnsafeRawPointer.self)
        provider.withUnsafeBytes { calls.setProvider(manager, $0.baseAddress!) }
    }

    /// Where the stored answers are read from. A process started before this call got none, so
    /// the answers are sent to the ones already running.
    /// `isMuted` says whether the person muted the site's tabs, which silences its notifications.
    public func use(allowedOrigins: @escaping () -> [String], isAllowed: @escaping (_ host: String) -> Bool,
                    isMuted: @escaping (_ host: String) -> Bool) {
        self.allowedOrigins = allowedOrigins
        self.isAllowed = isAllowed
        self.isMuted = isMuted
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

    /// Posts a page's notification to Notification Center, under the site's name.
    fileprivate func show(_ notification: UnsafeRawPointer) {
        guard let calls else { return }
        let id = calls.id(notification)
        let host = calls.text(calls.host(calls.originOfNotification(notification)))
        // The person may have blocked the site since this page's process was told it is allowed.
        guard isAllowed(host) else { return }
        let content = UNMutableNotificationContent()
        content.title = calls.text(calls.title(notification))
        content.subtitle = host
        content.body = calls.text(calls.body(notification))
        content.sound = isMuted(host) ? nil : .default
        let request = UNNotificationRequest(identifier: launchPrefix + String(id), content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(request) { error in
                guard error == nil else { return }
                DispatchQueue.main.async { WebNotifications.shared.shown(id) }
            }
        }
    }

    /// The page's `onshow` waits for this.
    private func shown(_ id: UInt64) {
        if let calls, let manager { calls.didShow(manager, id) }
    }

    /// The person clicked the notification with `identifier`. If a page of this launch posted
    /// it, the page's `onclick` runs.
    public func clicked(_ identifier: String) {
        guard identifier.hasPrefix(launchPrefix), let id = UInt64(identifier.dropFirst(launchPrefix.count)),
              let calls, let manager
        else { return }
        calls.didClick(manager, id)
    }
}

private let showNotification: @convention(c) (UnsafeRawPointer?, UnsafeRawPointer, UnsafeRawPointer?) -> Void = { _, notification, _ in
    WebNotifications.shared.show(notification)
}

private let permissionsForNewProcess: @convention(c) (UnsafeRawPointer?) -> UnsafeRawPointer? = { _ in
    WebNotifications.shared.permissions()
}
#endif
