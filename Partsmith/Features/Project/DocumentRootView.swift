import AppKit
import SwiftUI

struct DocumentExportCommands {
    var exportSelectedPart: () -> Void
    var exportAllParts: () -> Void
    var canExportSelectedPart: Bool
    var canExportAllParts: Bool
}

struct DocumentBandCommands {
    var deleteSelectedBand: () -> Void
    var canDeleteSelectedBand: Bool
}

private struct DocumentExportCommandsKey: FocusedValueKey {
    typealias Value = DocumentExportCommands
}

private struct DocumentBandCommandsKey: FocusedValueKey {
    typealias Value = DocumentBandCommands
}

extension FocusedValues {
    var documentExportCommands: DocumentExportCommands? {
        get { self[DocumentExportCommandsKey.self] }
        set { self[DocumentExportCommandsKey.self] = newValue }
    }

    var documentBandCommands: DocumentBandCommands? {
        get { self[DocumentBandCommandsKey.self] }
        set { self[DocumentBandCommandsKey.self] = newValue }
    }
}

struct DocumentRootView: View {
    @ObservedObject var document: PartsmithDocument
    @Environment(\.undoManager) private var undoManager

    @State private var presentedError: PresentedError?
    @State private var showsInspector = true
    @State private var showingAddPartSheet = false
    @State private var combinationEditor: CombinationEditor?
    @State private var showingStaffDetectionSheet = false
    @StateObject private var scoreExtractionWindow = ScoreExtractionWindowController()

    private struct CombinationEditor: Identifiable {
        let id = UUID()
        let original: CombinedPart?
    }

    var body: some View {
        NavigationSplitView {
            PartsSidebarView(
                document: document,
                onNewPartRequested: {
                    document.setHeaderSelectionEditing(false)
                    document.setPageRectificationEditing(false)
                    showingAddPartSheet = true
                },
                onCombineRequested: editCombination
            )
            .navigationSplitViewColumnWidth(min: 184, ideal: 208, max: 300)
        } detail: {
            VStack(spacing: 0) {
                scoreControls
                Divider()
                // Keep the PDF's intrinsic size out of the window's minimum size.
                HSplitView {
                    GeometryReader { proxy in
                        canvas
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    }
                    .frame(minWidth: 0, idealWidth: 680, maxWidth: .infinity, maxHeight: .infinity)

                    if showsInspector {
                        InspectorView(document: document)
                            .frame(minWidth: 300, idealWidth: 320, maxWidth: 320, maxHeight: .infinity)
                    }
                }

                if let progress = document.rectificationAutoProgress {
                    RectificationStatusBar(progress: progress)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 880, minHeight: 500)
        .focusedSceneValue(
            \.documentExportCommands,
            DocumentExportCommands(
                exportSelectedPart: exportSelectedPart,
                exportAllParts: exportAllParts,
                canExportSelectedPart: exportSelectedDisabled == false,
                canExportAllParts: exportAllDisabled == false
            )
        )
        .focusedSceneValue(
            \.documentBandCommands,
            DocumentBandCommands(
                deleteSelectedBand: deleteSelectedBand,
                canDeleteSelectedBand: document.selectedCombination == nil && document.selectedBandID != nil
            )
        )
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button("Import PDF", systemImage: "doc.badge.plus") {
                    importPDF()
                }

                Button(primaryExportTitle, systemImage: "square.and.arrow.up") {
                    performPrimaryExport()
                }
                .disabled(primaryExportDisabled)
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button("Fit Window to Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                    scoreExtractionWindow.toggleSourceWindowFit()
                }
                .help("Fill the available screen or restore the previous window size")

                Button("Toggle Inspector", systemImage: "sidebar.right") {
                    showsInspector.toggle()
                }
                .help(showsInspector ? "Hide Inspector" : "Show Inspector")
            }
        }
        .onAppear {
            document.undoManager = undoManager
        }
        .onChange(of: undoManager) { _, newValue in
            document.undoManager = newValue
        }
        .sheet(isPresented: $showingAddPartSheet) {
            AddPartSheet(document: document, isPresented: $showingAddPartSheet)
        }
        .sheet(item: $combinationEditor) { editor in
            CombinedPartSheet(document: document, original: editor.original)
        }
        .sheet(isPresented: $showingStaffDetectionSheet) {
            StaffDetectionView(document: document)
        }
        .background(ScoreExtractionWindowAnchor(controller: scoreExtractionWindow).frame(width: 0, height: 0))
        .onDisappear { scoreExtractionWindow.close() }
        .onDeleteCommand(perform: deleteSelectedBand)
        .alert(item: $presentedError) { error in
            Alert(
                title: Text(error.title),
                message: Text(error.message),
                dismissButton: .default(Text("OK"))
            )
        }
    }

