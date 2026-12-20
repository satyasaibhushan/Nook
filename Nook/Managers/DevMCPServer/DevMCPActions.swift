// Licensed under GPL-3.0. See LICENSE.
//
//  DevMCPActions.swift
//  Nook
//
//  What an agent does to a page: click, fill, press, upload. Each answers with what followed the action
//  (a navigation, a new tab, a dialog, console errors, the outline's change), so the agent knows
//  whether it worked without a second call.
//

import Foundation
import UniformTypeIdentifiers
import NookWeb

extension DevMCPServer {
    static let withinProperty = [
        "type": "string", "description": "Limit targeting to the descendants of a unique CSS selector or snapshot ref.",
    ]

    static let actionTools: [AIToolDefinition] = [
        AIToolDefinition(
            name: "fill",
            description: "Type value into a text field, text area or contenteditable (ref from snapshot, or selector across same-origin frames and open shadow roots), replacing what it holds unless append: true. A select gets the option with that value or label. submit: true presses Enter afterwards. Answers with what followed, as clickElement does.",
            parameters: ["type": "object", "properties": [
                "ref": ["type": "string"], "selector": ["type": "string"],
                "value": ["type": "string"], "append": ["type": "boolean"], "submit": ["type": "boolean"],
                "within": withinProperty, "dialogs": dialogsProperty,
            ], "required": ["value"]]
        ),
        AIToolDefinition(
            name: "press",
            description: "Press a key at the element with ref or selector (focused first) or the focused one, including in same-origin frames and open shadow roots: Enter, Tab, Escape, Backspace, Delete, Space, ArrowUp/Down/Left/Right, Home, End, PageUp, PageDown or one character, with Shift+, Control+, Alt+ or Meta+ in front (Meta+a selects all). The page gets keydown, keypress and keyup; unless it prevents the keydown, the key does what it does in a browser (Enter submits a form or follows a link, Tab moves focus). Answers with what followed, as clickElement does.",
            parameters: ["type": "object", "properties": [
                "key": ["type": "string"], "ref": ["type": "string"], "selector": ["type": "string"],
                "within": withinProperty, "dialogs": dialogsProperty,
            ], "required": ["key"]]
        ),
        AIToolDefinition(
            name: "uploadFile",
            description: "Attach local files to a file input. paths lists their absolute paths; ref, selector or text names the <input type=\"file\"> (a hidden one works), its label, or an element holding just that input. Use frame to look up an input inside a same-origin iframe. Targets can also be reached directly by ref in nested same-origin frames and open shadow roots. The file chooser the input opens is answered with the files, so the page gets the files and the input and change events a person's pick gives it. When the page makes its input only on a click (an Upload button), name that control and pass click: true: it is clicked and the chooser it opens takes the files. Answers with the files attached and what followed, as clickElement does.",
            parameters: ["type": "object", "properties": [
                "paths": ["type": "array", "items": ["type": "string"],
                          "description": "Absolute paths of the files; more than one only for an input that takes several."],
                "ref": ["type": "string"], "selector": ["type": "string"], "text": ["type": "string"],
                "frame": ["type": "string", "description": "CSS selector of an accessible same-origin iframe, including a nested iframe. Use with a file input, label or container."],
                "click": ["type": "boolean", "description": "The element is not the input but the control that opens the file chooser: click it."],
                "force": ["type": "boolean", "description": "With click: click from script even when the control is hidden or covered."],
                "within": withinProperty, "dialogs": dialogsProperty,
            ], "required": ["paths"]]
        ),
        AIToolDefinition(
            name: "chooseOption",
            description: "Click an option in an open accessible combobox or listbox. Name the widget by ref or selector and pass exact option text or optionRef. Ambiguous text returns candidate refs.",
            parameters: ["type": "object", "properties": [
                "ref": ["type": "string"], "selector": ["type": "string"], "within": withinProperty,
                "option": ["type": "string"], "optionRef": ["type": "string"], "dialogs": dialogsProperty,
            ]]
        ),
    ]

