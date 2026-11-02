import SwiftUI

/// Add and delete UCS-style categories (code + label).
struct CategoryManagerView: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var label = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Categories").font(.headline)

            List {
                ForEach(library.categories) { category in
                    HStack {
                        Text(category.code).font(.body.monospaced())
                        Text(category.label).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            library.deleteCategory(category)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(Text("Delete"))
                    }
                }
            }
            .frame(minHeight: 160)

            HStack {
                TextField("Code", text: $code).frame(width: 110)
                TextField("Label", text: $label)
                Button("Add") {
                    library.addCategory(code: code, label: label)
                    code = ""
                    label = ""
                }
                .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty
                    || label.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 440)
    }
}
