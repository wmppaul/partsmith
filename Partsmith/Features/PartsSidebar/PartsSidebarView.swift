import AppKit
import SwiftUI

struct PartsSidebarView: View {
    @ObservedObject var document: PartsmithDocument
    var onNewPartRequested: () -> Void
    var onCombineRequested: (CombinedPart?) -> Void
    @State private var pendingDeletion: PartModel?

    var body: some View {
        VStack(spacing: 0) {
            List(selection: selectionBinding) {
                if document.project.parts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No parts yet")
                            .foregroundStyle(.secondary)
                        Text("Create a part before placing crop bands.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                ForEach(document.project.parts) { part in
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(part.swiftUIColor)
                            .frame(width: 14, height: 14)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(part.name)
                                .lineLimit(2).truncationMode(.middle).help(part.name)
                                .font(.body.weight(.medium))
                            Text("\(document.bandCount(for: part.id)) bands")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()
                    }
                    .padding(.vertical, 2)
                    .tag(part.id)
                    .contextMenu {
                        Button("Delete Part", role: .destructive) {
                            requestDeletion(part.id)
                        }
                    }
                }

                if !document.project.combinedParts.isEmpty {
                    Section("Combined Parts") {
                        ForEach(document.project.combinedParts, id: \.id) { group in
                            HStack(spacing: 10) {
                                Image(systemName: "square.stack.3d.up")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.output.name).font(.body.weight(.medium))
                                        .lineLimit(2).truncationMode(.middle).help(group.output.name)
                                    Text("\(group.memberIDs.count) linked parts")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                            .tag(group.id)
                            .contextMenu {
                                Button("Edit Combined Part…") { onCombineRequested(group) }
                                Button("Delete Combined Part", role: .destructive) {
                                    document.deletePart(group.id)
                                }
                            }
                            .disabled(document.isPickingInstrumentNames)
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            VStack(spacing: 10) {
                HStack {
                    Button("New Part", systemImage: "plus", action: onNewPartRequested)

                    Spacer()

                    if let selectedPartID = document.selectedPartID {
                        Button(role: .destructive) {
                            requestDeletion(selectedPartID)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(document.selectedCombination == nil ? "Delete Part" : "Delete Combined Part")
                    }
                }

                Button {
                    onCombineRequested(nil)
                } label: {
                    Label("Combine Parts…", systemImage: "square.stack.3d.up")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!canCombineParts || document.isPickingInstrumentNames)
                .help(canCombineParts
                      ? "Choose two or more instruments for an additional PDF with their staves together."
                      : "Add music to at least two instruments to combine them.")
            }
            .padding(12)
        }
        .frame(minWidth: 184)
        .alert("Delete \(pendingDeletion?.name ?? "part")?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { part in
            Button("Cancel", role: .cancel) {}
            Button("Delete Part", role: .destructive) { document.deletePart(part.id) }
        } message: { part in
            Text(deletionMessage(for: part))
        }
    }

    private var canCombineParts: Bool {
        let populated = Set(document.project.bands.lazy.filter { !$0.excluded }.map(\.partID))
        return document.project.parts.lazy.filter { populated.contains($0.id) }.prefix(2).count == 2
    }

    private func requestDeletion(_ id: UUID) {
        if document.project.combinedParts.contains(where: { $0.memberIDs.contains(id) }) {
            pendingDeletion = document.part(withID: id)
        } else {
            document.deletePart(id)
        }
    }

    private func deletionMessage(for part: PartModel) -> String {
        let affected = document.project.combinedParts.filter { $0.memberIDs.contains(part.id) }
        let removed = affected.filter { $0.memberIDs.count <= 2 }.map(\.output.name)
        let updated = affected.filter { $0.memberIDs.count > 2 }.map(\.output.name)
        var details = ["This deletes the instrument and its crops."]
        if !removed.isEmpty {
            details.append("These combined parts would have only one instrument left and will also be deleted.\n\(removed.joined(separator: ", "))")
        }
        if !updated.isEmpty {
            details.append("These combined parts will continue without \(part.name).\n\(updated.joined(separator: ", "))")
        }
        return details.joined(separator: "\n\n")
    }

    private var selectionBinding: Binding<UUID?> {
        Binding(
            get: { document.selectedPartID },
            set: { document.selectPart($0) }
        )
    }
}

struct CombinedPartSheet: View {
    @ObservedObject var document: PartsmithDocument
    @Environment(\.dismiss) private var dismiss
    let original: CombinedPart?
    @State private var selectedIDs: Set<UUID>
    @State private var customName: String?
    @State private var saveFailed = false

    init(document: PartsmithDocument, original: CombinedPart?) {
        self.document = document
        self.original = original
        let initialIDs = original?.memberIDs ?? document.selectedPartID.flatMap {
            document.bandCount(for: $0) > 0 ? [$0] : nil
        } ?? []
        _selectedIDs = State(initialValue: Set(initialIDs))
        _customName = State(initialValue: original?.output.name)
    }

    var body: some View {
        let members = document.project.parts.filter { selectedIDs.contains($0.id) }
        let memberIDs = members.map(\.id)
        let suggestion = suggestedName(for: members)
        let name = (customName ?? suggestion).trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = validationIssue(name: name, memberIDs: memberIDs)
        VStack(alignment: .leading, spacing: 16) {
            Text(original == nil ? "Combine Parts" : "Edit Combined Part")
                .font(.title2.weight(.semibold))
            Text("Combine two or more instruments in one PDF. Each system stacks their staves in the order shown below. Export All keeps the individual PDFs too.")
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("Part name")
                TextField("Combined part name", text: Binding(
                    get: { customName ?? suggestion },
                    set: { customName = $0; saveFailed = false }
                ))
                if !suggestion.isEmpty && customName != nil && customName != suggestion {
                    Button("Use Suggested Name") {
                        customName = nil
                        saveFailed = false
                    }
                }
            }
            VStack(spacing: 6) {
                HStack {
                    Text("Instruments").font(.headline)
                    Spacer()
                    Text("\(members.count) selected").foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(document.project.parts) { part in
                            instrumentRow(part)
                        }
                    }
                    .padding(12)
                }
                .frame(height: min(290, CGFloat(document.project.parts.count) * 30 + 24))
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }

            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if saveFailed {
                Text("Couldn’t save this combination. Check the name and instrument selections.")
                    .foregroundStyle(.red)
            } else {
                Text("Crop edits to the original parts also update this combined part.")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "Create Combined Part" : "Save Changes") {
                    if document.saveCombinedPart(id: original?.id, name: name, memberIDs: memberIDs) != nil {
                        dismiss()
                    } else {
                        saveFailed = true
                    }
                }
                .disabled(members.count < 2 || issue != nil || document.isPickingInstrumentNames)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 510)
    }

    private func instrumentRow(_ part: PartModel) -> some View {
        let count = document.bandCount(for: part.id)
        return Toggle(isOn: Binding(
            get: { selectedIDs.contains(part.id) },
            set: { include in
                if include { selectedIDs.insert(part.id) }
                else { selectedIDs.remove(part.id) }
                saveFailed = false
            }
        )) {
            HStack {
                RoundedRectangle(cornerRadius: 3)
                    .fill(part.swiftUIColor)
                    .frame(width: 12, height: 12)
                Text(part.name)
                Spacer()
                Text(count == 0 ? "No included bands" : "\(count) bands")
                    .foregroundStyle(.secondary).font(.caption)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(count == 0 && !selectedIDs.contains(part.id))
    }

    private func nameExists(_ name: String) -> Bool {
        let parts = document.project.parts + document.project.combinedParts.map(\.output)
        return parts.contains {
            $0.id != original?.id &&
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func suggestedName(for members: [PartModel]) -> String {
        guard members.count >= 2 else { return "" }
        let base = members.count <= 4 ? members.map(\.name).joined(separator: " + ") : "Combined Part"
        var candidate = base
        var suffix = 2
        while nameExists(candidate) {
            candidate = "\(base) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    private func validationIssue(name: String, memberIDs: [UUID]) -> String? {
        guard memberIDs.count >= 2 else { return nil }
        guard !name.isEmpty else { return "Enter a name for the combined part." }
        guard !nameExists(name) else { return "This name is already in use. Choose a different name." }
        return document.project.combinationIssue(memberIDs: memberIDs)
    }
}

struct AddPartSheet: View {
    @ObservedObject var document: PartsmithDocument
    @Binding var isPresented: Bool

    @State private var name = ""
    @State private var color: Color

    init(document: PartsmithDocument, isPresented: Binding<Bool>) {
        self.document = document
        self._isPresented = isPresented
        self._color = State(initialValue: Color(nsColor: document.suggestedNewPartColor))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create Part")
                .font(.title3.weight(.semibold))

            TextField("Part name", text: $name)

            ColorPicker("Color", selection: $color, supportsOpacity: false)

            HStack {
                Spacer()
                Button("Cancel") {
                    isPresented = false
                }
                Button("Create") {
                    document.createPart(name: name, color: NSColor(color))
                    isPresented = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}