    @ViewBuilder private var canvas: some View {
        switch document.canvasMode {
        case .source:
            SourceCanvasView(
                document: document,
                onImportRequested: importPDF,
                onImportDropped: importPDF(from:),
                onNewPartRequested: {
                    document.setHeaderSelectionEditing(false)
                    document.setPageRectificationEditing(false)
                    showingAddPartSheet = true
                },
                onAutoExtractRequested: showAutoExtract,
                onFinishPickingInstrumentNames: scoreExtractionWindow.finishPickingNames
            )
        case .preview:
            PartPreviewView(
                document: document,
                onExportRequested: exportSelectedPart,
                onEditCombination: editCombination
            )
        }
    }

    // A native toolbar can move an entire group into overflow at laptop widths.
    // Keep the mode picker and page navigation in the document instead.
    private var scoreControls: some View {
        HStack(spacing: 10) {
            if document.canvasMode == .source, document.project.pageCount > 0 {
                Button("Auto Extract", systemImage: "wand.and.stars", action: showAutoExtract)
                    .buttonStyle(.borderedProminent)
                    .disabled(document.isAutoEstimatingPageRectifications && !scoreExtractionWindow.isPresented)
                    .help("Align scanned pages, choose instruments and extract parts offline.")

                HStack(spacing: 6) {
                    Button("Previous Page", systemImage: "chevron.left") { document.previousPage() }
                        .labelStyle(.iconOnly)
                        .disabled(document.currentPageIndex == 0)
                    Text("\(document.currentPageIndex + 1) / \(document.project.pageCount)")
                        .monospacedDigit()
                    Button("Next Page", systemImage: "chevron.right") { document.nextPage() }
                        .labelStyle(.iconOnly)
                        .disabled(document.currentPageIndex + 1 >= document.project.pageCount)
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        bandTools
                        zoomTools
                    }.fixedSize()
                    HStack {
                        Menu("Tools") { bandTools }
                        zoomTools
                    }.fixedSize()
                    Menu("Tools", systemImage: "ellipsis.circle") {
                        zoomTools
                        Divider()
                        bandTools
                    }.labelStyle(.iconOnly).fixedSize()
                }
            }
            Spacer(minLength: 0)
            Picker(
                "View",
                selection: Binding(
                    get: { document.canvasMode },
                    set: { document.canvasMode = $0 }
                )
            ) {
                ForEach(CanvasMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 162)
            .disabled(document.pdfDocument == nil || document.isPickingInstrumentNames)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var zoomTools: some View {
        Button("Fit Width") { document.zoomMode = .fitWidth }
        Button("Fit Page") { document.zoomMode = .fitPage }
    }

    @ViewBuilder private var bandTools: some View {
        Button("Find Staves", systemImage: "music.note.list") {
            document.setHeaderSelectionEditing(false)
            document.setPageRectificationEditing(false)
            showingStaffDetectionSheet = true
        }
        .disabled(document.project.parts.isEmpty || document.isAutoEstimatingPageRectifications)
        .help("Find editable staff bands on this page using offline image analysis. Create a part first.")

        Menu("Copy Bands") {
            Button("All Parts to Next Page") {
                document.copyCurrentPageBandsToNextPage()
            }
            .disabled(document.canCopyCurrentPageBandsToNextPage == false)

            Button("Selected Part to Next Page") {
                document.copySelectedPartBandsToNextPage()
            }
            .disabled(document.canCopySelectedPartBandsToNextPage == false)

            Divider()

            Button("All Parts to Remaining Pages") {
                document.copyCurrentPageBandsToRemainingPages()
            }
            .disabled(document.canCopyCurrentPageBandsToRemainingPages == false)

            Button("Selected Part to Remaining Pages") {
                document.copySelectedPartBandsToRemainingPages()
            }
            .disabled(document.canCopySelectedPartBandsToRemainingPages == false)
        }
        .disabled(
            document.canCopyCurrentPageBandsToNextPage == false &&
            document.canCopySelectedPartBandsToNextPage == false &&
            document.canCopyCurrentPageBandsToRemainingPages == false &&
            document.canCopySelectedPartBandsToRemainingPages == false
        )
    }

    private func showAutoExtract() {
        document.setHeaderSelectionEditing(false)
        document.setPageRectificationEditing(false)
        scoreExtractionWindow.show(document: document)
    }

    private func editCombination(_ original: CombinedPart?) {
        guard !document.isPickingInstrumentNames else { return }
        document.setHeaderSelectionEditing(false)
        document.setPageRectificationEditing(false)
        combinationEditor = CombinationEditor(original: original)
    }

    private var exportSelectedDisabled: Bool {
        guard let selectedPartID = document.selectedPartID else { return true }
        guard document.pdfDocument != nil else { return true }
        return !document.project.exportableParts.contains { $0.id == selectedPartID }
    }

    private var exportAllDisabled: Bool {
        guard document.pdfDocument != nil else { return true }
        return document.project.exportableParts.isEmpty
    }

    private var primaryExportTitle: String {
        document.canvasMode == .source ? "Export All" : "Export PDF"
    }

    private var primaryExportDisabled: Bool {
        document.canvasMode == .source ? exportAllDisabled : exportSelectedDisabled
    }

    private func importPDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose the full-score PDF to embed in this Partsmith project."

        guard panel.runModal() == .OK, let url = panel.url else { return }
        importPDF(from: url)
    }

    private func importPDF(from url: URL) {
        do {
            try document.importSourcePDF(from: url)
        } catch {
            presentedError = PresentedError(title: "Import Failed", message: error.localizedDescription)
        }
    }

    private func exportSelectedPart() {
        guard let part = document.selectedPart else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(sanitizedFilename(part.name)).pdf"
        panel.message = "Export the assembled part preview as a PDF."

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try PartPDFExporter.export(partID: part.id, document: document, to: url)
        } catch {
            presentedError = PresentedError(title: "Export Failed", message: error.localizedDescription)
        }
    }

