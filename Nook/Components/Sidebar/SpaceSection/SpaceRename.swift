// Licensed under GPL-3.0. See LICENSE.
//
//  SpaceRename.swift
//  Nook
//
//  What an inline rename of a space saves when it is committed.
//

import Foundation

enum SpaceRename {
    /// The name to save, or nil when the draft is blank or leaves the name as it was.
    static func committedName(draft: String, current: String) -> String? {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != current else { return nil }
        return name
    }
}
