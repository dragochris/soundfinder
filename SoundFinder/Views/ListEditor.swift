import SwiftUI

/// Name and rules of a smart list, with a live count of the sounds the rules catch. Sounds added by hand
/// stay in the list whatever the rules say.
struct ListEditor: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State var draft: ListDraft
    @State private var matches: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.id == nil ? (draft.smart ? "New Smart List" : "New List") : "Edit List").font(.headline)
            TextField("Name", text: $draft.name)
                .textFieldStyle(.roundedBorder)

            Toggle("Smart: also add the sounds that match these rules", isOn: $draft.smart)

            HStack(spacing: 6) {
                Text("Include sounds that match")
                Picker("", selection: $draft.rules.matchAll) {
                    Text("all").tag(true)
                    Text("any").tag(false)
                }
                .labelsHidden()
                .fixedSize()
                Text("of these rules:")
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach($draft.rules.rules) { $rule in
                        RuleRow(rule: $rule) {
                            draft.rules.rules.removeAll { $0.id == rule.id }
                        } onAdd: {
                            let index = draft.rules.rules.firstIndex { $0.id == rule.id }.map { $0 + 1 } ?? draft.rules.rules.count
                            draft.rules.rules.insert(CollectionRule(field: .name), at: index)
                        }
                    }
                    if draft.rules.rules.isEmpty {
                        Button("Add Rule") { draft.rules.rules.append(CollectionRule(field: .name)) }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(minHeight: 120, maxHeight: 320)
            .disabled(!draft.smart)
            .opacity(draft.smart ? 1 : 0.5)

            HStack {
                Group {
                    if !draft.smart {
                        Text("Only the sounds you add by hand")
                    } else if let matches {
                        Text(matches == 1 ? "1 sound matches" : "\(matches) sounds match")
                    } else {
                        Text("Counting…")
                    }
                }
                .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.id == nil ? "Create" : "Save") { library.save(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
        .task(id: draft.rules) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            matches = library.count(matching: draft.rules)
        }
    }
}

private struct RuleRow: View {
    @Binding var rule: CollectionRule
    let onRemove: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Picker("", selection: fieldBinding) {
                ForEach(RuleField.allCases) { field in Text(field.title).tag(field) }
            }
            .labelsHidden()
            .frame(width: 150)

            if rule.field.operators.count > 1 || rule.field.valueType == .flag {
                Picker("", selection: $rule.op) {
                    ForEach(rule.field.operators, id: \.self) { op in Text(op.title(for: rule.field)).tag(op) }
                }
                .labelsHidden()
                .frame(width: 140)
            }

            value
            Spacer(minLength: 0)
            Button(action: onRemove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help(Text("Remove this rule"))
            Button(action: onAdd) { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless)
                .help(Text("Add a rule"))
        }
    }

    /// Changing the field resets the operator and the value to what suits it.
    private var fieldBinding: Binding<RuleField> {
        Binding(get: { rule.field }, set: { field in
            guard field != rule.field else { return }
            rule = CollectionRule(field: field)
            rule.id = UUID()
        })
    }

    @ViewBuilder private var value: some View {
        switch rule.field.valueType {
        case .text:
            TextField(rule.field == .tag ? "Ambience/Rain" : "", text: $rule.value)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140)
        case .number:
            TextField("", text: $rule.value)
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .foregroundStyle(CollectionRule.number(rule.value) == nil ? Color.red : Color.primary)
            if rule.op == .between {
                Text("and")
                TextField("", text: $rule.value2)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
            }
            Text(rule.field.unit).foregroundStyle(.secondary)
        case .choice:
            Picker("", selection: $rule.value) {
                ForEach(rule.field.choices, id: \.value) { choice in Text(choice.title).tag(choice.value) }
            }
            .labelsHidden()
            .frame(width: 130)
        case .flag:
            EmptyView()
        }
    }
}