    static let checkTools: [AIToolDefinition] = [
        AIToolDefinition(
            name: "expect",
            description: "Wait until the selected tab meets every condition given, rechecking on page changes and periodically, then answer PASS, or FAIL with the actual values when timeout seconds (default 5, at most 20) pass first. url and title: the page's. state, text, value, count: of the element with ref or selector (the page body for text when neither is given; count includes matches in same-origin frames and open shadow roots). state: visible, hidden (also when absent), attached, detached, enabled, disabled, checked, unchecked, focused or filled. For passwords, cards and one-time codes use state filled. Value checks are unavailable for sensitive fields. Texts match when they contain the expected one, or equal it with exact: true.",
            parameters: ["type": "object", "properties": [
                "url": ["type": "string"], "title": ["type": "string"],
                "ref": ["type": "string"], "selector": ["type": "string"],
                "state": ["type": "string", "enum": ["visible", "hidden", "attached", "detached", "enabled", "disabled", "checked", "unchecked", "focused", "filled"]],
                "text": ["type": "string"], "value": ["type": "string"], "count": ["type": "integer"],
                "exact": ["type": "boolean"], "timeout": ["type": "number"],
            ]]
        ),
        AIToolDefinition(
            name: "viewport",
            description: "Render this connection's tabs at width x height CSS pixels at 100% zoom, for responsive layouts; reset: true follows the window again. A window showing the Agent space keeps its own size. The user agent stays a desktop one.",
            parameters: ["type": "object", "properties": [
                "width": ["type": "integer"], "height": ["type": "integer"], "reset": ["type": "boolean"],
            ]]
        ),
    ]

    static let dialogsProperty: [String: Any] = [
        "type": "string", "enum": ["accept", "dismiss"],
        "description": "How to answer a confirm or prompt the action opens (default dismiss). Alerts are always closed. Either way the report lists them.",
    ]

    /// clickElement's arguments over this server, on top of the chat's selector and text.
    static let clickProperties: [String: Any] = [
        "ref": ["type": "string", "description": "The element's ref from snapshot. Preferred over selector and text."],
        "within": withinProperty,
        "force": ["type": "boolean", "description": "Click from script even when the element is hidden or covered."],
        "dialogs": dialogsProperty,
    ]
    static let clickDescription = "Click an element (ref from snapshot, a CSS selector, or its visible text) in the page, same-origin frames and open shadow roots with a real mouse click at its centre, scrolled into view. Reports hidden, disabled or covered targets and where a missed click landed when known. Use force: true for a scripted click. Answers with what followed: navigation and title, new tabs, dialogs, console errors, and the outline's change when the page was snapshotted before."

    /// Runs `name` on `session` and reports what followed.
    func runAction(_ name: String, _ args: [String: Any], session: PageSession, caller: AgentCaller,
                   tabs: TabsController) async throws -> [String: Any] {
        let start = ActionStart(session: session, tabs: tabs.agentTabs(of: caller))
        session.agentAcceptsDialogs = args["dialogs"] as? String == "accept"
        defer { session.agentAcceptsDialogs = false }
        let spec = Self.targetSpec(args)
        if args["within"] != nil, spec["within"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            throw ActionError("Pass a nonempty scope ref or selector.")
        }
        let did: String
        switch name {
        case "fillField":
            guard !session.guardsCommits, let label = args["label"] as? String,
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let value = args["text"] as? String else {
                throw ActionError("Pass a field label and text on an unguarded tab.")
            }
            var field = ["label": label]
            field["within"] = spec["within"]
            did = try await fill(session, spec: field, ["value": value])
        case "fill": did = try await fill(session, spec: spec, args)
        case "press": did = try await press(session, spec: spec, key: args["key"] as? String ?? "")
        case "chooseOption": did = try await chooseOption(session, spec: spec, args)
        case "uploadFile": did = try await upload(session, spec: spec, args)
        case "clickElement": did = try await click(session, spec: spec, force: args["force"] as? Bool == true)
        default:
            guard let gesture = PageSession.AgentGesture(rawValue: name), let ref = spec["ref"] else {
                throw ActionError("Pass a current element ref for this gesture.")
            }
            try await session.agentGesture(gesture, ref: ref, destinationRef: args["destinationRef"] as? String)
            did = "WebKit confirmed \(gesture.rawValue) on the selected tab."
        }
        let report = await actionReport(session, since: start, tabs: tabs, caller: caller)
        return text(([did] + report).joined(separator: "\n"))
    }

