// Licensed under GPL-3.0. See LICENSE.
//
//  SiteNotificationChoiceCheck.swift
//  Nook
//
//  A site's notification answer: which site it applies to, that it is still there after the
//  store is saved and read back, and which origins a new web process is told are allowed.
//  NookSettings has no test target, so this compiles the shipped source directly:
//
//    swiftc Packages/NookSettings/Sources/NookSettings/SitePermission.swift \
//           Packages/NookSettings/Checks/SiteNotificationChoiceCheck.swift -o /tmp/site-notification-check && /tmp/site-notification-check
//

import Foundation

@main
struct SiteNotificationChoiceCheck {
    static func main() {
        var sites: [String: SitePermissionRecord] = [:]

        // A site nobody answered for is asked, and no web process is told anything.
        precondition(sites.notifications(for: "mail.example.com") == .ask && sites.notifications(for: nil) == .ask)
        precondition(sites.notificationOrigins.isEmpty)

        // An answer is kept for the host, with or without www and in any case, and for no other host.
        sites.update("www.Mail.Example.com") { $0.notifications = .allow }
        precondition(sites.notifications(for: "mail.example.com") == .allow)
        precondition(sites.notifications(for: "WWW.MAIL.EXAMPLE.COM") == .allow)
        precondition(sites.notifications(for: "example.com") == .ask && sites.notifications(for: "docs.example.com") == .ask)

        // A new web process starts with the allowed sites only, under both spellings of the host.
        sites.update("chat.test") { $0.notifications = .block }
        sites.update("video.test") { $0.autoplay = .never }
        precondition(sites.notifications(for: "chat.test") == .block)
        precondition(sites.notificationOrigins == ["https://mail.example.com", "https://www.mail.example.com"])

        // The answer survives a relaunch: it is in what is saved, and read back from it.
        let saved = try! JSONEncoder().encode(sites)
        let read = try! JSONDecoder().decode([String: SitePermissionRecord].self, from: saved)
        precondition(read == sites && read.notificationOrigins == sites.notificationOrigins)
        // A build without the answer still reads the record, and what it saved reads as no answer.
        let older = try! JSONDecoder().decode([String: OldRecord].self, from: saved)
        precondition(older["mail.example.com"]?.host == "mail.example.com")
        let fromOlder = try! JSONDecoder().decode([String: SitePermissionRecord].self, from: try! JSONEncoder().encode(older))
        precondition(fromOlder.notifications(for: "mail.example.com") == .ask)

        // The answer stays until it is changed; back to Ask drops a record that holds nothing else.
        sites.update("mail.example.com") { $0.policies[.camera] = .allow }
        sites.update("mail.example.com") { $0.notifications = nil }
        precondition(sites["mail.example.com"]?.policies[.camera] == .allow && sites.notificationOrigins.isEmpty)
        sites.update("chat.test") { $0.notifications = nil }
        precondition(sites["chat.test"] == nil)

        print("SiteNotificationChoiceCheck passed")
    }
}

/// The record as a build without the notification answer wrote it.
private struct OldRecord: Codable {
    var host: String
    var policies: [SitePermission: SitePermissionPolicy]
}
