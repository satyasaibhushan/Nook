// Licensed under GPL-3.0. See LICENSE.
//
//  SpaceSwitcherTitle.swift
//  Nook
//
//  A space's name row between its favorites and its pinned tabs, as in Arc. Clicking it folds the pinned tabs.
//  Rename Space, in its menu, turns the name into a field.
//

import SwiftUI
import NookDesign
import NookTabsCore
import NookWeb
import NookUI

struct SpaceSwitcherTitle: View {
    @Environment(TabsController.self) private var tabs
    @Environment(BrowserWindowState.self) private var windowState
    @Environment(\.nookSettings) private var nookSettings
    @Environment(\.openSettings) private var openSettings
    @Environment(\.tabActions) private var actions
    @ObservedObject private var dragSession = NookDragSessionManager.shared
    @State private var isHovering = false
    @State private var draftName = ""
    @FocusState private var nameFieldFocused: Bool
    private let renameState = SidebarRenameState.shared

    let spaceID: UUID
    let onNewSpace: () -> Void

    private var currentSpace: SpaceRecord? {
        tabs.space(spaceID)
    }

    private var isRenaming: Bool { renameState.itemID == spaceID }
    /// A private window has no space menu.
    private var showsMenu: Bool { windowState.privateTree == nil }

    var body: some View {
        if let space = currentSpace {
            // Also the pin target for a space whose pinned section is empty.
            let pinned = Parent.pinned(spaceID: space.id)
            let isDropTarget = dragSession.isDragging && dragSession.activeZone == .target(pinned)
            NookDropZoneHostView(zoneID: .target(pinned), manager: dragSession, onDrop: { itemID in
                let group = tabs.selectedItems(in: windowState)
                if group.contains(itemID) {
                    tabs.pin(group, to: pinned)
                    windowState.multiSelection.clear()
                } else {
                    tabs.pin(itemID, to: pinned)
                }
            }) {
                let row = HStack(spacing: 0) {
                    if isRenaming {
                        // Outside the fold button, whose press would take the clicks meant for the field.
                        HStack(spacing: NookDesign.Spacing.md) {
                            leadingIcon(space)
                                .frame(width: NookDesign.Size.favicon)
                            nameField(space)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        // As in Arc: the row folds the pinned section, the ellipsis holds the space menu.
                        Button(action: { toggleCollapsed(space) }) {
                            HStack(spacing: NookDesign.Spacing.md) {
                                leadingIcon(space)
                                    .frame(width: NookDesign.Size.favicon)
                                title(space)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if isHovering, showsMenu, !isRenaming {
                        Menu {
                            menuContent(current: space)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: NookDesign.Size.rowGlyph, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: NookDesign.Size.favicon, height: NookDesign.Size.favicon)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
                .padding(.horizontal, NookDesign.Spacing.rowPadding)
                // Same box and hover fill as a tab row.
                .frame(height: NookDesign.Tab.height)
                // The outline a tab row draws around its name field.
                .overlay {
                    if isRenaming {
                        NookDesign.Radius.shape(NookDesign.Tab.radius)
                            .strokeBorder(actions?.accentColor ?? .accentColor, lineWidth: NookDesign.Size.hairlineWidth)
                    }
                }
                .nookTabSurface(selected: false, hovered: isHovering || isDropTarget)
                .contentShape(NookDesign.Radius.shape(NookDesign.Tab.radius))
                .onHoverTracking { isHovering = $0 }
                // The same menu on a right click, as on a folder row. Without one of its own the
                // row falls through to the sidebar's menu, which a private window keeps.
                if showsMenu {
                    row.contextMenu { menuContent(current: space) }
                } else {
                    row
                }
            }
            .onChange(of: nameFieldFocused) { _, focused in
                if isRenaming && !focused { commitRename(space) }
            }
            // A page swiped out of the window keeps its field; the name is saved as the window leaves.
            .onChange(of: windowState.spaceID) { _, shown in
                if isRenaming && shown != spaceID { commitRename(space) }
            }
        }
    }

    // MARK: - Rename

    private func nameField(_ space: SpaceRecord) -> some View {
        TextField("", text: $draftName)
            .font(NookDesign.Font.label)
            .foregroundStyle(.primary)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .focused($nameFieldFocused)
            .onAppear {
                // The draft first: a field focused with its text in place selects all of it.
                draftName = space.name
                DispatchQueue.main.async { nameFieldFocused = true }
            }
            .onSubmit { commitRename(space) }
            .onExitCommand { cancelRename() }
    }

    private func cancelRename() {
        renameState.itemID = nil
        nameFieldFocused = false
    }

    private func commitRename(_ space: SpaceRecord) {
        guard isRenaming else { return }
        if let name = SpaceRename.committedName(draft: draftName, current: space.name) {
            tabs.updateSpace(space.id, name: name, icon: nil, accentHex: nil)
        }
        cancelRename()
    }

    private func hasPinned(_ space: SpaceRecord) -> Bool {
        !tabs.children(of: .pinned(spaceID: space.id)).isEmpty
    }

    private func toggleCollapsed(_ space: SpaceRecord) {
        guard hasPinned(space) else { return }
        withAnimation(NookDesign.Motion.standard) {
            tabs.setPinnedCollapsed(!tabs.isPinnedCollapsed(space: space.id), space: space.id)
        }
    }

    /// The space icon, a chevron on hover when there are pinned tabs to fold.
    @ViewBuilder
    private func leadingIcon(_ space: SpaceRecord) -> some View {
        if isHovering, !isRenaming, hasPinned(space) {
            Image(systemName: tabs.isPinnedCollapsed(space: space.id) ? "chevron.right" : "chevron.down")
                .font(.system(size: NookDesign.Size.rowGlyph, weight: .semibold))
                .foregroundStyle(.secondary)
        } else if space.isAgent {
            Image(systemName: "sparkles").foregroundStyle(NookDesign.Surface.agentGradient)
        } else if SpaceIcon.isDot(space.icon) {
            Circle()
                .fill(space.accentColor)
                .frame(width: NookDesign.Spacing.sm, height: NookDesign.Spacing.sm)
        } else if SpaceIcon.isEmoji(space.icon) {
            // SpaceIcon draws emoji at heading size, wider than this 16 pt slot, which clips it.
            Text(space.icon).font(.system(size: 14)).fixedSize()
        } else {
            SpaceIcon(space.icon).foregroundStyle(.secondary)
        }
    }

    private func title(_ space: SpaceRecord) -> some View {
        let title = Text(space.name)
            .foregroundStyle(.primary)
            .font(NookDesign.Font.label)
            .lineLimit(1)
            .fixedSize()
        // A name too long for the title row fades out, the way a tab row's title does.
        return ViewThatFits(in: .horizontal) {
            title
            title
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .nookTrailingFade()
        }
    }

    @ViewBuilder
    private func menuContent(current: SpaceRecord) -> some View {
        ForEach(tabs.orderedSpaces) { space in
            Button {
                tabs.setSpace(space.id, in: windowState)
            } label: {
                if space.id == current.id {
                    Label(space.name, systemImage: "checkmark")
                } else {
                    Text(space.name)
                }
            }
        }
        Divider()
        if !current.isAgent {
            Button("Rename Space", systemImage: "pencil") {
                renameState.itemID = current.id
            }
        }
        Button("New Space…", systemImage: "plus", action: onNewSpace)
        Button("Space Settings", systemImage: "gearshape") {
            SettingsNavigation.shared.currentSettingsTab = .spaces
            openSettings()
        }
    }
}