    private func click(_ session: PageSession, spec: [String: String], force: Bool) async throws -> String {
        // WebKit can leave a script evaluation pending while the page is busy.
        guard let result: Result<String, Error> = await withTimeout(2, operation: {
            do { return .success(try await session.agentClick(spec, force: force)) }
            catch { return .failure(error) }
        }) else {
            throw ActionError("The page did not answer the click within 2s. Check the page and open tabs before retrying.")
        }
        return try result.get()
    }

    static func targetSpec(_ args: [String: Any]) -> [String: String] {
        var spec: [String: String] = [:]
        for key in ["ref", "selector", "text", "within"] {
            if let v = args[key] as? String, !v.isEmpty { spec[key] = v }
        }
        return spec
    }

    // MARK: Fill

    func fill(_ session: PageSession, spec: [String: String], _ args: [String: Any],
              sequenceID: String? = nil, check: (() throws -> Void)? = nil) async throws -> String {
        guard spec["ref"] != nil || spec["selector"] != nil || spec["label"] != nil else { throw ActionError("Pass ref or selector.") }
        guard let value = args["value"] as? String else { throw ActionError("Pass value.") }
        let append = args["append"] as? Bool == true
        let sequenceArgument: Any = sequenceID.map { $0 as Any } ?? NSNull()
        guard let field = try await session.agentInputScript("return __nookAgent.focusField(spec, append, value, sequenceID)",
                                                        arguments: ["spec": spec, "append": append, "value": value,
                                                                    "sequenceID": sequenceArgument]) as? [String: Any],
              let element = field["element"] as? String, let ref = field["ref"] as? String else {
            throw ActionError("Could not focus the field.")
        }
        try check?()
        var did: String
        if field["select"] as? Bool == true {
            let retained = try await session.agentInputScript("return await __nookAgent.selectOption(ref, value, sequenceID)",
                arguments: ["ref": ref, "value": value, "sequenceID": sequenceArgument]) as? Bool
            guard retained == true else { throw ActionError("Could not verify the selected option.") }
            did = "Selected the option in \(element)."
        } else {
            if sequenceID == nil, field["focused"] as? Bool == true {
                if value.isEmpty {
                    if !append { try session.agentEditCommand("deleteBackward:") }
                } else {
                    try session.agentInsertText(value)
                }
            }
            let typed = try await session.agentInputScript("return await __nookAgent.finishFill(ref, sequenceID)", arguments: ["ref": ref, "sequenceID": sequenceArgument]) as? Bool
            guard let typed else { throw ActionError("Could not verify the field edit.") }
            did = typed ? "Filled \(element)." : "Filled \(element) from script: typing did not reach it."
        }
        if args["submit"] as? Bool == true {
            var submitTarget = ["ref": ref]
            submitTarget["within"] = spec["within"]
            did += " " + (try await press(session, spec: submitTarget, key: "Enter"))
        }
        return did
    }

    private func chooseOption(_ session: PageSession, spec: [String: String], _ args: [String: Any]) async throws -> String {
        let option = args["option"] as? String ?? ""
        let optionRef = args["optionRef"] as? String ?? ""
        guard option.isEmpty != optionRef.isEmpty else { throw ActionError("Pass exactly one of option or optionRef.") }
        var target = spec
        target["choiceText"] = option
        target["choiceRef"] = optionRef
        return try await click(session, spec: target, force: false)
    }

    // MARK: Upload

