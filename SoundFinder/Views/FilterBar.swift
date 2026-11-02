import SwiftUI

/// One menu per facet (format, sample rate, bit depth, channels, type, label, rating), each value
/// with how many of the results have it. Picking values narrows the list at once, without searching again.
struct FilterBar: View {
    @Environment(\.library) private var library

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Facet.allCases) { facet in
                FacetMenu(facet: facet)
            }
            Spacer(minLength: 8)
            if !library.facetSelection.isEmpty {
                Button("Clear") { library.clearFacets() }
                    .buttonStyle(.link)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .onAppear { library.wantsFacetCounts = true }
        .onDisappear { library.wantsFacetCounts = false }
    }
}

private struct FacetMenu: View {
    let facet: Facet
    @Environment(\.library) private var library

    private var picked: Set<String> { library.facetSelection.picked[facet] ?? [] }

    private var title: String {
        switch picked.count {
        case 0: return facet.title
        case 1: return facet.title(for: picked.first!)
        default: return String(localized: "\(facet.title) (\(picked.count))")
        }
    }

    var body: some View {
        Menu {
            let values = library.facetCounts[facet] ?? []
            if values.isEmpty {
                Text("Counting…")
            }
            ForEach(values, id: \.key) { value in
                Button {
                    library.toggleFacet(facet, value.key)
                } label: {
                    if picked.contains(value.key) { Image(systemName: "checkmark") }
                    Text("\(facet.title(for: value.key))   \(value.count)")
                }
            }
            if !picked.isEmpty {
                Divider()
                Button("Any \(facet.title)") { library.clearFacet(facet) }
            }
        } label: {
            Text(title)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .tint(picked.isEmpty ? nil : .accentColor)
        .controlSize(.small)
        .fixedSize()
    }
}
