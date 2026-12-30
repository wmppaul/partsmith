import AppKit
import SwiftUI

/// Bind the printed value directly. Blanks remain nil in Preview and export.
private func barNumberText(_ number: Int?, update: @escaping (Int?) -> Void) -> Binding<String> {
    Binding(get: { number.map(String.init) ?? "" }, set: { text in
        let string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if string.isEmpty {
            update(nil)
        } else if let value = Int(string), (1...999).contains(value) {
            update(value)
        }
    })
}

private struct BarNumberReview: View {
    @ObservedObject var document: PartsmithDocument
    let part: PartModel
    let done: () -> Void
    @State private var allParts = false
    @FocusState private var focus: UUID?

    var body: some View {
        let scope = allParts ? nil : part.id
        let rows = document.project.barNumberRows(partID: scope)
        let pending = rows.filter { $0.contains { $0.barNumberMode != .manual } }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Bar Numbers").font(.headline)
                Spacer()
                Button("Done", action: done)
            }
            Picker("Review scope", selection: $allParts) {
                Text("Selected Part").tag(false)
                Text("All Parts").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .onChange(of: allParts) { _, _ in focus = nil }
            Text(allParts ? "All included instruments" : part.name)
                .font(.subheadline.bold()).lineLimit(2)
            Button("Set All Bar Numbers to Manual") {
                document.setAllBarNumbersManual(partID: scope)
            }
            .disabled(pending == 0)
            Text(allParts
                ? "Edits replace numbers on every included staff in the system. Unidentified crops stay separate."
                : "Only this part changes, across all pages. Other instruments keep their own numbers.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Tab or Return advances. Blank fields print nothing.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    // Keep all fields in the key-view loop so Tab works across page breaks.
                    VStack(spacing: 4) {
                        ForEach(Array(rows.enumerated()), id: \.element.firstID) { index, bands in
                            row(bands, partID: scope) {
                                focus = index + 1 < rows.count ? rows[index + 1].firstID : nil
                            }
                            .id(bands.firstID)
                        }
                    }
                    .padding(3)
                }
                .onAppear {
                    if let selected = rows.first(where: { $0.contains { $0.id == document.selectedBandID } }) {
                        proxy.scrollTo(selected.firstID, anchor: .center)
                    }
                }
                .onChange(of: focus) { _, id in
                    guard let id, let row = rows.first(where: { $0.firstID == id }) else { return }
                    proxy.scrollTo(id)
                    document.revealBand(row.first(where: { $0.partID == part.id })?.id ?? id)
                }
            }
            if rows.isEmpty {
                Text("No included staves in this part.").foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func row(_ bands: [BandModel], partID: UUID?, advance: @escaping () -> Void) -> some View {
        let band = bands[0]
        let values = Set(bands.map(\.displayedBarNumber))
        let mixed = values.count > 1
        let label = "Page \(band.pageIndex + 1) · " + (band.scoreSystemIndex.map { "System \($0 + 1)" }
            ?? "Crop \(Int(band.topFraction * 100))%")
        let selected = bands.contains { $0.id == document.selectedBandID }
        return HStack {
            Button {
                focus = band.id
                document.revealBand(bands.first(where: { $0.partID == part.id })?.id ?? band.id)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.subheadline.weight(.medium))
                    if mixed {
                        Text("Different values").foregroundStyle(.orange)
                    } else if bands.contains(where: { $0.barNumberMode != .manual }) {
                        Text(bands.allSatisfy { $0.barNumberMode == .hidden } ? "Hidden" : "Review")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            TextField(mixed ? "Mixed" : "First bar", text: barNumberText(mixed ? nil : band.displayedBarNumber) {
                document.setSystemBarNumber(band.id, value: $0, partID: partID)
            })
            .accessibilityLabel(label)
            .frame(width: 78)
            .focused($focus, equals: band.id)
            .onSubmit(advance)
        }
        .padding(7)
        .background(selected ? Color.accentColor.opacity(0.13) : Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 6))
    }
}

private extension Array where Element == BandModel {
    // Reviewed groups come from Dictionary(grouping:) and are never empty.
    var firstID: UUID { self[0].id }
}

struct InspectorView: View {
    @ObservedObject var document: PartsmithDocument
    @State private var cropExpansionPoints = 6.0
    @State private var reviewingBarNumbers = false