    private func upload(_ session: PageSession, spec: [String: String], _ args: [String: Any]) async throws -> String {
        let files = try DevMCPFiles.uploads(args["paths"])
        guard !spec.isEmpty else { throw ActionError("Pass ref, selector or text.") }
        let frame = args["frame"] as? String ?? ""
        let clickControl = args["click"] as? Bool == true
        if clickControl && !frame.isEmpty {
            throw ActionError("With frame, name the file input, its label or its container and omit click: true.")
        }
        // Arm the chooser only after validating what the request can target.
        guard session.agentFileChooser == nil else {
            throw ActionError("This tab is already waiting for an upload chooser.")
        }
        var taken: [URL]?
        func armChooser() throws {
            try session.requireAgentControl()
            guard session.agentFileChooser == nil else {
                throw ActionError("This tab is already waiting for an upload chooser.")
            }
            session.agentFileChooser = { multiple in
                let answer = multiple ? files : Array(files.prefix(1))
                taken = answer
                return answer
            }
        }
        func chooserAnswered(within seconds: Double) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while taken == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            return taken != nil
        }

        if clickControl {
            try armChooser()
            defer { if taken == nil { session.agentFileChooser = nil } }
            let clicked = try await click(session, spec: spec, force: args["force"] as? Bool == true)
            guard try await chooserAnswered(within: 5), let taken else {
                throw ActionError("\(clicked) No file chooser opened within 5s, so nothing was attached.")
            }
            let left = files.count - taken.count
            return "\(clicked) Its file chooser took \(taken.map(\.lastPathComponent).joined(separator: ", "))"
                + (left > 0 ? "; it takes one file, so \(left) were left out." : ".")
        }

