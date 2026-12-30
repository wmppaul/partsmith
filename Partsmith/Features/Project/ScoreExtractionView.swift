import AppKit
import PDFKit
import SwiftUI

struct ScoreExtractionView: View {
    @ObservedObject var document: PartsmithDocument
    var onClose: () -> Void
    var onShowScore: () -> Void
    var onFinishPickingNames: () -> Void
    @State private var profile = ScoreExtractionProfile(parts: [], cropMode: "compact")
    @State private var review: ScoreDetectionReview?
    @State private var selectedPage = 0
    @State private var pageImage: CGImage?
    @State private var selectedStaves = Set<Int>()
    @State private var correctionSystem = 1
    @State private var lastSystemByPage: [Int: Int] = [:]
    @State private var correctionPart = ""
    @State private var assigningSystems = false
    @State private var previewFitsWidth = false
    @State private var previewZoom = 1.0
    @State private var selectionAnchor: Int?
    @State private var staffSelectionDrag: ScoreStaffRangeSelection?
    @State private var keepOutMode = false
    @State private var keepOutPreview: Set<Int>?
    @State private var keepOutHistory: [Int: [Set<Int>]] = [:]
    @State private var printedPartIDs = Set<String>()
    @State private var systemStaffCounts: [String: Int] = [:]
    @State private var systemFirstBar = ""
    @State private var systemBarCount = ""
    @StateObject private var barCountRequest = ScoreSystemBarCountRequest()
    @State private var pendingBarCount: (id: UUID, context: BarCountContext)?
    @State private var barCountFieldContext: BarCountContext?
    @State private var barCountNotice: String?
    @State private var assignmentStatus: String?
    @State private var pendingTemplateSelection: ScoreSystemTemplateMatcher.Suggestion?
    @State private var templateFocusBounds: [Double]?
    @State private var templateFocusID: UUID?
    @State private var movementTitle = ""
    @State private var replaceListOnNextPick = false
    @State private var pickedInstrumentList = ScoreInstrumentPickList()
    @State private var pickStatus: String?
    @State private var deskewRunID: UUID?
    @State private var deskewStatus: String?
    @State private var showingDetectorNotes = false
    @State private var focusedCropID: String?
    @State private var errorMessage: String?
    @State private var findPrintedHeader = true
    @State private var requestedHeaderPage: Int?
    @AppStorage("automaticallyCompressRestStrips") private var compressRests = true
    @AppStorage("copySharedDirectionsInAuto") private var copyDirections = true
    @State private var focusedDirectionPage: Int?
    @State private var focusedDirectionBounds: [Double]?
    @State private var includeSuggestedHeader = true
    @State private var headerPreviewImage: CGImage?
    @State private var headerSourceImage: CGImage?
    @State private var headerSourcePageIndex: Int?
    @State private var usesAllPages = true
    @State private var selectedInputPages = Set<Int>()
    @State private var pageRangeText = ""
    @State private var pageRangeInvalid = false
    @StateObject private var thumbnails = ScoreInputThumbnails()

    private struct BarCountContext: Equatable {
        var pageIndex: Int
        var systemNumber: Int
        var staffIDs: Set<Int>
    }
    private var currentBarCountContext: BarCountContext {
        BarCountContext(pageIndex: selectedPage, systemNumber: correctionSystem, staffIDs: selectedStaves)
    }

    private var sourcePageCount: Int { document.pdfDocument?.pageCount ?? 0 }
    private var inputPages: Set<Int> { usesAllPages ? Set(0..<sourcePageCount) : selectedInputPages }
    private var inputPagesValid: Bool { (usesAllPages || !pageRangeInvalid) && !inputPages.isEmpty }

    private var proposedHeader: SourceHeaderSelection? {
        guard let review, let header = review.suggestedSourceHeader,
              review.canUseHeader(on: header.pageIndex) else { return nil }
        return header
    }
    private var displayedHeader: SourceHeaderSelection? { document.headerSelection ?? proposedHeader }