    var body: some View {
        if reviewingBarNumbers, let part = document.selectedPart, document.selectedCombination == nil {
            BarNumberReview(document: document, part: part) { reviewingBarNumbers = false }
        } else {
            inspector
        }
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection
                rectificationSection
                projectInfoSection

                if document.selectedCombination == nil, let selectedBand = document.selectedBand {
                    selectedBandSection(selectedBand)
                }

                if let part = document.selectedPart {
                    partSection(part)
                } else {
                    placeholderSection(
                        title: "No Part Selected",
                        body: "Select a part in the sidebar to change its preview settings and band assignments."
                    )
                }

            }
            .padding(18)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var headerSection: some View {
        inspectorCard(title: "Header") {
            Picker(
                "Header Source",
                selection: Binding(
                    get: { document.project.projectSettings.headerDisplayMode },
                    set: { document.updateProjectHeaderDisplayMode($0) }
                )
            ) {
                ForEach([HeaderDisplayMode.sourceSelection, .typed]) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Choose whether each part uses a copied score header or typed title and subtitle text.")

            if document.project.projectSettings.headerDisplayMode == .typed {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Default Title")
                    TextField(
                        "Shown when part title override is empty",
                        text: Binding(
                            get: { document.project.projectSettings.defaultTitleText },
                            set: { document.updateProjectTitleText($0) }
                        )
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Default Subtitle")
                    TextField(
                        "Shown when part subtitle override is empty",
                        text: Binding(
                            get: { document.project.projectSettings.defaultComposerText },
                            set: { document.updateProjectComposerText($0) }
                        )
                    )
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let headerSelection = document.headerSelection {
                        inspectorRow(label: "Page", value: "\(headerSelection.pageIndex + 1)")
                    } else {
                        Text("No source header selected yet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Text("Click Edit to choose the score header copied onto the first page of every part.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("After clicking Edit, drag the header box or its corners on the source page. Click Save here or click elsewhere when finished.")

                    HStack {
                        Button(document.isEditingHeaderSelection ? "Save" : "Edit") {
                            document.setHeaderSelectionEditing(document.isEditingHeaderSelection == false)
                        }
                        .disabled(document.pdfDocument == nil)
                        .help(
                            document.isEditingHeaderSelection
                                ? "Save the current header selection."
                                : "Enter header editing and drag a box around the score header."
                        )

                        Button("Clear", role: .destructive) {
                            document.clearHeaderSelection()
                        }
                        .disabled(document.headerSelection == nil)
                    }

                    if document.isEditingHeaderSelection {
                        Text("Drag the header box on the page, then click Save.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            Toggle(
                "Show Title Block",
                isOn: Binding(
                    get: { document.project.projectSettings.showTitleBlock },
                    set: { document.updateProjectShowTitleBlock($0) }
                )
            )

            if let group = document.selectedCombination {
                Toggle("Show Combined Name in Header", isOn: Binding(
                    get: { document.part(withID: group.id)?.layoutSettings.showPartNameLabel ?? false },
                    set: { document.updateCombinedPartHeader(group.id, enabled: $0) }
                ))
                Toggle("Show Names Beside Staves", isOn: Binding(
                    get: { document.project.combinedParts.first { $0.id == group.id }?.showInstrumentNames ?? false },
                    set: { document.updateCombinedInstrumentNames(group.id, enabled: $0) }
                ))
                Text("These names apply only to this combined part. Printed names in the score stay in the crops.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Toggle("Show Part Name In Header", isOn: Binding(
                    get: { document.project.projectSettings.showPartNameInHeader },
                    set: { document.updateProjectShowPartNameInHeader($0) }
                ))
            }
        }
    }

    private var rectificationSection: some View {
        inspectorCard(title: "Rectification") {
            VStack(alignment: .leading, spacing: 8) {
                if document.isAutoEstimatingPageRectifications {
                    Text(
                        "Auto-rectifying \(document.rectificationAutoProgress?.completedPageCount ?? 0) of \(document.rectificationAutoProgress?.totalPageCount ?? 0) pages in the background."
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if document.isEditingPageRectification {
                    Text("Drag the four corners on the page, then click Done.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if document.currentPageRectification != nil {
                    Text("A rectification is saved for this page.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button("Auto Rectify Page") {
                        document.autoEstimateCurrentPageRectification()
                    }
                    .disabled(document.canAutoEstimateCurrentPageRectification == false)
                    .help("Estimate page alignment and perspective for the current page; this does not extract parts.")

                    Button("Auto Rectify All") {
                        document.autoEstimateAllPageRectifications()
                    }
                    .disabled(document.canAutoEstimateAllPageRectifications == false)
                    .help("Estimate page alignment and perspective for every source page; this does not extract parts.")
                }
                HStack {
                    Button(document.isEditingPageRectification ? "Done" : "Manual") {
                        document.setPageRectificationEditing(document.isEditingPageRectification == false)
                    }
                    .disabled(document.pdfDocument == nil || document.isAutoEstimatingPageRectifications)
                    .help(
                        document.isEditingPageRectification
                            ? "Finish manual rectification editing."
                            : "Adjust the current page rectification by dragging its four corners."
                    )

                    Button("Clear", role: .destructive) {
                        document.clearCurrentPageRectification()
                    }
                    .disabled(document.currentPageRectification == nil || document.isAutoEstimatingPageRectifications)
                    .help("Remove the saved rectification for the current page.")
                }
            }
        }
    }

    private var projectInfoSection: some View {
        inspectorCard(title: "Project Info") {
            inspectorRow(label: "Source PDF", value: document.project.sourceFilename ?? "Not imported")
            inspectorRow(label: "Pages", value: "\(document.project.pageCount)")
            inspectorRow(label: "Parts", value: "\(document.project.parts.count)")
            if !document.project.combinedParts.isEmpty {
                inspectorRow(label: "Combined Parts", value: "\(document.project.combinedParts.count)")
            }
        }
    }

    private func inspectorCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func partSection(_ part: PartModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let group = document.selectedCombination {
                Label("Combined Part", systemImage: "square.stack.3d.up")
                    .font(.headline)
                Text(group.output.name).fontWeight(.medium)
                ForEach(group.memberIDs, id: \.self) { id in
                    if let member = document.part(withID: id) {
                        Button {
                            document.selectPart(id)
                        } label: {
                            HStack {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(member.swiftUIColor)
                                    .frame(width: 12, height: 12)
                                Text(member.name)
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Open \(member.name) to adjust its crops.")
                    }
                }
            } else {
                Text("Selected Part")
                    .font(.headline)
                TextField(
                    "Part name",
                    text: Binding(
                        get: { document.part(withID: part.id)?.name ?? part.name },
                        set: { document.updatePartName(part.id, name: $0) }
                    )
                )

                ColorPicker(
                    "Color",
                    selection: Binding(
                        get: { document.part(withID: part.id)?.swiftUIColor ?? part.swiftUIColor },
                        set: { document.updatePartColor(part.id, color: NSColor($0)) }
                    ),
                    supportsOpacity: false
                )
            }

            if document.project.projectSettings.headerDisplayMode == .typed {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Title Override")
                        Spacer()
                    }
                    TextField(
                        "Use project title when empty",
                        text: Binding(
                            get: { document.part(withID: part.id)?.layoutSettings.titleText ?? part.layoutSettings.titleText },
                            set: { document.updatePartTitleText(part.id, titleText: $0) }
                        )
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Subtitle Override")
                        Spacer()
                    }
                    TextField(
                        "Use project subtitle when empty",
                        text: Binding(
                            get: { document.part(withID: part.id)?.layoutSettings.composerText ?? part.layoutSettings.composerText },
                            set: { document.updatePartComposerText(part.id, composerText: $0) }
                        )
                    )
                }
            } else {
                Text("This part will use the shared source header selection instead of typed title and subtitle text.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Divider()
            partLayoutControls(part)
            Divider()

            Toggle("Balance Page Fill", isOn: Binding(
                get: { document.part(withID: part.id)?.layoutSettings.balancePages ?? true },
                set: { document.updatePartBalancedPages(part.id, enabled: $0) }
            ))
            .help("Distribute complete systems between pages while keeping the selected scale and system gap.")

            if document.selectedCombination == nil {
                Toggle("Use Consistent Scale", isOn: Binding(
                    get: { document.part(withID: part.id)?.layoutSettings.useConsistentScale ?? true },
                    set: { document.updatePartConsistentScale(part.id, enabled: $0) }
                ))
                .help("Use one scale for this part's systems, preserving relative notation sizes from the source.")

                Divider()
                Button("Find & Compress Rests", systemImage: "wand.and.stars") {
                    document.autoDetectRestReplacements(partID: part.id)
                }
                .disabled(document.restAutoProgress != nil || document.sourcePDFData == nil)
                .help("Count and compress confidently recognized full-bar rest strips in this part. Original crops remain available.")
                Text("Whole-bar rests are counted on this Mac. Notes and uncertain passages keep their original notation.")
                    .font(.caption).foregroundStyle(.secondary)

                bandOrderSection(part)
            } else {
                Text("Combined parts use a consistent scale to keep barlines aligned.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func partLayoutControls(_ part: PartModel) -> some View {
        let currentPart = document.part(withID: part.id) ?? part
        let scope = currentPart.layoutSettings.usesSharedLayout
        let isShared = scope == true
        let scopeID = scope.map { $0 ? "shared" : "local" } ?? "legacy"
        let settings = currentPart.layoutSettings.resolved(in: document.project.projectSettings)
        let margins = settings.outputMargins(in: document.project.projectSettings)
        let averageMargin = (margins.leading + margins.trailing) / 2
        let asymmetricMargins = abs(margins.leading - margins.trailing) > 0.000001

        return VStack(alignment: .leading, spacing: 12) {
            Text(isShared ? "Score Layout" : "Part Override")
                .font(.headline)
            Text(isShared
                 ? "Scale, gap and side margins stay synchronized across parts. Parts with an override keep their own settings."
                 : "Scale, gap and side margins below apply only to this part.")
                .font(.caption).foregroundStyle(.secondary)

            Toggle("Customize This Part", isOn: Binding(
                get: { document.part(withID: part.id)?.layoutSettings.usesSharedLayout != true },
                set: { document.setPartLayoutOverride(part.id, enabled: $0) }
            ))
            .help("Turn on to give this part its own scale, system gap and side margins. Turn off to use the current score settings.")

            DeferredLayoutSlider(title: "Scale", value: settings.scale,
                range: 0.6...1.4, step: 0.05,
                format: { "\($0.formatted(.number.precision(.fractionLength(2))))×" },
                commit: { value in
                    guard let current = document.part(withID: part.id),
                          current.layoutSettings.usesSharedLayout == scope else { return }
                    document.updatePartScale(part.id, scale: value)
                })
                .id("scale-\(part.id)-\(scopeID)")

            if let info = document.previewScaleInfo, info.exceedsContentWidth {
                HStack {
                    Label("Fits Within Margins", systemImage: "exclamationmark.triangle")
                    Spacer()
                    Text("\(info.maximumSafeScale.formatted(.number.precision(.fractionLength(2))))×")
                        .monospacedDigit()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                Text("Your chosen Scale is applied. Music may extend into the margins or be cut off at the paper edge. Check Preview before exporting.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Scale applies as requested. Above 1.00, blank source side margins are removed when possible.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            DeferredLayoutSlider(title: "Side Margins", value: averageMargin,
                range: 0...144, step: 3,
                format: { value in
                    if asymmetricMargins && abs(value - averageMargin) < 0.000001 {
                        return "L \(margins.leading.formatted(.number.precision(.fractionLength(0...1)))) · R \(margins.trailing.formatted(.number.precision(.fractionLength(0...1)))) pt"
                    }
                    return "\(Int(value)) pt"
                },
                commit: { value in
                    guard let current = document.part(withID: part.id),
                          current.layoutSettings.usesSharedLayout == scope else { return }
                    document.updatePartSideMargins(part.id, points: value)
                })
                .id("side-margins-\(part.id)-\(scopeID)")
                .help("Left and right output-page margins. Smaller margins give the music more width.")
            if asymmetricMargins {
                Text("Left and right margins differ. Moving the slider sets both.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !isShared && (currentPart.layoutSettings.sideMarginPoints != nil || currentPart.layoutSettings.sideMarginOverride != nil) {
                Button("Use Project Margins") { document.updatePartSideMargins(part.id, points: nil) }
                    .font(.caption)
            }

            DeferredLayoutSlider(title: "System Gap", value: settings.interSystemGap,
                range: PartLayoutSettings.systemGapRange, step: 2, format: { "\(Int($0)) pt" },
                commit: { value in
                    guard let current = document.part(withID: part.id),
                          current.layoutSettings.usesSharedLayout == scope else { return }
                    document.updatePartGap(part.id, gap: value)
                })
                .id("gap-\(part.id)-\(scopeID)")
            Text("Spacing is kept at the selected value. Larger gaps may add pages.")
                .font(.caption).foregroundStyle(.secondary)

            if document.project.parts.contains(where: { $0.layoutSettings.usesSharedLayout != true }) ||
                document.project.combinedParts.contains(where: { $0.output.layoutSettings.usesSharedLayout != true }) {
                Button("Use These Settings for All Parts") {
                    document.applyPartLayoutToAllParts(part.id)
                }
                .help("Use this part's scale, system gap and side margins throughout the score, replacing every part override. You can undo this change.")
            }
        }
    }

    private func selectedBandSection(_ band: BandModel) -> some View {
        let currentBand = document.band(withID: band.id) ?? band

        return inspectorCard(title: "Selected Band") {
            inspectorRow(label: "Page", value: "\(currentBand.pageIndex + 1)")
            if let rest = currentBand.generatedRest {
                inspectorRow(label: "Source system", value: "\(rest.sourceSystemIndex + 1)")
                Text("This instrument has no printed staff in this system. Its counted rest keeps the part in time with the score.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
            inspectorRow(
                label: "Top Crop",
                value: currentBand.topFraction.formatted(.percent.precision(.fractionLength(0)))
            )
            inspectorRow(
                label: "Bottom Crop",
                value: currentBand.bottomFraction.formatted(.percent.precision(.fractionLength(0)))
            )

            VStack(alignment: .leading, spacing: 8) {
                Stepper("Extra context: \(Int(cropExpansionPoints)) pt per side",
                        value: $cropExpansionPoints, in: 1...36, step: 1)
                Button("Expand Crop", systemImage: "arrow.up.left.and.arrow.down.right") {
                    document.expandBandCrop(band.id, by: cropExpansionPoints)
                }
                .disabled(document.pdfDocument?.page(at: currentBand.pageIndex) == nil ||
                          (currentBand.topFraction == 0 && currentBand.bottomFraction == 1 &&
                           currentBand.leftFraction == 0 && currentBand.rightFraction == 0))
                .help("Move all four crop edges outward by this amount, stopping at the page edges. Repeat if more context is needed, or undo the expansion.")
                Text("Keep neighboring notation when it protects target notes. Expand, then compare the source and Preview; extra space alone does not guarantee a complete part.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !currentBand.exclusions.isEmpty {
                    Text("Whiteout areas still hide ink inside this crop. Review or delete them below to restore it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            }

            Toggle(
                "Include In Output",
                isOn: Binding(
                    get: { (document.band(withID: band.id) ?? band).excluded == false },
                    set: { document.toggleBandExclusion(band.id, excluded: !$0) }
                )
            )

            Divider()

            if currentBand.generatedRest != nil {
                GeneratedRestEditor(band: currentBand) { count, join in
                    document.updateBandGeneratedRest(band.id, barCount: count, joinWithPrevious: join)
                }.id(currentBand.id)
            } else {
            BandRestEditor(band: currentBand, isDetecting: document.restAutoProgress != nil, findRest: {
                document.autoDetectRestReplacements(bandIDs: [band.id])
            }) { count, join in
                document.updateBandRestReplacement(band.id, barCount: count, joinWithPrevious: join)
            }
            .id(currentBand.id)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Editorial Label").font(.subheadline.weight(.semibold))
                TextField("Optional direction or source reference", text: Binding(
                    get: { (document.band(withID: band.id) ?? band).editorialLabel },
                    set: { document.updateBandEditorialLabel(band.id, label: $0) }
                ), axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                Text("Printed above this band. Long labels wrap to keep every word.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Start on New Page", isOn: Binding(
                    get: { (document.band(withID: band.id) ?? band).pageBreakBefore },
                    set: { document.updateBandPageBreakBefore(band.id, pageBreakBefore: $0) }
                ))
            }

            Divider()

            if currentBand.generatedRest == nil { bandExclusionsSection(currentBand) }

            if !currentBand.sourceMarkings.isEmpty {
                Divider()
                Text("Shared Score Markings").font(.subheadline.weight(.semibold))
                Text("Copied directions keep their horizontal position and appear above or below this system.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(currentBand.sourceMarkings.indices, id: \.self) { index in
                    HStack {
                        Text("Marking \(index + 1) · \(currentBand.sourceMarkings[index].isBelow == true ? "Below" : "Above")")
                        Spacer()
                        Button("Remove", role: .destructive) {
                            var markings = (document.band(withID: band.id) ?? band).sourceMarkings
                            guard markings.indices.contains(index) else { return }
                            markings.remove(at: index)
                            document.updateBandSourceMarkings(band.id, markings: markings)
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Bar Number")
                    .font(.subheadline.weight(.semibold))

                Picker(
                    "Bar Number Mode",
                    selection: Binding(
                        get: { (document.band(withID: band.id) ?? band).barNumberMode },
                        set: { document.updateBandBarNumberMode(band.id, mode: $0) }
                    )
                ) {
                    ForEach(BarNumberMode.allCases.filter { currentBand.generatedRest == nil || $0 != .automatic }) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch currentBand.barNumberMode {
                case .automatic:
                    Text(automaticBarNumberDescription(for: currentBand))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button("Refresh Auto Detection") {
                        document.refreshBarNumber(for: band.id)
                    }
                    .disabled(document.pdfDocument == nil)
                case .manual:
                    HStack {
                        Text("Value")
                            .foregroundStyle(.secondary)

                        TextField(
                            "Bar number",
                            text: barNumberText(currentBand.barNumberValue) {
                                document.updateBandBarNumberValue(band.id, value: $0)
                            }
                        )
                        .frame(width: 90)
                        .id(band.id)
                    }

                    if currentBand.scoreSystemIndex != nil && !currentBand.excluded {
                        Button("Apply to Whole System") { document.applyBarNumberToSystem(band.id) }
                            .disabled(currentBand.displayedBarNumber == nil)
                            .help("Replace bar numbers on every included part in this system. You can undo this in one step.")
                    }
                    Text("Use a number from this system or type your own. Leave it blank to skip printing a number.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .hidden:
                    Text("This band will not show a bar-number badge on the source pane or in exported output.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                reviewNumbersButton
            }

            Divider()

            Button("Delete Band", role: .destructive) {
                document.deleteBand(band.id)
            }
        }
    }

    private func bandOrderSection(_ part: PartModel) -> some View {
        let outputBands = document.outputBands(for: part.id)
        let excludedCount = document.project.sortedBands(for: part.id).count - outputBands.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Output Order")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Button("Refresh Auto") {
                    document.refreshAutomaticBarNumbers(for: part.id)
                }
                .disabled(outputBands.isEmpty || document.pdfDocument == nil)
            }

            if document.selectedBand == nil && !outputBands.isEmpty { reviewNumbersButton }
            Text("Bands now follow score order within the part. Click a row to jump to that band on the source page.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if outputBands.isEmpty {
                Text(excludedCount > 0 ? "All bands for this part are currently excluded." : "No included bands yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(outputBands.enumerated()), id: \.element.id) { index, band in
                        bandOrderRow(band, position: index + 1)
                    }
                }
            }

            if excludedCount > 0 {
                Text("\(excludedCount) excluded band\(excludedCount == 1 ? "" : "s") omitted from output order.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private enum ExclusionEdge: String {
        case top = "Top"
        case bottom = "Bottom"
        case left = "Left"
        case right = "Right"
    }

    private func bandExclusionsSection(_ band: BandModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Whiteout Areas")
                .font(.subheadline.weight(.semibold))
            Text("Only hide ink after checking that no target notation overlaps it. Keep neighboring notation when uncertain; deleting an area restores the source ink.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(Array(band.exclusions.enumerated()), id: \.element.id) { index, exclusion in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Area \(index + 1)").font(.caption.weight(.semibold))
                        Spacer()
                        Button("Delete Area", systemImage: "trash", role: .destructive) {
                            let current = document.band(withID: band.id) ?? band
                            document.updateBandExclusions(band.id, exclusions: current.exclusions.filter { $0.id != exclusion.id })
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                    HStack {
                        exclusionCoordinateField(.top, band: band, exclusionID: exclusion.id)
                        exclusionCoordinateField(.bottom, band: band, exclusionID: exclusion.id)
                    }
                    HStack {
                        exclusionCoordinateField(.left, band: band, exclusionID: exclusion.id)
                        exclusionCoordinateField(.right, band: band, exclusionID: exclusion.id)
                    }
                    if !exclusion.isValid(in: band) {
                        Text("This area must fit inside the selected crop.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }

            if !band.exclusions.isEmpty {
                Text("Edges are page percentages, measured from the top left.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Button("Add Whiteout Area", systemImage: "rectangle.dashed") {
                let current = document.band(withID: band.id) ?? band
                let width = 1 - current.leftFraction - current.rightFraction
                let height = current.bottomFraction - current.topFraction
                guard width > 0, height > 0 else { return }
                let area = BandExclusion(topFraction: current.topFraction,
                                         bottomFraction: current.topFraction + height * 0.18,
                                         leftFraction: 1 - current.rightFraction - width * 0.12,
                                         rightFraction: current.rightFraction)
                document.updateBandExclusions(band.id, exclusions: current.exclusions + [area])
            }
        }
    }

    private func exclusionCoordinateField(_ edge: ExclusionEdge, band: BandModel, exclusionID: UUID) -> some View {
        HStack(spacing: 4) {
            Text(edge.rawValue).font(.caption).frame(width: 42, alignment: .leading)
            TextField(edge.rawValue, value: exclusionCoordinateBinding(edge, band: band, exclusionID: exclusionID),
                      format: .number.precision(.fractionLength(2)))
                .textFieldStyle(.roundedBorder)
                .font(.caption.monospacedDigit())
            Text("%").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func exclusionCoordinateBinding(_ edge: ExclusionEdge, band: BandModel, exclusionID: UUID) -> Binding<Double> {
        Binding(
            get: {
                guard let area = (document.band(withID: band.id) ?? band).exclusions.first(where: { $0.id == exclusionID }) else { return 0 }
                switch edge {
                case .top: return area.topFraction * 100
                case .bottom: return area.bottomFraction * 100
                case .left: return area.leftFraction * 100
                case .right: return (1 - area.rightFraction) * 100
                }
            },
            set: { percent in
                guard percent.isFinite else { return }
                let current = document.band(withID: band.id) ?? band
                var areas = current.exclusions
                guard let index = areas.firstIndex(where: { $0.id == exclusionID }) else { return }
                let value = percent / 100
                let minimumSize = min(current.bottomFraction - current.topFraction,
                                      1 - current.leftFraction - current.rightFraction) * 0.001
                switch edge {
                case .top:
                    areas[index].topFraction = max(current.topFraction, min(value, areas[index].bottomFraction - minimumSize))
                case .bottom:
                    areas[index].bottomFraction = min(current.bottomFraction, max(value, areas[index].topFraction + minimumSize))
                case .left:
                    areas[index].leftFraction = max(current.leftFraction, min(value, 1 - areas[index].rightFraction - minimumSize))
                case .right:
                    areas[index].rightFraction = max(current.rightFraction, min(1 - value, 1 - areas[index].leftFraction - minimumSize))
                }
                document.updateBandExclusions(band.id, exclusions: areas)
            }
        )
    }

    private func bandOrderRow(_ band: BandModel, position: Int) -> some View {
        let isSelected = document.selectedBandID == band.id

        return Button {
            document.revealBand(band.id)
        } label: {
            HStack(spacing: 12) {
                Text("\(position)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 18, alignment: .trailing)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Page \(band.pageIndex + 1)")
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    Text(bandPositionDescription(for: band))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "scope")
                        .foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
    }

    private func bandPositionDescription(for band: BandModel) -> String {
        if let rest = band.generatedRest {
            return "System \(rest.sourceSystemIndex + 1) • \(rest.barCount) bars of inserted rest" + (rest.startBarNumber.map { " • Bar \($0)" } ?? "")
        }
        let normalizedBand = band.normalized()
        let topPercent = Int((normalizedBand.topFraction * 100).rounded())
        let bottomPercent = Int((normalizedBand.bottomFraction * 100).rounded())
        let barDescription: String
        if let barNumber = band.displayedBarNumber {
            barDescription = " • Bar \(barNumber)"
        } else {
            barDescription = ""
        }
        let restDescription = band.restReplacement.map { " • \($0.barCount)-bar rest" } ?? ""
        return "Top \(topPercent)% • Bottom \(bottomPercent)%\(barDescription)\(restDescription)"
    }

    private var reviewNumbersButton: some View {
        Button("Review Bar Numbers…") { reviewingBarNumbers = true }
            .help("Set up manual numbers across pages for the selected instrument or all parts.")
    }

    private func automaticBarNumberDescription(for band: BandModel) -> String {
        guard let value = band.barNumberValue else {
            return "No system-start number found yet for this band. You can refresh detection or switch to Manual."
        }

        let method = band.barNumberDetectionMethod?.title ?? "Auto"
        if let confidence = band.barNumberConfidence {
            return "Detected \(value) via \(method) (\(Int((confidence * 100).rounded()))% confidence)."
        }

        return "Detected \(value) via \(method)."
    }

    private func placeholderSection(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            Text(body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func inspectorRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(.subheadline)
    }
}

private struct GeneratedRestEditor: View {
    let band: BandModel
    let apply: (Int, Bool) -> Void
    @State private var countText = ""
    @State private var joinWithPrevious = false

    private var count: Int? {
        guard let value = Int(countText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...999).contains(value) else { return nil }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Inserted Rest").font(.subheadline.weight(.semibold))
            HStack {
                Text("Bars of rest")
                TextField("Count", text: $countText).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Inserted bars of rest")
                    .onSubmit { if let count { apply(count, joinWithPrevious) } }
            }
            Toggle("Join with previous rest", isOn: $joinWithPrevious)
            Text("Consecutive rests join by default. Cues, directions and page breaks keep them separate.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Update Rest") { if let count { apply(count, joinWithPrevious) } }
                .disabled(count == nil || (count == band.generatedRest?.barCount
                    && joinWithPrevious == (band.generatedRest?.joinsWithPrevious ?? true)))
            Text("Use 1–999 bars. No source crop exists for this silent instrument.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear(perform: load)
        .onChange(of: band.id) { load() }
        .onChange(of: band.generatedRest) { load() }
    }

    private func load() {
        countText = band.generatedRest.map { String($0.barCount) } ?? ""
        joinWithPrevious = band.generatedRest?.joinsWithPrevious ?? true
    }
}

private struct BandRestEditor: View {
    let band: BandModel
    let isDetecting: Bool
    let findRest: () -> Void
    let apply: (Int?, Bool) -> Void
    @State private var countText: String
    @State private var joinWithPrevious: Bool
    @State private var expanded: Bool

    init(band: BandModel, isDetecting: Bool, findRest: @escaping () -> Void, apply: @escaping (Int?, Bool) -> Void) {
        self.band = band
        self.isDetecting = isDetecting
        self.findRest = findRest
        self.apply = apply
        _countText = State(initialValue: band.restReplacement.map { String($0.barCount) } ?? "")
        _joinWithPrevious = State(initialValue: band.restReplacement?.joinWithPrevious ?? true)
        _expanded = State(initialValue: band.restReplacement != nil)
    }

    private var count: Int? {
        guard let value = Int(countText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (2...999).contains(value) else { return nil }
        return value
    }

    var body: some View {
        DisclosureGroup("Multi-bar Rest", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let replacement = band.restReplacement {
                    Text("This strip: \(replacement.barCount) bars of rest. The source crop is saved.")
                        .font(.caption).foregroundStyle(.secondary)
                    if replacement.sourceContext != nil {
                        Text("Printed opening and ending context is retained.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Restore Original Crop") { apply(nil, false) }
                } else {
                    Button("Count & Compress This Strip", action: findRest)
                        .disabled(isDetecting || band.excluded)
                    Text("Find full-bar rests automatically. Notes, internal changes and uncertain passages stay unchanged.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup("Set Count Manually") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Bars of rest")
                            TextField("Count", text: $countText)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Bars of rest")
                                .onSubmit { if let count { apply(count, joinWithPrevious) } }
                        }
                        if band.restReplacement?.sourceContext == nil {
                            Toggle("Join with previous rest", isOn: $joinWithPrevious)
                                .help("Combine adjacent manually counted rests when no marking, page break or conflicting bar number separates them.")
                        }
                        Button(band.restReplacement == nil ? "Replace with Rest" : "Update Rest") {
                            if let count { apply(count, joinWithPrevious) }
                        }.disabled(count == nil || band.excluded || isDetecting)
                        Text("Use 2–999 whole resting bars. Keep source notation for internal changes, repeats, cues or fermatas.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 6)
                }
            }
            .padding(.top, 6)
        }
        .onChange(of: band.restReplacement) {
            countText = band.restReplacement.map { String($0.barCount) } ?? ""
            joinWithPrevious = band.restReplacement?.joinWithPrevious ?? true
        }
    }
}

struct RestAutoStatusView: View {
    @ObservedObject var document: PartsmithDocument

    var body: some View {
        if let progress = document.restAutoProgress {
            HStack(spacing: 8) {
                ProgressView(value: progress.fractionComplete).frame(width: 100)
                Text("Finding full-bar rests: \(progress.completedBands) of \(progress.totalBands) strips")
                Button("Cancel") { document.cancelAutoDetectRestReplacements() }
            }.font(.caption)
        } else if let status = document.restAutoStatus {
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Dragging changes only this small control. One final document edit creates
/// one undo action and one new preview, regardless of how far the knob moved.
private struct DeferredLayoutSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let commit: (Double) -> Void
    @State private var draft: Double
    @State private var isEditing = false
    @State private var pendingKeyboardCommit: DispatchWorkItem?

    init(title: String, value: Double, range: ClosedRange<Double>, step: Double,
         format: @escaping (Double) -> String, commit: @escaping (Double) -> Void) {
        self.title = title
        self.value = value
        self.range = range
        self.step = step
        self.format = format
        self.commit = commit
        _draft = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(format(draft)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { draft }, set: { newValue in
                draft = newValue
                pendingKeyboardCommit?.cancel()
                // Keyboard/accessibility changes may have no drag callback.
                // The next main-loop turn also lets a mouse-down callback run
                // before deciding whether this change needs its own commit.
                let work = DispatchWorkItem { if !isEditing { commitDraft() } }
                pendingKeyboardCommit = work
                DispatchQueue.main.async(execute: work)
            }), in: range, step: step, onEditingChanged: { editing in
                pendingKeyboardCommit?.cancel()
                isEditing = editing
                if !editing { commitDraft() }
            })
            .accessibilityLabel(title)
            .accessibilityValue(format(draft))
            .help("The preview updates when you release the slider.")
        }
        .onChange(of: value) {
            guard !isEditing else { return }
            pendingKeyboardCommit?.cancel()
            draft = value
        }
        .onDisappear {
            pendingKeyboardCommit?.cancel()
            if !isEditing { commitDraft() }
        }
    }

    private func commitDraft() {
        guard abs(draft - value) > 0.000001 else { return }
        commit(draft)
    }
}