        guard let target = try await session.agentInputScript("return __nookAgent.fileInput(spec, frame)", arguments: ["spec": spec, "frame": frame]) as? [String: Any],
              let element = target["element"] as? String else {
            throw ActionError("Could not find the element.")
        }
        guard let ref = target["ref"] as? String else {
            throw ActionError("\(element) is not a file input. Name the <input type=\"file\">, its label or an element holding just that input, or pass click: true when clicking this element opens the file chooser.")
        }
        if files.count > 1, target["multiple"] as? Bool != true {
            throw ActionError("\(element) takes one file; \(files.count) were passed.")
        }
        try armChooser()
        var chooserArmed = true
        defer { if chooserArmed && taken == nil { session.agentFileChooser = nil } }
        _ = try await session.agentInputScript("__nookAgent.clickFileInput(ref)", arguments: ["ref": ref])
        var how = ""
        if try await !chooserAnswered(within: 2) {
            // The page kept the click from opening a chooser: hand the input the bytes instead.
            session.agentFileChooser = nil
            chooserArmed = false
            let payload: [[String: Any]] = try files.map {
                let modified = try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date()
                return ["name": $0.lastPathComponent, "base64": try Data(contentsOf: $0).base64EncodedString(),
                        "type": UTType(filenameExtension: $0.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
                        "modified": (modified.timeIntervalSince1970 * 1000).rounded()]
            }
            _ = try await session.agentInputScript("__nookAgent.setFiles(ref, files)", arguments: ["ref": ref, "files": payload])
            how = " from script (the input opened no file chooser)"
        }

        // WebKit hands the page the chooser's files a moment after the answer. A page that
        // navigates on the change has no input left to read; the names passed stand in.
        var attached: [String: Any]?
        let deadline = ContinuousClock.now + .seconds(1)
        repeat {
            attached = (try? await session.agentScript("return __nookAgent.attachedFiles()")) as? [String: Any]
            if attached == nil || attached?["changed"] as? Bool == true || attached?["stale"] as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        guard let attached else {
            return "Attached \(files.map(\.lastPathComponent).joined(separator: ", ")) to \(element)\(how)."
        }
        if attached["stale"] as? Bool == true {
            throw ActionError("The file input left the page before the attachment could be confirmed. Take a new snapshot before retrying.")
        }
        let held = (attached["files"] as? [[String: Any]] ?? []).map {
            "\($0["name"] as? String ?? "") (\(($0["type"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "no type"), \(($0["size"] as? NSNumber)?.intValue ?? 0) bytes)"
        }
        let changed = attached["changed"] as? Bool == true
        guard !held.isEmpty else {
            throw ActionError("\(element) holds no file after the upload\(how)\(changed ? ", though its change event fired" : " and no change event fired").")
        }
        let event = changed ? "The change event fired."
            : attached["same"] as? Bool == true ? "It already held the same files, so no change event fired."
            : "The change event did not fire."
        return "Attached \(held.joined(separator: ", ")) to \(element)\(how). \(event)"
    }

    // MARK: Press

    private func press(_ session: PageSession, spec: [String: String], key combo: String) async throws -> String {
        guard let (key, mods) = Self.parseKey(combo) else {
            throw ActionError("Unknown key \(combo). Use Enter, Tab, Escape, Backspace, Delete, Space, arrows, Home, End, PageUp, PageDown or one character, with Shift+, Control+, Alt+ or Meta+ in front.")
        }
        let down = try await session.agentInputScript("return __nookAgent.keyDown(spec, key, mods)",
                                                 arguments: ["spec": spec, "key": key, "mods": mods]) as? [String: Any] ?? [:]
        if let command = down["command"] as? String { try session.agentEditCommand(command) }
        if let typed = down["text"] as? String { try session.agentInsertText(typed) }
        // The key may have started a navigation; the old page then has no keyup to see.
        _ = try? await session.agentInputScript("__nookAgent.keyUp(key, mods)", arguments: ["key": key, "mods": mods])
        var did = "Pressed \(combo) at \(down["target"] as? String ?? "the page")"
        if down["prevented"] as? Bool == true { did += "; the page handled it itself" }
        if let focused = down["focused"] as? String { did += "; focus moved to \(focused)" }
        return did + "."
    }

    /// "Shift+Tab" as the DOM key name and modifier flags; nil for a key it does not know.
    static func parseKey(_ combo: String) -> (String, [String: Bool])? {
        var parts = combo.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "+" itself, alone or after modifiers ("Shift++").
        if parts.count >= 2, parts.last == "", parts[parts.count - 2] == "" { parts.removeLast(2); parts.append("+") }
        guard let last = parts.popLast(), !last.isEmpty else { return nil }
        var mods = ["shift": false, "control": false, "alt": false, "meta": false]
        for part in parts {
            switch part.lowercased() {
            case "shift": mods["shift"] = true
            case "control", "ctrl": mods["control"] = true
            case "alt", "option", "opt": mods["alt"] = true
            case "meta", "cmd", "command": mods["meta"] = true
            default: return nil
            }
        }
        if last.count == 1 { return (last, mods) }
        let names = ["enter": "Enter", "return": "Enter", "tab": "Tab", "escape": "Escape", "esc": "Escape",
                     "backspace": "Backspace", "delete": "Delete", "space": " ", "arrowup": "ArrowUp", "up": "ArrowUp",
                     "arrowdown": "ArrowDown", "down": "ArrowDown", "arrowleft": "ArrowLeft", "left": "ArrowLeft",
                     "arrowright": "ArrowRight", "right": "ArrowRight", "home": "Home", "end": "End",
                     "pageup": "PageUp", "pagedown": "PageDown"]
        return names[last.lowercased()].map { ($0, mods) }
    }

    // MARK: Expect

    func expect(_ args: [String: Any], session: PageSession, sequenceID: String? = nil,
                check: (() throws -> Void)? = nil) async -> [String: Any] {
        let exact = args["exact"] as? Bool == true
        let spec = Self.targetSpec(args.filter { $0.key != "text" })
        let state = args["state"] as? String
        let count = (args["count"] as? NSNumber).map(\.intValue)
        let wantText = args["text"] as? String, wantValue = args["value"] as? String
        let wantURL = args["url"] as? String, wantTitle = args["title"] as? String
        guard wantURL != nil || wantTitle != nil || state != nil || wantText != nil || wantValue != nil || count != nil else {
            return text("Pass at least one of url, title, state, text, value or count.", error: true)
        }
        if (state != nil || wantValue != nil) && spec.isEmpty {
            return text("state and value need ref or selector.", error: true)
        }
        if count != nil && spec["selector"] == nil { return text("count needs selector.", error: true) }
        let timeout = min(max((args["timeout"] as? NSNumber)?.doubleValue ?? 5, 0), 20)
        let probes = state != nil || wantText != nil || wantValue != nil || count != nil

        func matches(_ actual: String?, _ wanted: String) -> Bool {
            guard let actual else { return false }
            return exact ? actual.trimmingCharacters(in: .whitespacesAndNewlines) == wanted : actual.contains(wanted)
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        var failures: [String] = []
        repeat {
            if Task.isCancelled { return text("Expectation cancelled.", error: true) }
            do { try check?() }
            catch { return text("Sequence page changed.", error: true) }
            let observation = session.agentObservation
            let cursor = observation?.cursor
            failures = []
            let url = session.webView?.url?.absoluteString ?? session.url.absoluteString
            let title = session.webView?.title ?? session.title
            if let wantURL, !matches(url, wantURL) { failures.append("url is \(url)") }
            if let wantTitle, !matches(title, wantTitle) { failures.append("title is \"\(title)\"") }
            if probes {
                // Throws while a navigation swaps the document; the next round reads the new one.
                let probeBody = sequenceID == nil ? "return __nookAgent.probe(spec)"
                    : "__nookSequence.preflight(spec, 'expect', sequenceID); return __nookAgent.probe(spec)"
                var probeArgs: [String: Any] = ["spec": spec]
                if let sequenceID { probeArgs["sequenceID"] = sequenceID }
                let probe = (try? await session.agentScript(probeBody, arguments: probeArgs)) as? [String: Any]
                if sequenceID != nil, probe == nil { return text("Sequence target unavailable.", error: true) }
                if let probe {
                    if wantValue != nil, probe["sensitive"] as? Bool == true {
                        return text("Cannot check a sensitive value. Use state: filled.", error: true)
                    }
                    failures += Self.probeFailures(probe, state: state, text: wantText, value: wantValue, count: count, matches: matches)
                } else {
                    failures.append("the page could not be read (loading)")
                }
            }
            if failures.isEmpty { break }
            let now = ContinuousClock.now
            guard now < deadline else { break }
            if let observation, let cursor {
                _ = await observation.wait(after: cursor, until: min(deadline, now + .milliseconds(250)))
            } else {
                try? await ContinuousClock().sleep(until: min(deadline, now + .milliseconds(100)))
            }
        } while ContinuousClock.now < deadline
        let wanted = [wantURL.map { "url \(exact ? "=" : "contains") \($0)" }, wantTitle.map { "title \(exact ? "=" : "contains") \"\($0)\"" },
                      state.map { "\(spec.values.first ?? "") \($0)" }, wantText.map { "text \(exact ? "=" : "contains") \"\($0)\"" },
                      wantValue.map { _ in "value matches" }, count.map { "count = \($0)" }].compactMap { $0 }
        if failures.isEmpty { return text("PASS: " + wanted.joined(separator: "; ")) }
        return text("FAIL after \(timeout.formatted())s, wanted \(wanted.joined(separator: "; ")):\n" + failures.joined(separator: "\n"), error: true)
    }

    private static func probeFailures(_ p: [String: Any], state: String?, text: String?, value: String?, count: Int?,
                                      matches: (String?, String) -> Bool) -> [String] {
        let found = p["count"] as? Int ?? 0
        let element = p["element"] as? String ?? "the element"
        var out: [String] = []
        if let count, found != count { out.append("\(found) elements match") }
        if let state {
            let flag: (String) -> Bool = { p[$0] as? Bool == true }
            let ok: Bool
            switch state {
            case "visible": ok = flag("visible")
            case "hidden": ok = !flag("visible")
            case "attached": ok = found > 0
            case "detached": ok = found == 0
            case "enabled": ok = found > 0 && flag("enabled")
            case "disabled": ok = found > 0 && !flag("enabled")
            case "filled": ok = flag("filled")
            case "checked": ok = flag("checked")
            case "unchecked": ok = found > 0 && !flag("checked")
            default: ok = flag("focused")
            }
            if !ok { out.append(found == 0 ? "no element matches" : "\(element) is not \(state)") }
        }
        if let text, !matches(p["text"] as? String, text) {
            out.append(found == 0 ? "no element matches" : "text is \"\(String((p["text"] as? String ?? "").prefix(300)))\"")
        }
        if let value, !matches(p["value"] as? String, value) {
            out.append(found == 0 ? "no element matches" : "value is \((p["value"] as? String).map { "\"\($0)\"" } ?? "none")")
        }
        if !out.isEmpty, let hint = p["boundaryHelp"] as? String { out.append(hint) }
        return Array(NSOrderedSet(array: out)) as? [String] ?? out
    }

    // MARK: Report

    struct ActionStart {
        let url: String
        let navigation: UUID
        let tabs: [UUID]
        let console: Int
        let dialogs: Int
        let observationCursor: String?

        @MainActor init(session: PageSession, tabs: [UUID]) {
            url = session.webView?.url?.absoluteString ?? session.url.absoluteString
            navigation = session.loadingNavigationID
            self.tabs = tabs
            console = session.devCapture?.console.lastSeq ?? 0
            dialogs = session.agentDialogCount
            observationCursor = session.agentObservation?.cursor
        }
    }

    /// What followed an action: waits for a load it started, then lists the changes.
    private func actionReport(_ session: PageSession, since start: ActionStart, tabs: TabsController,
                              caller: AgentCaller) async -> [String] {
        let done = await session.waitForLoad(timeout: .seconds(10), startGrace: .milliseconds(300))
        let navigated = session.loadingNavigationID != start.navigation
        let url = session.webView?.url?.absoluteString ?? session.url.absoluteString
        var lines: [String] = []
        if !done {
            lines.append("Still loading after 10s: \(url). Call wait_for_load.")
        } else if navigated, let failure = Self.failedLoad(session) {
            lines.append(failure)
        } else if navigated || url != start.url {
            lines.append("\(url == start.url ? "Reloaded" : "Navigated to") \(url) | \(session.webView?.title ?? session.title)")
        }
        let order = tabs.agentTabs(of: caller)
        for (index, id) in order.enumerated() where !start.tabs.contains(id) {
            let opened = tabs.session(for: id)?.webView?.url?.absoluteString ?? tabs.session(for: id)?.url.absoluteString ?? ""
            let current = tabs.agentCurrentTab(of: caller) == id ? ", now the current tab" : ""
            lines.append("Opened tab \(index)\(current): \(opened)")
        }
        for dialog in session.agentDialogs where dialog.seq > start.dialogs {
            lines.append("Dialog \(dialog.text)")
        }
        if let capture = session.devCapture {
            let errors = capture.console.since(navigated ? 0 : start.console).filter(\.isError)
            for e in errors.prefix(3) { lines.append("Console \(e.level): \(e.message.prefix(300))") }
            if errors.count > 3 { lines.append("…and \(errors.count - 3) more console errors") }
        }
        // The outline's change, when the agent snapshotted this page before and it stayed.
        let key = "\(session.itemID)|\(url)|"
        if !navigated, url == start.url, let previous = snapshots[key],
           let outline = await withTimeout(1, operation: {
               try? await session.agentOutline("", maxDepth: 12, maxNodes: 300)
           }) ?? nil {
            snapshots[key] = outline
            let diff = outline.changes(since: previous).split(separator: "\n")
            if diff.count > 1 {
                lines += diff.prefix(41).map(String.init)
                if diff.count > 41 { lines.append("…\(diff.count - 41) more changed lines; call snapshot for the rest") }
            }
        }
        if let cursor = start.observationCursor, let observation = session.agentObservation {
            let read = observation.read(since: cursor)
            let kinds = AgentObservationEvent.Kind.allCases.filter { !$0.rawValue.hasPrefix("navigation") }
            let summaries = kinds.compactMap { kind -> String? in
                let count = read.events.reduce(0) { $0 + ($1.changes[kind] ?? 0) }
                return count > 0 ? "\(kind.rawValue) ×\(count)" : nil
            }
            if !summaries.isEmpty { lines.append("Observed " + summaries.joined(separator: ", ")) }
            if !summaries.isEmpty || read.status != .current {
                lines.append("Read observations with observe and cursor \(cursor).")
            }
        }
        if lines.isEmpty { lines.append("No navigation, new tab, dialog or console error followed.") }
        return lines
    }
}

struct ActionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
