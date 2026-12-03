// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Components/Sidebar/SpaceSection/SpaceRename.swift scripts/tests/SpaceRenameCheck.swift -o /tmp/sr && /tmp/sr

@main
struct SpaceRenameCheck {
    static func main() {
        // A new name is saved, without the spaces typed around it.
        precondition(SpaceRename.committedName(draft: "Work", current: "New Space") == "Work")
        precondition(SpaceRename.committedName(draft: "  Side projects \n", current: "New Space") == "Side projects")
        // Return or a click away on an untouched field writes nothing, so it leaves no undo step.
        precondition(SpaceRename.committedName(draft: "Work", current: "Work") == nil)
        precondition(SpaceRename.committedName(draft: " Work ", current: "Work") == nil)
        // A cleared field keeps the old name: a space never ends up with a blank title.
        precondition(SpaceRename.committedName(draft: "", current: "Work") == nil)
        precondition(SpaceRename.committedName(draft: "   ", current: "Work") == nil)
        // Case is a change.
        precondition(SpaceRename.committedName(draft: "work", current: "Work") == "work")
        print("SpaceRenameCheck passed")
    }
}
