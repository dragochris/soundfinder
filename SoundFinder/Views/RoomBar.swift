import SwiftUI

/// The rooms along the bottom of the window, as the pages of DaVinci Resolve: one at a time, the same catalogue in
/// each. Right-click to show or hide rooms (Import always stays).
struct RoomBar: View {
    @Environment(\.library) private var library

    var body: some View {
        HStack(spacing: 28) {
            ForEach(library.visibleRooms) { room in
                Button {
                    library.enter(room)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: room.symbol).font(.system(size: 17))
                            .overlay(alignment: .topTrailing) {
                                // a card or stick with new audio waits on Import's desk
                                if room == .importing && !library.newVolumes.isEmpty {
                                    Circle().fill(Color.accentColor).frame(width: 7, height: 7).offset(x: 5, y: -3)
                                }
                            }
                        Text(room.title).font(.caption)
                    }
                    .frame(minWidth: 64)
                    .padding(.vertical, 6)
                    .foregroundStyle(library.room == room ? Color.accentColor : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(room.detail))
                .accessibilityAddTraits(library.room == room ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .background(.bar)
        .contextMenu {
            ForEach(Room.soundRooms) { room in
                Toggle(room.title, isOn: Binding(
                    get: { !library.hiddenRooms.contains(room) },
                    set: { library.setRoom(room, hidden: !$0) }))
            }
        }
    }
}

/// Asked once: which kinds of work the user does. The other rooms are hidden from the bar (right-click it to show
/// them again), and the first chosen opens.
struct RoomsSheet: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<Room> = [.cinema]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What do you do?").font(.title3.weight(.semibold))
            Text("SoundFinder has a room for each kind of work, all on the same catalogue. Choose yours; Import, the way in, is always there.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Room.soundRooms) { room in
                Button {
                    if chosen.contains(room) { chosen.remove(room) } else { chosen.insert(room) }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: chosen.contains(room) ? "checkmark.square.fill" : "square")
                            .foregroundStyle(chosen.contains(room) ? Color.accentColor : .secondary)
                        Image(systemName: room.symbol).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(room.title).font(.headline)
                            Text(room.detail).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(chosen.contains(room) ? Color.accentColor.opacity(0.1) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack {
                Text("Right-click the bar of rooms to show or hide them later.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue") {
                    library.chooseRooms(chosen)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 520)
        .interactiveDismissDisabled()
    }
}