    private var hasSourceCrops: Bool { !document.project.bands.isEmpty || document.project.projectSettings.headerSelection != nil }
    private var isRunning: Bool { document.scoreDetectionProgress != nil || document.isAutoEstimatingPageRectifications }
    private var currentAnalysis: ScorePageAnalysis? { review?.analyses.first { $0.pageIndex == selectedPage } }
    private var currentPlan: ScorePagePlan? { review?.plan.pages.first { $0.pageIndex == selectedPage } }
    private struct DirectionCopy: Identifiable {
        var band: ScorePlannedBand
        var index: Int
        var marking: ScoreSourceMarking
        var label: String
        var ending: ScoreSharedEnding?
        var id: String { "\(band.id)-direction-\(index)" }
        var bounds: [Double] { [marking.leftFraction, marking.topFraction, 1 - marking.rightFraction, marking.bottomFraction] }
        var boundsKey: String { bounds.map { String(format: "%.9f", $0) }.joined(separator: ":") }
    }
    private var currentDirectionCopies: [DirectionCopy] {
        (currentPlan?.assignments ?? []).flatMap { band in
            band.sourceMarkings.enumerated().map { index, marking in
                let bounds = [marking.leftFraction, marking.topFraction, 1 - marking.rightFraction, marking.bottomFraction]
                let headings = currentAnalysis?.sharedHeadings ?? []
                let heading = (ScoreSharedHeading.coalesced(headings) + headings).first { sameBounds($0.bounds, bounds) }?.recognizedText
                let navigation = currentAnalysis?.sharedNavigation?.first { sameBounds($0.bounds, bounds) }?.recognizedText
                let ending = currentAnalysis?.sharedEndings?.first {
                    $0.systemIndex == band.systemIndex && sameBounds($0.bounds, bounds)
                }
                return DirectionCopy(band: band, index: index, marking: marking,
                    label: heading ?? ending?.label
                        ?? navigation.map { $0.isEmpty ? "Printed repeat symbol" : $0 } ?? "Printed source marking",
                    ending: ending)
            }
        }
    }
    private func sameBounds(_ left: [Double], _ right: [Double]) -> Bool {
        left.count == 4 && right.count == 4 && zip(left, right).allSatisfy { abs($0 - $1) < 1e-7 }
    }
    private struct DetectorNote: Identifiable {
        var id: String
        var title: String
        var warnings: [String]
    }
    private var currentDetectorNotes: [DetectorNote] {
        let staves = currentAnalysis?.staves ?? []
        let assignments = currentPlan?.assignments ?? []
        var notes = assignments.compactMap { band -> DetectorNote? in
            // Reviewed assignments still inherit detector evidence for their staves.
            let warnings = Array(Set(band.warnings + staves.filter { band.candidateIDs.contains($0.id) }.flatMap(\.warnings))).sorted()
            return warnings.isEmpty ? nil : DetectorNote(id: band.id,
                title: "\(partName(band.partID)) · \(systemLabel(band.systemIndex))", warnings: warnings)
        }
        let assignedIDs = Set(assignments.flatMap(\.candidateIDs))
        notes += staves.filter { !assignedIDs.contains($0.id) && !$0.warnings.isEmpty }.map {
            DetectorNote(id: "staff-\($0.id)", title: "Unassigned staff \($0.id + 1)", warnings: Array(Set($0.warnings)).sorted())
        }
        return notes
    }
    private var profileValid: Bool {
        let cropValues = [profile.topPaddingStaffSpaces, profile.bottomPaddingStaffSpaces,
                          profile.leftTrimPoints, profile.rightTrimPoints]
            + profile.parts.flatMap { [$0.topPaddingStaffSpaces, $0.bottomPaddingStaffSpaces] }
        return !profile.parts.isEmpty && profile.parts.allSatisfy { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.staffCount > 0 }
            && Set(profile.parts.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }).count == profile.parts.count
            && cropValues.compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Auto Extract Parts").font(.title2.bold())
                    Text("Set the instrument order, then find and assign staves throughout the score. Runs entirely on this Mac.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if review != nil {
                    Button("Change Setup") { review = nil; errorMessage = nil }
                }
            }
            if let progress = document.scoreDetectionProgress {
                VStack(spacing: 14) {
                    ProgressView(value: Double(progress.completedPages), total: Double(max(progress.totalPages, 1)))
                    if let phase = progress.directionPhase {
                        Text(phase.title)
                        if progress.totalPages > 0 { Text("\(progress.completedPages) of \(progress.totalPages) pages") }
                    } else {
                        Text("Analyzed \(progress.completedPages) of \(progress.totalPages) pages")
                    }
                    Text("Instrument names come from your setup. Uncertain page layouts will be flagged for review.")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let review {
                HSplitView {
                    pagePreview(review).frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    if assigningSystems {
                        systemAssignmentControls(review).frame(minWidth: 270, idealWidth: 290, maxWidth: 330)
                    } else {
                        reviewControls(review).frame(minWidth: 300, idealWidth: 350, maxWidth: 400)
                    }
                }
            } else {
                HSplitView {
                    inputPagePicker.frame(minWidth: 240, idealWidth: 260, maxWidth: 320)
                    setupControls.frame(minWidth: 460, maxWidth: .infinity)
                }
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button("Cancel") { cancelWork(); onClose() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let review {
                    Text("\(review.plan.parts.count) parts · \(review.plan.bands.count) bands")
                        .foregroundStyle(.secondary)
                    Button("Add Parts", action: applyReview)
                        .buttonStyle(.borderedProminent)
                        .disabled(!review.plan.canApply || review.plan.bands.isEmpty)
                } else {
                    if document.instrumentNameDraft != nil {
                        Text("Add or cancel the highlighted name on the score before running Auto.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if profile.parts.isEmpty {
                        Text("Choose the instruments above to enable Auto.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Button("Auto", action: runAuto).buttonStyle(.borderedProminent)
                        .disabled(!profileValid || !inputPagesValid || isRunning
                            || document.isRecognizingInstrumentName || document.instrumentNameDraft != nil)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 800, idealWidth: 1200, minHeight: 580, idealHeight: 820)
        .onAppear {
            if let saved = document.savedScoreProfile {
                profile = saved
            } else if !document.project.parts.isEmpty {
                profile.parts = document.project.parts.map { ScorePartDefinition(id: $0.id.uuidString, name: $0.name,
                    staffCount: $0.name.localizedCaseInsensitiveContains("piano") ? 2 : 1) }
            }
            correctionPart = profile.parts.first?.id ?? ""
            findPrintedHeader = document.headerSelection == nil && document.project.projectSettings.headerDisplayMode == .sourceSelection
            updateHeaderPreview()
            resetInputPages()
        }
        .onDisappear(perform: cancelWork)
        // Consume each result even while the score covers this window. Use the
        // publisher's value: @Published emits before the stored property changes.
        .onReceive(document.$instrumentNamePick) { pick in
            if let pick { receiveInstrumentNamePick(pick) }
        }
        .onChange(of: document.sourcePDFData) { requestedHeaderPage = nil; invalidateSourceReview(); resetInputPages() }
        .onChange(of: document.project.pageRectifications) { invalidateSourceReview(); refreshThumbnails() }
        .onChange(of: selectedPage) { oldPage, _ in
            lastSystemByPage[oldPage] = correctionSystem
            updatePageImage()
            if let pending = pendingTemplateSelection, pending.pageIndex == selectedPage {
                selectTemplateSuggestion(pending)
                pendingTemplateSelection = nil
            }
        }
        .onChange(of: review?.plan) { clearDirectionFocus() }
        .onChange(of: expectedSelectedStaffCount) { requestBarCountIfNeeded() }
        .onReceive(barCountRequest.$response) { response in
            guard let response, let pending = pendingBarCount,
                  pending.id == response.id, pending.context == currentBarCountContext,
                  assigningSystems, systemBarCount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            pendingBarCount = nil
            if let suggestion = response.suggestion {
                systemBarCount = String(suggestion.barCount)
                barCountNotice = "Suggested from printed barlines. Check pickups and split measures."
            } else {
                barCountNotice = "No clear count found. Enter the number of bars."
            }
        }
        .onChange(of: document.headerSelection) { updateHeaderPreview() }
    }

    private var inputPagePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pages to extract").font(.headline)
            Picker("Pages to extract", selection: $usesAllPages) {
                Text("All Pages").tag(true)
                Text("Selected Pages").tag(false)
            }.pickerStyle(.segmented)
            if !usesAllPages {
                TextField("For example: 1-8, 12", text: $pageRangeText)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Page range")
                    .onChange(of: pageRangeText) {
                        if let pages = ScoreInputPageSelection.parse(pageRangeText, pageCount: sourcePageCount) {
                            selectedInputPages = pages
                            pageRangeInvalid = false
                        } else { pageRangeInvalid = true }
                    }
                if pageRangeInvalid {
                    Text("Use page numbers from 1 to \(sourcePageCount), such as 1-4, 7.")
                        .font(.caption).foregroundStyle(.red)
                }
            }
            HStack {
                Button("Current Page") { setInputPages([document.currentPageIndex]) }
                Button("Clear") { setInputPages([]) }
                Spacer()
            }.controlSize(.small)
            Text("\(inputPages.count) of \(sourcePageCount) pages selected")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(0..<sourcePageCount, id: \.self) { page in
                        inputThumbnail(page)
                    }
                }.padding(5).id(thumbnails.generation)
            }
            Text("Click previews to choose pages. With Selected Pages, name selection opens the first included page. Deskew and Auto use these pages.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(.trailing, 12).disabled(isRunning)
    }

    private func inputThumbnail(_ page: Int) -> some View {
        let included = inputPages.contains(page)
        return Button {
            var pages = inputPages
            if included { pages.remove(page) } else { pages.insert(page) }
            setInputPages(pages)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Rectangle().fill(.white)
                    if let image = thumbnails.images[page] {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } else if thumbnails.failedPages.contains(page) {
                        Image(systemName: "doc").foregroundStyle(.gray)
                    } else { ProgressView().controlSize(.small) }
                }.frame(height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3)
                        .stroke(included ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: included ? 3 : 1))
                    .opacity(included ? 1 : 0.55)
                Label("Page \(page + 1)", systemImage: included ? "checkmark.circle.fill" : "circle")
                    .font(.caption).foregroundStyle(included ? Color.accentColor : .secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("Source page \(page + 1)")
            .accessibilityValue(included ? "Included" : "Not included")
            .help(included ? "Leave page \(page + 1) out of extraction" : "Include page \(page + 1)")
            .onAppear { thumbnails.request(page) }
    }

    private func setInputPages(_ pages: Set<Int>) {
        usesAllPages = false
        selectedInputPages = pages
        pageRangeText = ScoreInputPageSelection.formatted(pages)
        pageRangeInvalid = false
    }

    private func resetInputPages() {
        usesAllPages = true
        selectedInputPages = Set(0..<sourcePageCount)
        pageRangeText = ScoreInputPageSelection.formatted(selectedInputPages)
        pageRangeInvalid = false
        refreshThumbnails()
    }

    private func refreshThumbnails() {
        thumbnails.configure(data: document.sourcePDFData, rectifications: document.project.pageRectifications)
    }

    private var setupControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Straighten scanned pages (optional)").font(.headline)
                    Text("Deskew and align the pages before identifying instruments and staves. Existing page corrections are kept.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Deskew & Align Pages", systemImage: "viewfinder", action: deskewPages)
                            .buttonStyle(.borderedProminent).tint(.blue)
                            .disabled(isRunning || hasSourceCrops || !inputPagesValid)
                        if let progress = document.rectificationAutoProgress {
                            ProgressView(value: progress.fractionComplete).frame(width: 140)
                            Text("\(progress.completedPageCount) of \(progress.totalPageCount) pages").foregroundStyle(.secondary)
                        }
                    }
                    if hasSourceCrops {
                        Text("This project already has crops or a selected header. Page alignment can be adjusted in the Inspector.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let deskewStatus { Text(deskewStatus).font(.callout).foregroundStyle(.secondary) }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                Text("2. Choose the instruments").font(.headline)
                VStack(alignment: .leading, spacing: 10) {
                    Text(profile.parts.isEmpty
                        ? "First, tell Partsmith which instruments to extract."
                        : "Keep the instruments in the same top-to-bottom order as the score.")
                        .font(.callout.weight(.medium))
                    Text("Select each instrument in one system, from top to bottom. Click its printed name, or drag a box beside an unnamed staff and type a name. Then choose Done — Back to Auto Extract on the score.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if document.isPickingInstrumentNames {
                            Button("Continue Selecting on Score", systemImage: "cursorarrow.click", action: onShowScore)
                                .buttonStyle(.borderedProminent)
                            Button("Done Selecting", action: onFinishPickingNames)
                                .disabled(document.isRecognizingInstrumentName || document.instrumentNameDraft != nil)
                        } else {
                            Button(profile.parts.isEmpty ? "Select Instrument Names on Score" : "Add Names from Score",
                                   systemImage: "cursorarrow.click") {
                                startPickingNames(replacingList: false)
                            }.buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("selectInstrumentNames")
                            if !profile.parts.isEmpty {
                                Menu("More") {
                                    Button("Replace List from Score") { startPickingNames(replacingList: true) }
                                }.fixedSize().help("Start a replacement list by selecting printed names")
                            }
                        }
                    }.disabled(isRunning)
                    Text("Printed and typed names stay editable. Repeated names in different places become separate numbered parts.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                Text("You can also use a starting profile or enter names below. Use two staves for a piano grand staff; every name and staff count stays editable.")
                    .font(.callout).foregroundStyle(.secondary)
                Menu("Use a Starting Profile") {
                    Button("String Quartet") { setProfile([("Violin I", 1), ("Violin II", 1), ("Viola", 1), ("Cello", 1)]) }
                    Button("Clarinet Trio") { setProfile([("Clarinet in A", 1), ("Cello", 1), ("Piano", 2)]) }
                    Button("Voice and Piano") { setProfile([("Voice", 1), ("Piano", 2)], lyricIndices: [0]) }
                    Button("SATB Choir") { setProfile([("Soprano", 1), ("Alto", 1), ("Tenor", 1), ("Bass", 1)], lyricIndices: [0, 1, 2, 3]) }
                }
                if document.isPickingInstrumentNames, let pickStatus {
                    Text(pickStatus).font(.callout).foregroundStyle(.secondary)
                } else if !profile.parts.isEmpty {
                    Text("\(profile.parts.count) instruments. Review the names and staff counts below, then choose Auto.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(profile.parts.indices, id: \.self) { index in
                    HStack {
                        Text("\(index + 1).").frame(width: 24)
                        TextField("Instrument name", text: $profile.parts[index].name).textFieldStyle(.roundedBorder)
                        Stepper(profile.parts[index].staffCount == 1 ? "1 staff" : "\(profile.parts[index].staffCount) staves",
                                value: $profile.parts[index].staffCount, in: 1...4).frame(width: 140)
                        Toggle("Lyrics", isOn: Binding(get: { profile.parts[index].hasLyrics ?? false },
                            set: { profile.parts[index].hasLyrics = $0 })).toggleStyle(.checkbox)
                            .help("Search below this part for lyric rows and keep their complete letters. Review additional verses and shared directions.")
                        Button { profile.parts.swapAt(index, index - 1) } label: { Image(systemName: "arrow.up") }
                            .disabled(index == 0).help("Move this instrument up in the source score order")
                        Button { profile.parts.remove(at: index) } label: { Image(systemName: "minus.circle") }
                            .disabled(profile.parts.count == 1).help("Remove instrument")
                    }
                }
                Button("Add Instrument", systemImage: "plus") {
                    profile.parts.append(ScorePartDefinition(id: UUID().uuidString, name: "New Instrument", staffCount: 1))
                }
                Toggle("Instrument layout changes between systems", isOn: Binding(
                    get: { profile.requiresSystemAssignment ?? false },
                    set: { profile.requiresSystemAssignment = $0 }))
                    .toggleStyle(.checkbox)
                Text("For scores that hide silent instruments, Auto finds the staves, then you choose the printed instruments for each system and enter its bar count. Absent instruments receive counted rests.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Text("3. Printed score header").font(.headline)
                if document.headerSelection != nil {
                    Text("Your existing header selection will be kept.").foregroundStyle(.secondary)
                    Button("Adjust Header on Score") { editHeaderOnScore() }
                } else {
                    Toggle("Find the printed title and composer automatically", isOn: $findPrintedHeader)
                        .toggleStyle(.checkbox)
                    if findPrintedHeader {
                        Picker("Header page", selection: $requestedHeaderPage) {
                            Text("Auto — First selected music page").tag(Int?.none)
                            ForEach(0..<sourcePageCount, id: \.self) { page in
                                Text("Page \(page + 1)").tag(Optional(page))
                            }
                        }.pickerStyle(.menu)
                        Text("Choose any PDF page, even one outside the extraction range. Preview the title and composer before adding them to the first page of each part.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                Toggle("Copy detected tempos, repeats and paired endings (experimental)", isOn: $copyDirections)
                    .toggleStyle(.checkbox).disabled(profile.requiresSystemAssignment == true)
                Text(profile.requiresSystemAssignment == true
                    ? "Automatic direction copying currently requires a consistent instrument layout. Shared markings remain editable after adding parts."
                    : "Copies printed tempos, repeat directions and paired first/second endings into the parts. Other endings, rehearsal letters and bar numbers still need source review.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle("Count and compress full-bar rests automatically", isOn: $compressRests)
                    .toggleStyle(.checkbox)
                Text("After adding parts, Partsmith checks for rest-only strips and keeps their printed opening and ending context. Uncertain passages stay as source notation.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Picker("Crop mode", selection: Binding(get: { profile.cropMode ?? "fixed" }, set: { profile.cropMode = $0 })) {
                    Text("Compact — follow notation").tag("compact")
                    Text("Fixed padding").tag("fixed")
                }.pickerStyle(.segmented)
                Text(profile.cropMode == "compact"
                    ? "Compact crops follow nearby connected ink and lyric rows. Review detached directions and ink touching neighboring staves; uncertain ownership is flagged. Check Lyrics for vocal staves; multiple verses may need extra lower padding."
                    : "Fixed padding uses the space set below for every staff. It may include neighboring staves.")
                    .font(.caption).foregroundStyle(.secondary)
                cropContextControls
                Text("Auto processes the \(inputPages.count) selected source pages. Pages with no detected staves are skipped automatically. You can review assignments and crop edges before adding; some neighboring notation may remain.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Your instrumentation setup is saved with the project when you run Auto.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(10)
        }
    }

    private var cropContextControls: some View {
        DisclosureGroup("Crop Context — Padding and Source Margins") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Padding is measured from the outer staff lines in staff spaces. Compact mode follows detected ink; enter optional minimum padding here for extra context. Zero uses the ink bounds. Fixed mode uses these distances directly. Increase them for detached directions, multiple verses or figured bass.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    cropNumberField("Above all parts", value: Binding(
                        get: { profile.topPaddingStaffSpaces ?? defaultTopPadding },
                        set: { profile.topPaddingStaffSpaces = $0 }), unit: "spaces")
                    cropNumberField("Below all parts", value: Binding(
                        get: { profile.bottomPaddingStaffSpaces ?? defaultBottomPadding },
                        set: { profile.bottomPaddingStaffSpaces = $0 }), unit: "spaces")
                }
                HStack(spacing: 16) {
                    cropNumberField("Trim left margin", value: Binding(
                        get: { profile.leftTrimPoints ?? 0 },
                        set: { profile.leftTrimPoints = $0 }), unit: "pt")
                    cropNumberField("Trim right margin", value: Binding(
                        get: { profile.rightTrimPoints ?? 0 },
                        set: { profile.rightTrimPoints = $0 }), unit: "pt")
                }
                Text("Trims use source-page points. Review the horizontal edges for clefs, key signatures, final barlines, and directions.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Text("Optional padding for individual instruments").font(.subheadline.weight(.semibold))
                ForEach(profile.parts.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Custom padding for \(profile.parts[index].name)", isOn: Binding(
                            get: { profile.parts[index].topPaddingStaffSpaces != nil || profile.parts[index].bottomPaddingStaffSpaces != nil },
                            set: { enabled in
                                profile.parts[index].topPaddingStaffSpaces = enabled ? (profile.parts[index].topPaddingStaffSpaces ?? profile.topPaddingStaffSpaces ?? defaultTopPadding) : nil
                                profile.parts[index].bottomPaddingStaffSpaces = enabled ? (profile.parts[index].bottomPaddingStaffSpaces ?? profile.bottomPaddingStaffSpaces ?? defaultBottomPadding) : nil
                            }))
                            .toggleStyle(.checkbox)
                        if profile.parts[index].topPaddingStaffSpaces != nil || profile.parts[index].bottomPaddingStaffSpaces != nil {
                            HStack(spacing: 16) {
                                cropNumberField("Above", value: Binding(
                                    get: { profile.parts[index].topPaddingStaffSpaces ?? profile.topPaddingStaffSpaces ?? defaultTopPadding },
                                    set: { profile.parts[index].topPaddingStaffSpaces = $0 }), unit: "spaces")
                                cropNumberField("Below", value: Binding(
                                    get: { profile.parts[index].bottomPaddingStaffSpaces ?? profile.bottomPaddingStaffSpaces ?? defaultBottomPadding },
                                    set: { profile.parts[index].bottomPaddingStaffSpaces = $0 }), unit: "spaces")
                            }.padding(.leading, 20)
                        }
                    }
                }
            }.padding(.top, 10)
        }
    }

    private var defaultTopPadding: Double { profile.cropMode == "compact" ? 0 : 7 }
    private var defaultBottomPadding: Double { profile.cropMode == "compact" ? 0 : 7 }

    private func cropNumberField(_ title: String, value: Binding<Double>, unit: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).frame(width: 70)
                .accessibilityLabel(title)
            Text(unit).foregroundStyle(.secondary)
        }
    }

    private func copiedDirectionReview(_ value: ScoreDetectionReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Copied directions on this page: \(currentDirectionCopies.count)").font(.subheadline.bold())
            Text("Dashed purple boxes show source markings copied into the parts. Click a name below to highlight its source; removing a copy keeps the original music crop.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(currentDirectionCopies) { copy in
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        focusDirection(page: selectedPage, bounds: copy.bounds)
                        focusedCropID = copy.band.id
                    } label: {
                        Text("\(partName(copy.band.partID)) · \(systemLabel(copy.band.systemIndex)): \(copy.label)")
                            .multilineTextAlignment(.leading)
                    }.buttonStyle(.link)
                    HStack {
                        Text(copy.marking.isBelow == true ? "Below the music" : "Above the music")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove Copy") { removeDirection(copy) }.font(.caption)
                    }
                    if let reference = value.directionReferences.first(where: {
                        $0.pageIndex == selectedPage && sameBounds($0.match.bounds, copy.bounds)
                    }) {
                        Button("View printed reference on page \(reference.match.templatePageIndex + 1)") {
                            focusDirection(page: reference.match.templatePageIndex, bounds: reference.match.templateBounds)
                        }.font(.caption)
                    }
                    if let ending = copy.ending {
                        ForEach(Array(ending.members.enumerated()), id: \.offset) { _, member in
                            Button("View \(member.role == .first ? "first" : "second") ending on page \(member.sourcePageIndex + 1)") {
                                focusDirection(page: member.sourcePageIndex, bounds: member.bounds)
                            }.font(.caption)
                        }
                    }
                }.padding(.vertical, 4)
            }
            if !value.directionIssues.isEmpty {
                DisclosureGroup("Direction scan notes (\(value.directionIssues.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(value.directionIssues) { issue in
                            if issue.pageIndex >= 0 {
                                Button("Page \(issue.pageIndex + 1): \(issue.message)") { selectedPage = issue.pageIndex }
                                    .buttonStyle(.link).multilineTextAlignment(.leading)
                            } else {
                                Text(issue.message)
                            }
                        }
                    }.font(.caption).padding(.top, 6)
                }.foregroundStyle(.orange)
            }
            Text("Direction scan notes do not block Add Parts. Unrecognized markings may still need additions from the source.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func focusDirection(page: Int, bounds: [Double]) {
        focusedDirectionPage = page
        focusedDirectionBounds = bounds
        selectedPage = page
        previewFitsWidth = false
        previewZoom = 1
    }

    private func removeDirection(_ copy: DirectionCopy) {
        guard var value = review,
              let band = value.plan.bands.first(where: { $0.id == copy.band.id }),
              let index = band.sourceMarkings.firstIndex(of: copy.marking) else { return }
        do {
            try value.removeSourceMarking(from: band.id, at: index)
            review = value
            focusedDirectionBounds = nil
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func pageNavigation(_ review: ScoreDetectionReview) -> some View {
        let pages = review.analyses.map(\.pageIndex).sorted()
        let position = pages.firstIndex(of: selectedPage) ?? 0
        return HStack(spacing: 8) {
            Button {
                guard position > 0 else { return }
                selectedPage = pages[position - 1]
            } label: { Image(systemName: "chevron.left") }
                .disabled(position == 0).accessibilityLabel("Previous selected page")
            Picker("Page", selection: $selectedPage) {
                ForEach(pages, id: \.self) { Text("\($0 + 1)").tag($0) }
            }.frame(maxWidth: 135)
            Button {
                guard position + 1 < pages.count else { return }
                selectedPage = pages[position + 1]
            } label: { Image(systemName: "chevron.right") }
                .disabled(position + 1 >= pages.count).accessibilityLabel("Next selected page")
        }
    }

    private func pagePreview(_ review: ScoreDetectionReview) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                pageNavigation(review)
                Spacer(minLength: 0)
                Button("Fit Page") { previewFitsWidth = false; previewZoom = 1 }
                Button("Fit Width") { previewFitsWidth = true; previewZoom = 1 }
                Button { previewZoom = max(0.5, previewZoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("Zoom out")
                Button { previewZoom = min(4, previewZoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("Zoom in")
            }.controlSize(.small)
            if let page = currentAnalysis, !page.detectedStaves.isEmpty,
               review.excludedPageReasons[selectedPage] == nil || page.staves.isEmpty {
                keepOutControls(page)
            }
            GeometryReader { geometry in
                if let image = pageImage {
                    let aspect = Double(image.width) / Double(image.height)
                    let availableWidth = max(100, geometry.size.width - 28)
                    let fitWidth = previewFitsWidth ? availableWidth : min(availableWidth, geometry.size.height * aspect)
                    let width = fitWidth * previewZoom
                    let height = width / aspect
                    ScrollViewReader { proxy in
                        ScrollView([.horizontal, .vertical]) {
                            scorePageOverlay(image: image, width: width, height: height)
                                .padding(.leading, 28)
                                .frame(minWidth: geometry.size.width, minHeight: geometry.size.height, alignment: .topLeading)
                        }
                        .onChange(of: templateFocusID, initial: true) {
                            if templateFocusBounds != nil { proxy.scrollTo("matched-system", anchor: .center) }
                        }
                    }.id(selectedPage)
                } else {
                    Text("Source page could not be rendered.").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.background(Color(nsColor: .underPageBackgroundColor)).clipped()
            HStack {
                Text(keepOutMode ? "Click or drag across staves to skip them. Start on grey to restore." : assigningSystems ? "Drag across the staves in one system. Click to adjust; Shift-click or Shift-drag adds staves." : "Zoom or choose Assign Instruments to change the staff layout.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(assigningSystems ? "Crop Review" : "Assign Instruments") { toggleAssignmentMode() }
            }
        }
    }

    private func keepOutControls(_ page: ScorePageAnalysis) -> some View {
        let rows = page.detectedStaves.sorted { ($0.staffLineFractions.first ?? 0) < ($1.staffLineFractions.first ?? 0) }
        let excluded = keepOutPreview ?? page.keptOutStaffIDs
        let included = rows.filter { !excluded.contains($0.id) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button("Keep Out", systemImage: "minus.circle.fill") {
                    keepOutMode.toggle()
                    keepOutPreview = nil
                    staffSelectionDrag = nil
                }.buttonStyle(.bordered).foregroundStyle(keepOutMode ? Color.accentColor : .primary)
                    .accessibilityIdentifier("keepOutMode")
                    .accessibilityValue(keepOutMode ? "On" : "Off")
                    .help("Click or drag across staves to skip them before Auto assigns instruments. Start on grey to restore.")
                Text("\(included.count) of \(rows.count) staves kept")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    guard let previous = keepOutHistory[selectedPage]?.last else { return }
                    applyKeepOut(previous, on: selectedPage, undo: true)
                } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(keepOutHistory[selectedPage]?.isEmpty != false)
                    .accessibilityLabel("Undo Keep Out on this page").help("Undo Keep Out on this page")
                Button("Reset") { applyKeepOut([], on: selectedPage) }
                    .accessibilityIdentifier("resetKeepOut")
                    .disabled(page.untrimmedStaves == nil)
                    .help("Restore all staves and the assignments from before Keep Out on this page")
            }
            HStack(spacing: 6) {
                Text("On this page").font(.caption)
                ForEach([true, false], id: \.self) { start in
                    let edge = start ? included.first : included.last
                    let number = edge.map { String($0.id + 1) } ?? "–"
                    Menu(start ? "Start: \(number)" : "End: \(number)") {
                        ForEach(rows) { row in
                            Button("Staff \(row.id + 1)") { setMovementEdge(row, start: start, on: page) }
                        }
                    }.frame(maxWidth: 100)
                }
                if keepOutMode {
                    Button("Done") { keepOutMode = false }.buttonStyle(.link)
                }
            }
        }.controlSize(.small).padding(6)
            .background((keepOutMode ? Color.accentColor : Color.gray).opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func setMovementEdge(_ staff: ScoreObservedStaff, start: Bool, on page: ScorePageAnalysis) {
        let rows = page.detectedStaves.sorted { ($0.staffLineFractions.first ?? 0) < ($1.staffLineFractions.first ?? 0) }
        guard let edge = rows.firstIndex(where: { $0.id == staff.id }) else { return }
        let excluded = page.keptOutStaffIDs
        let indices = rows.indices.filter { !excluded.contains(rows[$0].id) }
        let first = indices.first ?? 0, last = indices.last ?? rows.count - 1
        let lower = start ? edge : min(edge, first)
        let upper = start ? max(edge, last) : edge
        let skip = rows.indices.filter { index in
            if index == edge { return false }
            return index < lower || index > upper || (first...last).contains(index) && excluded.contains(rows[index].id)
        }
        applyKeepOut(Set(skip.map { rows[$0].id }), on: page.pageIndex)
    }

    private func applyKeepOut(_ excluded: Set<Int>, on pageIndex: Int, undo: Bool = false) {
        guard pageIndex == selectedPage, var value = review, let page = currentAnalysis,
              page.keptOutStaffIDs != excluded else { return }
        do {
            try value.setKeepOut(on: pageIndex, staffIDs: excluded)
            if undo { _ = keepOutHistory[pageIndex]?.popLast() }
            else { keepOutHistory[pageIndex, default: []].append(page.keptOutStaffIDs) }
            review = value
            cancelBarCountSuggestion()
            barCountFieldContext = nil
            lastSystemByPage[pageIndex] = 1
            correctionSystem = 1
            pendingTemplateSelection = nil
            templateFocusBounds = nil
            focusedCropID = nil
            staffSelectionDrag = nil
            selectionAnchor = nil
            selectedStaves.removeAll()
            systemFirstBar = ""
            systemBarCount = ""
            assignmentStatus = nil
            updateHeaderPreview()
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func scorePageOverlay(image: CGImage, width: Double, height: Double) -> some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1).resizable().frame(width: width, height: height)
            ForEach((currentPlan?.assignments ?? []).filter { $0.generatedRest == nil }) { band in
                let color = bandColor(band.partID)
                Rectangle().fill(color.opacity(focusedCropID == band.id ? 0.18 : 0.04))
                    .overlay(Rectangle().stroke(color, lineWidth: focusedCropID == band.id ? 3 : 1))
                    .overlay(alignment: .topLeading) {
                        if !assigningSystems {
                            Text("\(partName(band.partID)) · \(systemLabel(band.systemIndex))")
                                .font(.system(size: 10, weight: .semibold)).padding(2).background(.regularMaterial)
                        }
                    }
                    .frame(width: width * (1 - band.leftFraction - band.rightFraction),
                           height: height * (band.bottomFraction - band.topFraction))
                    .offset(x: width * band.leftFraction, y: height * band.topFraction)
                    .allowsHitTesting(false)
            }
            ForEach(Dictionary(grouping: currentDirectionCopies, by: \.boundsKey).values
                .compactMap(\.first).sorted { $0.id < $1.id }) { copy in
                let bounds = copy.bounds
                Rectangle().stroke(Color.purple, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    .background(Color.purple.opacity(0.06))
                    .frame(width: width * (bounds[2] - bounds[0]), height: height * (bounds[3] - bounds[1]))
                    .offset(x: width * bounds[0], y: height * bounds[1])
                    .allowsHitTesting(false)
            }
            if focusedDirectionPage == selectedPage, let bounds = focusedDirectionBounds, bounds.count == 4 {
                Rectangle().stroke(Color.orange, lineWidth: 3)
                    .background(Color.orange.opacity(0.12))
                    .frame(width: width * (bounds[2] - bounds[0]), height: height * (bounds[3] - bounds[1]))
                    .offset(x: width * bounds[0], y: height * bounds[1])
                    .allowsHitTesting(false)
            }
            if let page = currentAnalysis {
                keepOutRows(page, width: width, height: height)
            }
            if assigningSystems, !keepOutMode, let selection = staffSelectionDrag {
                Rectangle().fill(Color.accentColor.opacity(0.10))
                    .overlay(Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
                    .frame(width: max(1, selection.rect.width), height: max(1, selection.rect.height))
                    .offset(x: selection.rect.minX, y: selection.rect.minY)
                    .allowsHitTesting(false)
            }
            if let bounds = templateFocusBounds, bounds.count == 4 {
                // A positioned view exposes the whole page as its scroll frame.
                // Give the marker its own one-point frame in the page's layout.
                VStack(spacing: 0) {
                    Color.clear.frame(height: height * (bounds[1] + bounds[3]) / 2)
                    Color.clear.frame(height: 1).id("matched-system")
                    Spacer(minLength: 0)
                }.frame(width: 1, height: height)
                    .offset(x: width / 2).allowsHitTesting(false)
            }
        // The numbered staff buttons extend 24 pt past the left edge of the
        // page. Pin the stack to the image origin instead of centering that
        // overhang and clipping the first digit in Fit Page.
        }.frame(width: width, height: height, alignment: .topLeading)
            .contentShape(ScoreStaffSelectionHitArea())
            .highPriorityGesture(staffRangeGesture(width: width, height: height, pageIndex: selectedPage),
                                 including: assigningSystems || keepOutMode ? .all : .subviews)
    }

    private func keepOutRows(_ page: ScorePageAnalysis, width: Double, height: Double) -> some View {
        let rows = page.detectedStaves.sorted { ($0.staffLineFractions.first ?? 0) < ($1.staffLineFractions.first ?? 0) }
        let excluded = keepOutPreview ?? page.keptOutStaffIDs
        return ForEach(rows.indices, id: \.self) { index in
            let staff = rows[index]
            let skipped = excluded.contains(staff.id)
            if skipped {
                let top = index == 0 ? 0 : ((rows[index - 1].staffLineFractions.last ?? rows[index - 1].bottomFraction)
                    + (staff.staffLineFractions.first ?? staff.topFraction)) / 2
                let bottom = index == rows.count - 1 ? 1 : ((staff.staffLineFractions.last ?? staff.bottomFraction)
                    + (rows[index + 1].staffLineFractions.first ?? rows[index + 1].topFraction)) / 2
                Rectangle().fill(.gray.opacity(0.68))
                    .frame(width: width, height: max(1, height * (bottom - top)))
                    .offset(y: height * top).allowsHitTesting(false)
            }
            staffSelectionRow(staff, width: width, height: height, skipped: skipped)
                .contextMenu {
                    Button("Start Here") { setMovementEdge(staff, start: true, on: page) }
                    Button("End Here") { setMovementEdge(staff, start: false, on: page) }
                    Divider()
                    Button(skipped ? "Restore Staff" : "Keep Out") {
                        applyKeepOut(page.keptOutStaffIDs.symmetricDifference([staff.id]), on: page.pageIndex)
                    }
                }
        }
    }

    private func staffRangeGesture(width: Double, height: Double, pageIndex: Int) -> some Gesture {
        // Coordinates belong to the rendered page, so scrolling and zooming do
        // not change which source staves a drag touches. Waiting for real mouse
        // movement leaves the existing staff buttons available for clicks.
        DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { value in
                guard assigningSystems || keepOutMode, selectedPage == pageIndex else { return }
                if keepOutMode, let page = currentAnalysis {
                    var drag = ScoreStaffRangeSelection(initialSelection: [], additive: false)
                    drag.update(from: value.startLocation, to: value.location, pageSize: CGSize(width: width, height: height))
                    let rows = page.detectedStaves
                    let touched = drag.selectedIDs(staves: rows, pageHeight: height)
                    let restore = drag.anchorID(staves: rows, pageHeight: height).map { page.keptOutStaffIDs.contains($0) } ?? false
                    keepOutPreview = restore ? page.keptOutStaffIDs.subtracting(touched) : page.keptOutStaffIDs.union(touched)
                    return
                }
                var selection = staffSelectionDrag ?? ScoreStaffRangeSelection(
                    initialSelection: selectedStaves,
                    additive: !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty)
                selection.update(from: value.startLocation, to: value.location,
                                 pageSize: CGSize(width: width, height: height))
                staffSelectionDrag = selection
                selectedStaves = selection.selectedIDs(staves: currentAnalysis?.staves ?? [],
                                                      pageHeight: height)
                selectionAnchor = selection.anchorID(staves: currentAnalysis?.staves ?? [], pageHeight: height)
                assignmentStatus = nil
            }
            .onEnded { _ in
                if keepOutMode {
                    if let ids = keepOutPreview { applyKeepOut(ids, on: pageIndex) }
                    keepOutPreview = nil
                    return
                }
                guard assigningSystems, selectedPage == pageIndex else { return }
                staffSelectionDrag = nil
                staffSelectionDidChange()
            }
    }

    private func staffSelectionRow(_ staff: ScoreObservedStaff, width: Double, height: Double, skipped: Bool) -> some View {
        let rowBounds = ScoreStaffRangeSelection.rowBounds(staff, pageHeight: height)
        let selected = selectedStaves.contains(staff.id)
        let assignment = staffAssignment(staff.id)
        let color = skipped ? Color.gray : selected ? Color.orange : assignment.map { bandColor($0.partID) } ?? Color.blue
        let rowHeight = rowBounds.upperBound - rowBounds.lowerBound
        return Button {
            if keepOutMode, let page = currentAnalysis {
                applyKeepOut(page.keptOutStaffIDs.symmetricDifference([staff.id]), on: page.pageIndex)
            } else if !skipped { toggleStaff(staff.id) }
        } label: {
            HStack(spacing: 0) {
                Text("\(staff.id + 1)").font(.caption2.bold()).foregroundStyle(.white)
                    .frame(width: 24, height: 20).background(color, in: Capsule())
                Rectangle().fill(selected ? Color.orange.opacity(0.22) : .clear)
                    .overlay(Rectangle().stroke(selected ? Color.orange : .clear, lineWidth: 2))
                    .frame(width: width, height: rowHeight)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .frame(width: width + 24, height: rowHeight)
            .offset(x: -24, y: rowBounds.lowerBound)
            .accessibilityLabel("Staff \(staff.id + 1), page \(selectedPage + 1)" + (assignment.map { ", \(partName($0.partID)), system \($0.system + 1)" } ?? ", unassigned"))
            .accessibilityValue(skipped ? "Kept out" : selected ? "Selected" : "Not selected")
            .help(skipped ? "Skipped. Use Keep Out to restore this staff." : keepOutMode ? "Click or drag to skip this staff." : assignment.map { "\(partName($0.partID)) · \(systemLabel($0.system)). Click to select." } ?? "Page \(selectedPage + 1). Click to select this staff")
    }

    private func staffAssignment(_ id: Int) -> (partID: String, system: Int)? {
        if let correction = review?.overrides.first(where: { $0.pageIndex == selectedPage }) {
            for system in correction.systems {
                if let band = system.bands.first(where: { ($0.candidateIDs ?? []).contains(id) }) {
                    return (band.partID, system.systemIndex)
                }
            }
            return nil
        }
        return currentPlan?.assignments.first(where: { $0.candidateIDs.contains(id) }).map { ($0.partID, $0.systemIndex) }
    }

    private func toggleAssignmentMode() {
        keepOutMode = false
        keepOutPreview = nil
        cancelBarCountSuggestion()
        staffSelectionDrag = nil
        assigningSystems.toggle()
        if assigningSystems {
            previewFitsWidth = true
            previewZoom = 1
            if printedPartIDs.isEmpty { printedPartIDs = Set(profile.parts.map(\.id)) }
            loadSystemAssignment()
        }
    }

    private func systemAssignmentControls(_ review: ScoreDetectionReview) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Assign a System").font(.headline)
                Text("Drag across every printed staff in one system, then check the instruments shown in score order. Click individual staves to adjust the selection. Adjust staff counts when a section divides.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Stepper(systemLabel(correctionSystem - 1), value: systemNumberBinding, in: 1...32)
                    Button("Load") { loadSystemAssignment() }.help("Select this system's current staves and instrument choices")
                }
                HStack {
                    Text("\(selectedStaves.count) staves selected")
                    Spacer()
                    Button("Clear") {
                        cancelBarCountSuggestion()
                        selectedStaves.removeAll(); selectionAnchor = nil
                        systemBarCount = ""; barCountFieldContext = nil
                    }
                }.font(.caption)
                Text("Instruments printed in this system").font(.subheadline.bold())
                ForEach(profile.parts) { part in
                    HStack {
                        Toggle(part.name, isOn: Binding(get: { printedPartIDs.contains(part.id) }, set: { included in
                            if included { printedPartIDs.insert(part.id) } else { printedPartIDs.remove(part.id) }
                        })).toggleStyle(.checkbox)
                        Spacer()
                        let count = systemStaffCounts[part.id] ?? part.staffCount
                        Stepper("\(count) \(count == 1 ? "staff" : "staves")", value: Binding(
                            get: { systemStaffCounts[part.id] ?? part.staffCount },
                            set: { systemStaffCounts[part.id] = $0 }), in: 1...4)
                            .fixedSize().disabled(!printedPartIDs.contains(part.id))
                            .accessibilityLabel("Printed staves for \(part.name) in this system")
                    }
                }
                HStack {
                    Button("All") { printedPartIDs = Set(profile.parts.map(\.id)) }
                    Button("None") { printedPartIDs.removeAll() }
                    Spacer()
                    Text("\(expectedSelectedStaffCount) staves expected").font(.caption).foregroundStyle(.secondary)
                }.controlSize(.small)
                Divider()
                HStack {
                    Text("First bar")
                    TextField("Optional", text: $systemFirstBar).textFieldStyle(.roundedBorder).frame(width: 80)
                }
                HStack {
                    Text("Bars in system")
                    TextField("Count", text: systemBarCountBinding).textFieldStyle(.roundedBorder).frame(width: 80)
                }
                if barCountRequest.isCounting {
                    Text("Counting printed bars…").font(.caption).foregroundStyle(.secondary)
                } else if let barCountNotice {
                    Text(barCountNotice).font(.caption).foregroundStyle(.secondary)
                }
                if printedPartIDs.count < profile.parts.count {
                    Text("Unchecked instruments receive this many bars of rest. Confirm they are silent, and keep any tempo, meter or rehearsal changes at their original bar.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("The bar count is required when silent instruments are omitted.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Assign System", action: assignSystemSelection)
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedStaves.isEmpty || selectedStaves.count != expectedSelectedStaffCount || printedPartIDs.isEmpty)
                if let assignmentStatus { Text(assignmentStatus).font(.caption).foregroundStyle(.secondary) }
                if profile.requiresSystemAssignment == true {
                    Divider()
                    ScoreSystemTemplatePanel(review: $review, onReveal: revealTemplateSuggestion, onApplied: { count in
                        assignmentStatus = "Assigned \(count) matching systems."
                        selectedStaves.removeAll()
                        selectionAnchor = nil
                        errorMessage = nil
                    })
                }
                Divider()
                if let correction = review.overrides.first(where: { $0.pageIndex == selectedPage }) {
                    ForEach(correction.systems, id: \.systemIndex) { system in
                        Button {
                            navigateToSystem(system.systemIndex + 1)
                            loadSystemAssignment()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(systemLabel(system.systemIndex)).font(.subheadline.bold())
                                Text(system.bands.map { partName($0.partID) }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let count = system.barCount {
                                    if let first = system.startBarNumber, first <= Int.max - count + 1 {
                                        Text("Bars \(first)–\(first + count - 1)").font(.caption)
                                    } else {
                                        Text("\(count) bars").font(.caption)
                                    }
                                    if let omitted = system.omittedParts, !omitted.isEmpty {
                                        Text("\(count)-bar rest: " + omitted.map { partName($0.partID) }.joined(separator: ", "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                }
                ForEach(currentPlan?.unresolvedReasons ?? [], id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.orange)
                }
                Button("Ignore Selected False Detections", action: ignoreSelected).disabled(selectedStaves.isEmpty)
                Button("Restore Automatic Assignments") {
                    changeReview { $0.overrides.removeAll { $0.pageIndex == selectedPage } }
                    selectedStaves.removeAll(); assignmentStatus = nil
                }
                Button("Show Score Window", action: onShowScore)
            }.padding(.leading, 12).padding(.bottom, 8)
        }
    }

    private var expectedSelectedStaffCount: Int {
        profile.parts.filter { printedPartIDs.contains($0.id) }.reduce(0) { $0 + (systemStaffCounts[$1.id] ?? $1.staffCount) }
    }

    private func revealTemplateSuggestion(_ suggestion: ScoreSystemTemplateMatcher.Suggestion) {
        assigningSystems = true
        previewFitsWidth = true
        previewZoom = 1
        if selectedPage != suggestion.pageIndex {
            pendingTemplateSelection = suggestion
            selectedPage = suggestion.pageIndex
        } else { selectTemplateSuggestion(suggestion) }
    }

    private func selectTemplateSuggestion(_ suggestion: ScoreSystemTemplateMatcher.Suggestion) {
        cancelBarCountSuggestion()
        templateFocusBounds = suggestion.sourceBounds
        templateFocusID = UUID()
        selectedStaves = Set(suggestion.candidateIDs)
        printedPartIDs = suggestion.presentPartIDs
        systemStaffCounts = suggestion.staffCounts
        correctionSystem = suggestion.systemIndex + 1
        systemFirstBar = ""
        systemBarCount = ""
        selectionAnchor = nil
        assignmentStatus = "\(systemLabel(suggestion.systemIndex, pageIndex: suggestion.pageIndex)) highlighted: " + profile.parts.filter { suggestion.presentPartIDs.contains($0.id) }.map(\.name).joined(separator: ", ")
        barCountFieldContext = currentBarCountContext
        requestBarCountIfNeeded()
    }

    private func loadSystemAssignment() {
        guard let review else { return }
        let correction = pageOverride(review)
        guard let system = correction.systems.first(where: { $0.systemIndex == correctionSystem - 1 }) else { return }
        applySystemAssignment(system, selectStaves: true)
    }

    private var systemNumberBinding: Binding<Int> {
        Binding(get: { correctionSystem }, set: navigateToSystem)
    }

    private func navigateToSystem(_ number: Int) {
        cancelBarCountSuggestion()
        barCountFieldContext = nil
        correctionSystem = number
        lastSystemByPage[selectedPage] = number
        staffSelectionDrag = nil
        selectedStaves.removeAll()
        selectionAnchor = nil
        systemFirstBar = ""
        systemBarCount = ""
        assignmentStatus = nil
        loadSystemAssignment()
    }

    private func applySystemAssignment(_ system: ScoreSystemOverride, selectStaves: Bool) {
        cancelBarCountSuggestion()
        correctionSystem = system.systemIndex + 1
        lastSystemByPage[selectedPage] = correctionSystem
        if selectStaves { selectedStaves = Set(system.bands.flatMap { $0.candidateIDs ?? [] }) }
        let music = system.bands.filter { ($0.kind ?? "music") == "music" }
        printedPartIDs = Set(music.map(\.partID))
        systemStaffCounts = [:]
        for band in music {
            if let count = band.candidateIDs?.count, (1...4).contains(count) {
                systemStaffCounts[band.partID] = count
            }
        }
        systemFirstBar = system.startBarNumber.map(String.init) ?? ""
        systemBarCount = system.barCount.map(String.init) ?? ""
        barCountFieldContext = currentBarCountContext
        if selectStaves { selectionAnchor = nil }
        assignmentStatus = nil
        requestBarCountIfNeeded()
    }

    @discardableResult
    private func recallSelectedSystemAssignment() -> Bool {
        guard let saved = ScoreSystemSelectionRecall.matchingSystem(
            in: review?.overrides ?? [], pageIndex: selectedPage, selectedIDs: selectedStaves) else { return false }
        applySystemAssignment(saved, selectStaves: false)
        return true
    }

    private func staffSelectionDidChange() {
        cancelBarCountSuggestion()
        // A drag can finish on the same selection. Keep any edits made since
        // loading it; recalling the saved assignment would erase that draft.
        if barCountFieldContext == currentBarCountContext {
            requestBarCountIfNeeded()
            return
        }
        if recallSelectedSystemAssignment() {
            return
        }
        if barCountFieldContext != currentBarCountContext {
            systemBarCount = ""
            barCountFieldContext = currentBarCountContext
        }
        requestBarCountIfNeeded()
    }

    private var systemBarCountBinding: Binding<String> {
        Binding(get: { systemBarCount }, set: { value in
            cancelBarCountSuggestion()
            systemBarCount = value
            barCountFieldContext = currentBarCountContext
        })
    }

    private func requestBarCountIfNeeded() {
        guard assigningSystems, !selectedStaves.isEmpty,
              selectedStaves.count == expectedSelectedStaffCount,
              systemBarCount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let image = pageImage, let analysis = currentAnalysis else { return }
        cancelBarCountSuggestion()
        let context = currentBarCountContext
        let staves = analysis.staves.filter { selectedStaves.contains($0.id) }
        let id = barCountRequest.start(image: image, staves: staves, skewDegrees: analysis.analysisSkewDegrees)
        pendingBarCount = (id, context)
        barCountFieldContext = context
    }

    private func cancelBarCountSuggestion() {
        pendingBarCount = nil
        barCountRequest.cancel()
        barCountNotice = nil
    }

    private func assignSystemSelection() {
        guard var value = review, let analysis = currentAnalysis else { return }
        let firstText = systemFirstBar.trimmingCharacters(in: .whitespacesAndNewlines)
        let countText = systemBarCount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard firstText.isEmpty || Int(firstText).map({ $0 > 0 }) == true,
              countText.isEmpty || Int(countText).map({ (1...999).contains($0) }) == true else {
            errorMessage = "Use a positive first bar and a bar count from 1 to 999."
            return
        }
        do {
            let correction = try ScoreSystemAssignment.assign(page: analysis, profile: profile,
                pagePlan: currentPlan, existingOverride: value.overrides.first(where: { $0.pageIndex == selectedPage }),
                systemIndex: correctionSystem - 1, candidateIDs: selectedStaves.sorted(), presentPartIDs: printedPartIDs,
                startBarNumber: Int(firstText), barCount: Int(countText),
                staffCounts: systemStaffCounts.filter { printedPartIDs.contains($0.key) })
            value.overrides.removeAll { $0.pageIndex == selectedPage }
            value.overrides.append(correction)
            value.replan()
            review = value
            cancelBarCountSuggestion()
            let restParts = profile.parts.count - printedPartIDs.count
            assignmentStatus = "\(systemLabel(correctionSystem - 1)) assigned." + (restParts > 0 ? " Added \(countText)-bar rests for \(restParts) absent instruments." : "")
            correctionSystem = min(32, correctionSystem + 1)
            selectedStaves.removeAll(); selectionAnchor = nil
            // A repeated instrument layout does not imply a repeated measure count.
            if let first = Int(firstText), let count = Int(countText), first <= Int.max - count {
                systemFirstBar = String(first + count)
            } else { systemFirstBar = "" }
            systemBarCount = ""
            barCountFieldContext = nil
            loadSystemAssignment()
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func reviewControls(_ review: ScoreDetectionReview) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Button("Assign Instruments on Enlarged Score") { toggleAssignmentMode() }
                    .buttonStyle(.borderedProminent)
                let unresolved = review.plan.pages.filter { !$0.unresolvedReasons.isEmpty }
                let assignedCount = review.plan.pages.filter { !$0.assignments.isEmpty }.count
                Text("\(assignedCount) pages assigned · \(review.excludedPageReasons.count) excluded · \(unresolved.count) need review")
                    .font(.headline).foregroundStyle(unresolved.isEmpty ? Color.primary : .orange)
                if !review.autoSkippedPageIndices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(review.autoSkippedPageIndices.count) pages skipped — no staves found.")
                            .font(.subheadline.bold())
                        Text("These skipped pages won’t block adding parts. You can look through them if you’d like.")
                            .font(.caption).foregroundStyle(.secondary)
                        let skipped = review.autoSkippedPageIndices.sorted()
                        Button("View Skipped Pages") {
                            selectedPage = skipped.first(where: { $0 > selectedPage }) ?? skipped[0]
                        }
                    }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                if review.plan.bands.isEmpty && unresolved.isEmpty {
                    Text("No music was found in the selected pages. Choose Change Setup to select other pages.")
                        .foregroundStyle(.secondary)
                }
                if let next = review.nextPageNeedingReview(after: selectedPage), next != selectedPage {
                    Button("Go to Flagged Page \(next + 1)") { selectedPage = next }
                }
                if let excluded = review.excludedPageReasons[selectedPage] {
                    Text("Excluded: \(excluded)").foregroundStyle(.secondary)
                    Button("Restore Page") {
                        if currentAnalysis?.untrimmedStaves != nil && currentAnalysis?.staves.isEmpty == true {
                            applyKeepOut([], on: selectedPage)
                        } else { changeReview { $0.restoreExcludedPage(selectedPage) } }
                    }
                }
                ForEach(currentPlan?.unresolvedReasons ?? [], id: \.self) { Text($0).font(.callout).foregroundStyle(.orange) }
                if currentAnalysis?.staves.isEmpty == true && review.excludedPageReasons[selectedPage] == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No staves detected — no part bands assigned on this page.").font(.subheadline.bold())
                        Text("This page can be skipped if it is blank or has no score music. If music is missing, check its orientation or alignment before rerunning Auto.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Exclude This Page") { excludeCurrentPage(reason: "Non-music page excluded in Auto Extract.") }
                    }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                if findPrintedHeader || document.headerSelection != nil {
                    sourceHeaderReview
                }
                if copyDirections || !currentDirectionCopies.isEmpty || !review.directionIssues.isEmpty {
                    copiedDirectionReview(review)
                }
                if !currentDetectorNotes.isEmpty {
                    DisclosureGroup("Detector notes (\(currentDetectorNotes.count))", isExpanded: $showingDetectorNotes) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(currentDetectorNotes) { note in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(note.title).font(.caption.bold())
                                    ForEach(note.warnings, id: \.self) { Text($0).font(.caption).fixedSize(horizontal: false, vertical: true) }
                                }
                            }
                        }.padding(.top, 6)
                    }.foregroundStyle(.orange)
                }
                if !(currentPlan?.assignments.isEmpty ?? true) {
                    ForEach(profile.parts) { part in
                        let count = (currentPlan?.assignments ?? []).filter { $0.partID == part.id }.count
                        let restingBars = (currentPlan?.assignments ?? []).filter { $0.partID == part.id }
                            .compactMap(\.generatedRest).reduce(0) { $0 + $1.barCount }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(part.name); Spacer(); Text("\(count) systems").foregroundStyle(.secondary) }
                            if restingBars > 0 {
                                Text("\(restingBars) bars of inserted rest").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Text("You can click through to check the notes, slurs, lyrics and shared markings. Crop edges remain editable after adding the parts.")
                    .font(.caption).foregroundStyle(.secondary)
                if !(currentPlan?.assignments.isEmpty ?? true), let analysis = currentAnalysis {
                    DisclosureGroup("Adjust crop edges on this page") {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Source-page points measured down from the top. Decrease Top or increase Bottom to retain more notation. Check complete notes and detached marks before tightening an edge.")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach((currentPlan?.assignments ?? []).filter { $0.generatedRest == nil }) { band in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button("\(partName(band.partID)) · \(systemLabel(band.systemIndex))") { focusedCropID = band.id }
                                        .buttonStyle(.link).help("Highlight this crop on the source page")
                                    HStack {
                                        cropNumberField("Top", value: cropEdgeBinding(band, height: analysis.pageHeight, top: true), unit: "pt")
                                        cropNumberField("Bottom", value: cropEdgeBinding(band, height: analysis.pageHeight, top: false), unit: "pt")
                                    }
                                    Button("Restore Automatic Edges") { editCrop(band.id, top: nil, bottom: nil) }
                                        .font(.caption)
                                }
                            }
                        }.padding(.top, 8)
                    }
                }
                Divider()
                DisclosureGroup("Correct this page's staff assignments") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Select numbered staves on the source, then assign them as a group. Piano staves belong to the same system and part.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Selected: \(selectedStaves.sorted().map { String($0 + 1) }.joined(separator: ", "))")
                            .font(.caption)
                        Stepper(systemLabel(correctionSystem - 1), value: systemNumberBinding, in: 1...32)
                        Picker("Part", selection: $correctionPart) {
                            ForEach(profile.parts) { Text($0.name).tag($0.id) }
                        }
                        Button("Assign Selected Staves", action: assignSelected).disabled(selectedStaves.isEmpty)
                        Button("Set Absent Instruments & Rests") { toggleAssignmentMode(); loadSystemAssignment() }
                        Button("Ignore Selected False Detections", action: ignoreSelected)
                            .disabled(selectedStaves.isEmpty)
                        Button("Exclude Page Without Score Music") {
                            excludeCurrentPage(reason: "Non-music page excluded in Auto Extract.")
                        }
                        Button("Restore Automatic Assignments") {
                            changeReview { $0.overrides.removeAll { $0.pageIndex == selectedPage } }
                        }
                        Divider()
                        TextField("Movement or song heading from the score", text: $movementTitle)
                            .textFieldStyle(.roundedBorder)
                        Button("Start This System on a New Page") {
                            editOverride { correction in
                                correction.systems[correctionSystem - 1].movementLabel = movementTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                                for index in correction.systems[correctionSystem - 1].bands.indices {
                                    correction.systems[correctionSystem - 1].bands[index].pageBreakBefore = true
                                }
                            }
                        }.disabled(movementTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.padding(.top, 8)
                }
                Divider()
                Text("Adding is one undoable edit. Existing populated parts with the same names must be resolved first.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.leading, 12)
        }
    }

    private var sourceHeaderReview: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header = displayedHeader {
                if document.headerSelection == nil {
                    Toggle("Use Printed Header", isOn: $includeSuggestedHeader).toggleStyle(.checkbox)
                } else {
                    Text("Printed Header").font(.subheadline.bold())
                    if document.project.projectSettings.headerDisplayMode != .sourceSelection || !document.project.projectSettings.showTitleBlock {
                        Text("This saved header is not currently shown in the parts.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Use This Header", action: activatePrintedHeader)
                    }
                }
                if let image = headerPreviewImage {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(maxHeight: 110).background(.white)
                        .accessibilityLabel("Printed score header from source page \(header.pageIndex + 1)")
                }
                HStack {
                    Text("Source page \(header.pageIndex + 1)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Adjust on Score") { editHeaderOnScore() }
                }
            } else {
                if let page = review?.sourceHeaderPageIndex {
                    Text("No printed header found on page \(page + 1)").font(.subheadline.bold())
                } else {
                    Text("No printed header found").font(.subheadline.bold())
                }
                Button("Select Header on Score") { editHeaderOnScore() }
            }
        }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func updateHeaderPreview() {
        guard let header = displayedHeader else { headerPreviewImage = nil; return }
        if headerSourcePageIndex != header.pageIndex || headerSourceImage == nil {
            headerSourceImage = document.scoreReviewImage(pageIndex: header.pageIndex)
            headerSourcePageIndex = header.pageIndex
        }
        guard let image = headerSourceImage else { headerPreviewImage = nil; return }
        let rect = CGRect(x: header.leftFraction * Double(image.width),
            y: header.topFraction * Double(image.height),
            width: (1 - header.leftFraction - header.rightFraction) * Double(image.width),
            height: (header.bottomFraction - header.topFraction) * Double(image.height))
        headerPreviewImage = image.cropping(to: rect.integral)
    }

    private func activatePrintedHeader() {
        if document.project.projectSettings.headerDisplayMode != .sourceSelection {
            document.updateProjectHeaderDisplayMode(.sourceSelection)
        }
        if !document.project.projectSettings.showTitleBlock {
            document.updateProjectShowTitleBlock(true)
        }
    }

    private func editHeaderOnScore() {
        document.cancelInstrumentNamePicking()
        if document.headerSelection == nil, let header = proposedHeader {
            document.updateHeaderSelection(pageIndex: header.pageIndex,
                topFraction: header.topFraction, bottomFraction: header.bottomFraction,
                leftFraction: header.leftFraction, rightFraction: header.rightFraction)
        }
        if document.headerSelection == nil {
            document.currentPageIndex = review?.sourceHeaderPageIndex
                ?? review?.analyses.first(where: { !$0.staves.isEmpty })?.pageIndex ?? inputPages.min() ?? 0
        }
        activatePrintedHeader()
        document.setHeaderSelectionEditing(true)
        onShowScore()
    }

    private func setProfile(_ parts: [(String, Int)], lyricIndices: Set<Int> = []) {
        document.cancelInstrumentNamePicking()
        pickedInstrumentList.reset()
        replaceListOnNextPick = false
        pickStatus = nil
        profile.parts = parts.enumerated().map { index, part in
            ScorePartDefinition(id: UUID().uuidString, name: part.0, staffCount: part.1, hasLyrics: lyricIndices.contains(index))
        }
        correctionPart = profile.parts.first?.id ?? ""
    }

    private func deskewPages() {
        guard !isRunning, !hasSourceCrops, inputPagesValid else { return }
        document.cancelInstrumentNamePicking()
        document.setHeaderSelectionEditing(false)
        document.setPageRectificationEditing(false)
        deskewStatus = nil
        errorMessage = nil
        deskewRunID = document.autoEstimateAllPageRectifications(onlyUnrectified: true, pageIndices: inputPages) { result in
            deskewRunID = nil
            switch result {
            case .completed(let count):
                deskewStatus = count == 0 ? "Page preparation complete. No new alignment corrections were needed."
                    : "Aligned \(count) pages. Choose or click the instrument names next."
            case .cancelled: deskewStatus = "Page preparation cancelled."
            case .sourceChanged: errorMessage = "The source, page alignment, or crops changed. Run page preparation again."
            case .unavailable: errorMessage = "The source pages could not be prepared. You can continue with the original pages."
            }
        }
    }

    private func cancelWork() {
        cancelBarCountSuggestion()
        document.cancelScoreDetection()
        document.cancelInstrumentNamePicking()
        if let deskewRunID { document.cancelAutoEstimateAllPageRectifications(runID: deskewRunID) }
    }

    private func startPickingNames(replacingList: Bool) {
        guard !isRunning else { return }
        document.cancelInstrumentNamePicking()
        document.setHeaderSelectionEditing(false)
        document.setPageRectificationEditing(false)
        replaceListOnNextPick = replacingList
        pickStatus = replacingList ? "The first name you select starts a new list." : "Selected names will be added to this list."
        if !usesAllPages, inputPagesValid, let firstPage = inputPages.min() {
            document.currentPageIndex = firstPage
        }
        document.isPickingInstrumentNames = true
        onShowScore()
    }

    private func receiveInstrumentNamePick(_ pick: ScoreInstrumentNamePick) {
        guard document.isPickingInstrumentNames else { return }
        var nextParts = replaceListOnNextPick ? [] : profile.parts
        var nextPickList = replaceListOnNextPick ? ScoreInstrumentPickList() : pickedInstrumentList
        guard let result = nextPickList.apply(pick, to: &nextParts) else { return }
        profile.parts = nextParts
        pickedInstrumentList = nextPickList
        replaceListOnNextPick = false
        correctionPart = profile.parts.first?.id ?? ""
        switch result {
        case .added(_, let name):
            document.updateInstrumentNameHighlight(id: pick.id, name: name)
            pickStatus = "Added \(name). Click or drag around the next name, or choose Done."
        case .updated(_, let name):
            document.updateInstrumentNameHighlight(id: pick.id, name: name)
            pickStatus = "Updated \(name). Click or drag around the next name, or choose Done."
        case .existing(_, let name):
            document.updateInstrumentNameHighlight(id: pick.id, name: name)
            pickStatus = "\(name) is already added. Click or drag around a different printed label to add another part."
        }
    }

    private func invalidateSourceReview() {
        cancelBarCountSuggestion()
        let hadAnalysis = review != nil || isRunning
        document.cancelScoreDetection()
        document.cancelInstrumentNamePicking()
        pickedInstrumentList.reset()
        review = nil
        pageImage = nil
        headerPreviewImage = nil
        headerSourceImage = nil
        headerSourcePageIndex = nil
        selectedStaves.removeAll()
        if hadAnalysis { errorMessage = "The source or page alignment changed. Run Auto again to update the crops." }
    }

    private func runAuto() {
        guard profileValid, inputPagesValid, !isRunning,
              !document.isRecognizingInstrumentName, document.instrumentNameDraft == nil else { return }
        clearDirectionFocus()
        document.cancelInstrumentNamePicking()
        errorMessage = nil
        correctionPart = profile.parts.first?.id ?? ""
        document.saveScoreProfile(profile)
        document.detectScore(profile: profile, findSourceHeader: findPrintedHeader && document.headerSelection == nil,
                             sourceHeaderPageIndex: requestedHeaderPage,
                             pageIndices: inputPages,
                             copySharedDirections: copyDirections && profile.requiresSystemAssignment != true) { result in
            guard let result else { errorMessage = "The source or rectification changed. Run Auto again."; return }
            review = result
            keepOutHistory = [:]
            keepOutMode = false
            lastSystemByPage = [:]
            systemStaffCounts = [:]
            if profile.requiresSystemAssignment == true {
                assigningSystems = true
                previewFitsWidth = true
                previewZoom = 1
                printedPartIDs = Set(profile.parts.map(\.id))
            }
            includeSuggestedHeader = true
            updateHeaderPreview()
            selectedPage = result.plan.pages.first(where: { !$0.unresolvedReasons.isEmpty })?.pageIndex
                ?? result.plan.pages.first?.pageIndex ?? result.analyses.first?.pageIndex ?? 0
            updatePageImage()
        }
    }

    private func updatePageImage() {
        keepOutPreview = nil
        cancelBarCountSuggestion()
        barCountFieldContext = nil
        staffSelectionDrag = nil
        templateFocusBounds = nil
        selectedStaves.removeAll()
        focusedCropID = nil
        correctionSystem = ScoreSystemSelectionRecall.recalledSystemNumber(
            in: review?.overrides ?? [], pageIndex: selectedPage,
            preferred: lastSystemByPage[selectedPage] ?? 1)
        selectionAnchor = nil
        systemFirstBar = ""
        systemBarCount = ""
        assignmentStatus = nil
        pageImage = document.scoreReviewImage(pageIndex: selectedPage)
        if assigningSystems { loadSystemAssignment() }
    }

    private func clearDirectionFocus() {
        focusedDirectionPage = nil
        focusedDirectionBounds = nil
    }

    private func toggleStaff(_ id: Int) {
        if NSEvent.modifierFlags.contains(.shift), let anchor = selectionAnchor {
            let lower = min(anchor, id), upper = max(anchor, id)
            selectedStaves.formUnion((currentAnalysis?.staves ?? []).filter { (lower...upper).contains($0.id) }.map(\.id))
        } else {
            if selectedStaves.contains(id) { selectedStaves.remove(id) } else { selectedStaves.insert(id) }
            selectionAnchor = id
        }
        staffSelectionDidChange()
    }

    private func systemLabel(_ systemIndex: Int, pageIndex: Int? = nil) -> String {
        "Page \((pageIndex ?? selectedPage) + 1) · System \(systemIndex + 1)"
    }

    private func partName(_ id: String) -> String { profile.parts.first { $0.id == id }?.name ?? id }
    private func bandColor(_ id: String) -> Color {
        let colors: [Color] = [.blue, .red, .green, .purple, .orange, .teal]
        return colors[(profile.parts.firstIndex { $0.id == id } ?? 0) % colors.count]
    }

    private func changeReview(_ change: (inout ScoreDetectionReview) -> Void) {
        guard var value = review else { return }
        change(&value)
        value.replan()
        review = value
        updateHeaderPreview()
        errorMessage = nil
    }

    private func excludeCurrentPage(reason: String) {
        guard var value = review else { return }
        do {
            let next = try value.excludePageAsNonMusic(selectedPage, reason: reason)
            review = value
            updateHeaderPreview()
            errorMessage = nil
            if let next { selectedPage = next }
        } catch { errorMessage = error.localizedDescription }
    }

    private func cropEdgeBinding(_ band: ScorePlannedBand, height: Double, top: Bool) -> Binding<Double> {
        Binding(get: {
            let current = review?.plan.bands.first { $0.id == band.id } ?? band
            return (top ? current.topFraction : current.bottomFraction) * height
        }, set: { value in
            guard let current = review?.plan.bands.first(where: { $0.id == band.id }) else { return }
            editCrop(band.id, top: top ? value : current.topFraction * height,
                     bottom: top ? current.bottomFraction * height : value)
        })
    }

    private func editCrop(_ bandID: String, top: Double?, bottom: Double?) {
        guard var value = review else { return }
        do {
            if let top, let bottom { try value.setCropEdges(for: bandID, top: top, bottom: bottom) }
            else { try value.resetCropEdges(for: bandID) }
            review = value
            focusedCropID = bandID
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pageOverride(_ review: ScoreDetectionReview) -> ScorePageOverride {
        guard let page = review.analyses.first(where: { $0.pageIndex == selectedPage }) else {
            return ScorePageOverride(pageIndex: selectedPage, reason: "Instrument assignments reviewed in Auto Extract.", systems: [])
        }
        return ScoreSystemAssignment.pageOverride(page: page,
            pagePlan: review.plan.pages.first { $0.pageIndex == selectedPage },
            existingOverride: review.overrides.first { $0.pageIndex == selectedPage })
    }

    private func editOverride(_ edit: (inout ScorePageOverride) -> Void) {
        changeReview { value in
            var correction = pageOverride(value)
            while correction.systems.count < correctionSystem {
                correction.systems.append(ScoreSystemOverride(systemIndex: correction.systems.count,
                    label: nil, movementLabel: nil, bands: [], omittedParts: []))
            }
            edit(&correction)
            value.overrides.removeAll { $0.pageIndex == selectedPage }
            value.overrides.append(correction)
        }
    }

    private func assignSelected() {
        editOverride { correction in
            for system in correction.systems.indices {
                for index in correction.systems[system].bands.indices {
                    correction.systems[system].bands[index].candidateIDs?.removeAll { selectedStaves.contains($0) }
                }
                correction.systems[system].bands.removeAll { ($0.candidateIDs ?? []).isEmpty && $0.rect == nil }
            }
            correction.ignoredCandidateIDs?.removeAll { selectedStaves.contains($0) }
            correction.systems[correctionSystem - 1].bands.removeAll { $0.partID == correctionPart }
            correction.systems[correctionSystem - 1].omittedParts?.removeAll { $0.partID == correctionPart }
            correction.systems[correctionSystem - 1].bands.append(ScoreBandOverride(partID: correctionPart,
                candidateIDs: selectedStaves.sorted(), rect: nil, label: nil, kind: nil, pageBreakBefore: nil))
            correction.systems[correctionSystem - 1].bands.sort { lhs, rhs in
                (profile.parts.firstIndex { $0.id == lhs.partID } ?? 0) < (profile.parts.firstIndex { $0.id == rhs.partID } ?? 0)
            }
        }
        selectedStaves.removeAll()
    }

    private func ignoreSelected() {
        editOverride { correction in
            correction.reason = "False staff detections ignored in Auto Extract."
            correction.ignoredCandidateIDs = Array(Set(correction.ignoredCandidateIDs ?? []).union(selectedStaves)).sorted()
            for system in correction.systems.indices {
                for index in correction.systems[system].bands.indices {
                    correction.systems[system].bands[index].candidateIDs?.removeAll { selectedStaves.contains($0) }
                }
                correction.systems[system].bands.removeAll { ($0.candidateIDs ?? []).isEmpty && $0.rect == nil }
            }
        }
        selectedStaves.removeAll()
    }

    private func applyReview() {
        guard let review else { return }
        let header = includeSuggestedHeader && document.headerSelection == nil ? proposedHeader : nil
        let previousBandIDs = Set(document.project.bands.map(\.id))
        guard document.addScoreParts(from: review, sourceHeader: header) != nil else {
            errorMessage = "The review is stale, incomplete, or a populated part already has one of these names. Resolve it before adding."
            return
        }
        document.setHeaderSelectionEditing(false)
        if compressRests {
            let addedBandIDs = Set(document.project.bands.map(\.id)).subtracting(previousBandIDs)
            document.autoDetectRestReplacements(bandIDs: addedBandIDs)
        }
        onClose()
    }
}

enum ScoreSystemSelectionRecall {
    /// Assignment advances to the next empty slot. Returning to a page should
    /// reopen its saved system rather than that empty slot.
    static func recalledSystemNumber(in overrides: [ScorePageOverride], pageIndex: Int,
                                     preferred: Int) -> Int {
        let saved = overrides.first(where: { $0.pageIndex == pageIndex })?.systems
            .filter { $0.requiresAssignmentReview != true && !$0.bands.isEmpty }
            .map { $0.systemIndex + 1 }.sorted() ?? []
        return saved.last(where: { $0 <= preferred }) ?? saved.first ?? 1
    }

    static func matchingSystem(in overrides: [ScorePageOverride], pageIndex: Int,
                               selectedIDs: Set<Int>) -> ScoreSystemOverride? {
        guard !selectedIDs.isEmpty,
              let page = overrides.first(where: { $0.pageIndex == pageIndex }) else { return nil }
        return page.systems.first { system in
            system.requiresAssignmentReview != true
                && Set(system.bands.flatMap { $0.candidateIDs ?? [] }) == selectedIDs
        }
    }
}

/// A drag selects detected staff lines, rather than the larger music crops that
/// can overlap neighboring staves. The bounds are the same ones drawn by the
/// numbered staff buttons. Keeping the starting selection makes additive drags
/// reversible as the pointer moves back over an earlier row.
struct ScoreStaffRangeSelection {
    let initialSelection: Set<Int>
    let additive: Bool
    private(set) var rect = CGRect.zero
    private var startY: Double = 0

    init(initialSelection: Set<Int>, additive: Bool) {
        self.initialSelection = initialSelection
        self.additive = additive
    }

    mutating func update(from start: CGPoint, to end: CGPoint, pageSize: CGSize) {
        let startX = max(-24, min(pageSize.width, start.x))
        let endX = max(-24, min(pageSize.width, end.x))
        startY = max(0, min(pageSize.height, start.y))
        let endY = max(0, min(pageSize.height, end.y))
        rect = CGRect(x: min(startX, endX), y: min(startY, endY),
                      width: abs(endX - startX), height: abs(endY - startY))
    }

    func selectedIDs(staves: [ScoreObservedStaff], pageHeight: Double) -> Set<Int> {
        let touched = Set(touchedStaves(staves, pageHeight: pageHeight).map(\.id))
        return additive ? initialSelection.union(touched) : touched
    }

    func anchorID(staves: [ScoreObservedStaff], pageHeight: Double) -> Int? {
        touchedStaves(staves, pageHeight: pageHeight).min { first, second in
            let firstBounds = Self.rowBounds(first, pageHeight: pageHeight)
            let secondBounds = Self.rowBounds(second, pageHeight: pageHeight)
            return abs((firstBounds.lowerBound + firstBounds.upperBound) / 2 - startY)
                < abs((secondBounds.lowerBound + secondBounds.upperBound) / 2 - startY)
        }?.id
    }

    static func rowBounds(_ staff: ScoreObservedStaff, pageHeight: Double) -> ClosedRange<Double> {
        let top = pageHeight * (staff.staffLineFractions.first ?? staff.topFraction)
        let bottom = pageHeight * (staff.staffLineFractions.last ?? staff.bottomFraction)
        return top...max(top + 12, bottom)
    }

    private func touchedStaves(_ staves: [ScoreObservedStaff], pageHeight: Double) -> [ScoreObservedStaff] {
        guard pageHeight > 0 else { return [] }
        return staves.filter { staff in
            let bounds = Self.rowBounds(staff, pageHeight: pageHeight)
            return rect.minY <= bounds.upperBound && rect.maxY >= bounds.lowerBound
        }
    }
}

private struct ScoreStaffSelectionHitArea: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - 24, y: rect.minY, width: rect.width + 24, height: rect.height))
    }
}

private final class ScoreInputThumbnails: ObservableObject {
    @Published private(set) var images: [Int: CGImage] = [:]
    @Published private(set) var failedPages = Set<Int>()
    @Published private(set) var generation = UUID()
    private var sourceData: Data?
    private var rectifications: [PageRectification] = []
    private var requested = Set<Int>()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func configure(data: Data?, rectifications: [PageRectification]) {
        queue.cancelAllOperations()
        sourceData = data
        self.rectifications = rectifications
        requested = []
        images = [:]
        failedPages = []
        generation = UUID()
    }

    func request(_ pageIndex: Int) {
        guard !requested.contains(pageIndex), let data = sourceData else { return }
        requested.insert(pageIndex)
        let token = generation
        let rectification = rectifications.first { $0.pageIndex == pageIndex }
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let image: CGImage? = autoreleasepool {
                guard let pdf = PDFDocument(data: data), let page = pdf.page(at: pageIndex) else { return nil }
                if let rectification {
                    let bounds = page.bounds(for: .mediaBox)
                    let scale = min(240 / max(bounds.width, 1), 340 / max(bounds.height, 1))
                    return SourcePageRenderCache(pdfDocument: pdf, rasterScale: scale)
                        .rectifiedDisplayImage(for: pageIndex, rectification: rectification)
                }
                return NativeScorePageAnalyzer.render(page, maximumWidth: 240, maximumHeight: 340)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !operation.isCancelled, self.generation == token else { return }
                if let image { self.images[pageIndex] = image }
                else { self.failedPages.insert(pageIndex) }
            }
        }
        queue.addOperation(operation)
    }

    deinit { queue.cancelAllOperations() }
}
