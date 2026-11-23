import SwiftUI

/// A room's column browser, as in a music library. Club: genres, then the artists of the genre, then their albums;
/// Studio: instruments, then loops or one-shots, then packs. Each value with how many sounds; choosing narrows the list
/// at once (without searching again); "All" in a column lets it go.
struct RoomBrowser: View {
    @Environment(\.library) private var library

    var body: some View {
        let facets = library.browserFacets
        HStack(spacing: 0) {
            ForEach(facets) { facet in
                BrowserColumn(facet: facet)
                if facet != facets.last { Divider() }
            }
        }
        .frame(height: 150)
        .onAppear { library.facetCountWatchers += 1 }
        .onDisappear { library.facetCountWatchers -= 1 }
    }
}

private struct BrowserColumn: View {
    let facet: Facet
    @Environment(\.library) private var library

    private var picked: String? { library.facetSelection.picked[facet]?.first }
    private var values: [FacetCount] { library.facetCounts[facet] ?? [] }

    var body: some View {
        List {
            row(title: allTitle, count: values.reduce(0) { $0 + $1.count }, isSelected: picked == nil) {
                library.browse(facet, nil)
            }
            ForEach(values, id: \.key) { value in
                row(title: facet.title(for: value.key), count: value.count, isSelected: picked == value.key) {
                    library.browse(facet, value.key)
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 18)
    }

    private var allTitle: String {
        let count = values.filter { !$0.key.isEmpty }.count
        switch facet {
        case .genre: return String(localized: "All Genres (\(count))")
        case .artist: return String(localized: "All Artists (\(count))")
        case .instrument: return String(localized: "All Instruments (\(count))")
        case .shape: return String(localized: "Loops and One-Shots")
        case .pack: return String(localized: "All Packs (\(count))")
        default: return String(localized: "All Albums (\(count))")
        }
    }

    private func row(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                Text(ListText.count(count)).foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary).monospacedDigit()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(isSelected ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 4).fill(isSelected ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.callout)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        .listRowSeparator(.hidden)
    }
}