    private func exportAllParts() {
        guard exportAllDisabled == false else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        let folderName = sanitizedFilename(document.project.projectName, fallback: "Partsmith Export")
        panel.message = "Choose where to create the \"\(folderName)\" export folder."
        panel.prompt = "Export All"

        guard panel.runModal() == .OK, let parentURL = panel.url else { return }

        let exportFolderURL = uniqueExportFolderURL(named: folderName, inside: parentURL)

        do {
            try PartPDFExporter.exportAll(document: document, to: exportFolderURL)
        } catch {
            presentedError = PresentedError(title: "Export Failed", message: error.localizedDescription)
        }
    }

    private func performPrimaryExport() {
        if document.canvasMode == .source {
            exportAllParts()
        } else {
            exportSelectedPart()
        }
    }

    private func deleteSelectedBand() {
        guard document.selectedCombination == nil, let selectedBandID = document.selectedBandID else { return }
        document.deleteBand(selectedBandID)
    }

    private func uniqueExportFolderURL(named folderName: String, inside parentURL: URL) -> URL {
        let fileManager = FileManager.default
        var candidate = parentURL.appendingPathComponent(folderName, isDirectory: true)
        var suffix = 2

        while fileManager.fileExists(atPath: candidate.path) {
            candidate = parentURL.appendingPathComponent("\(folderName) \(suffix)", isDirectory: true)
            suffix += 1
        }

        return candidate
    }

    private func sanitizedFilename(_ string: String, fallback: String = "Part") -> String {
        let sanitized = string
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? fallback : sanitized
    }
}

private struct RectificationStatusBar: View {
    var progress: RectificationAutoProgress

    var body: some View {
        HStack(spacing: 12) {
            Text("Deskew")
                .font(.subheadline.weight(.semibold))

            ProgressView(value: progress.fractionComplete)
                .progressViewStyle(.linear)
                .frame(width: 220)

            Text("\(progress.completedPageCount)/\(progress.totalPageCount)")
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Text("\(progress.estimatedPageCount) found")
                .foregroundStyle(.secondary)

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.thinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
        }
    }
}

private struct PresentedError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
