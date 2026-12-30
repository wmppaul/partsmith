import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import OSLog
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let partsmithProject = UTType(exportedAs: "com.partsmith.project", conformingTo: .package)
}

private struct StoredProjectEnvelope: Codable {
    var project: ProjectData
}

struct DocumentStateSnapshot {
    var project: ProjectData
    var sourcePDFData: Data?
}

struct RectificationAutoProgress {
    var completedPageCount: Int
    var totalPageCount: Int
    var estimatedPageCount: Int

    var fractionComplete: Double {
        guard totalPageCount > 0 else { return 0 }
        return Double(completedPageCount) / Double(totalPageCount)
    }
}

enum RectificationAutoResult: Equatable {
    case completed(appliedPageCount: Int)
    case cancelled
    /// The source PDF or its coordinate-bound edits changed while estimating.
    case sourceChanged
    case unavailable
}

struct RestAutoProgress {
    var completedBands: Int
    var totalBands: Int
    var recognizedBands: Int

    var fractionComplete: Double {
        totalBands > 0 ? Double(completedBands) / Double(totalBands) : 0
    }
}

enum RestAutoResult: Equatable {
    case completed(replacedBands: Int, totalBars: Int, examinedBands: Int)
    case cancelled
    case sourceChanged
    case unavailable
}

/// Keeping recognition independent from document mutation also permits exact
/// cancellation and stale-source checks without relying on OCR timing.
typealias RestAutoBandRecognizer = (CGImage, CGRect, StaffDetectionResult, () -> Bool) -> ScoreRestDetector.Detection?

struct StaffDetectionPage {
    var pageIndex: Int
    var image: CGImage
    var result: StaffDetectionResult
    var sourcePDFData: Data
    var rectification: PageRectification?
}

struct ScoreDetectionProgress {
    var completedPages: Int
    var totalPages: Int
    var directionPhase: ScoreDirectionPhase? = nil
}

struct ScoreDetectionReview {
    var profile: ScoreExtractionProfile
    var analyses: [ScorePageAnalysis]
    var plan: ScoreExtractionPlan
    var overrides: [ScorePageOverride] = []
    var beforeMovementTrim: [Int: ScoreKeepOutSnapshot] = [:]
    /// Nil retains the whole-source scope used by existing callers. Explicit
    /// selections keep their original PDF indices, even when they are sparse.
    var selectedPageIndices: Set<Int>? = nil
    var excludedPageReasons: [Int: String] = [:]
    var autoSkippedPageIndices: Set<Int> = []
    /// An explicitly chosen header can come from outside the music selection.
    var sourceHeaderPageIndex: Int? = nil
    var suggestedSourceHeader: SourceHeaderSelection? = nil
    var sourcePDFData: Data
    var rectifications: [PageRectification]
    var directionIssues: [ScoreDirectionIssue] = []
    var directionReferences: [ScoreDirectionReference] = []
    var directionBindings: [Int: ScoreDirectionPageBinding] = [:]

    func canUseHeader(on pageIndex: Int) -> Bool {
        if let sourceHeaderPageIndex { return pageIndex == sourceHeaderPageIndex }
        return analyses.contains { $0.pageIndex == pageIndex } && excludedPageReasons[pageIndex] == nil
    }

    /// Establish optional nonmusic exclusions before the first expensive crop
    /// plan. Keep every analysis so restoring an excluded page still works.
    static func initial(
        profile: ScoreExtractionProfile, analyses: [ScorePageAnalysis],
        overrides: [ScorePageOverride] = [], selectedPageIndices: Set<Int>? = nil,
        sourceHeaderPageIndex: Int? = nil,
        suggestedSourceHeader: SourceHeaderSelection? = nil,
        sourcePDFData: Data, rectifications: [PageRectification],
        directionIssues: [ScoreDirectionIssue] = [], directionReferences: [ScoreDirectionReference] = [],
        isCancelled: () -> Bool = { false }
    ) -> ScoreDetectionReview {
        let skipped = Set(analyses.filter(canAutomaticallySkip).map(\.pageIndex))
        let reasons = Dictionary(uniqueKeysWithValues: skipped.map { ($0, "No staves were detected on this page.") })
        let plan = ScoreExtractionPlanner.plan(pages: analyses.filter { !skipped.contains($0.pageIndex) },
            profile: profile, overrides: overrides.filter { !skipped.contains($0.pageIndex) }, isCancelled: isCancelled)
        var review = ScoreDetectionReview(profile: profile, analyses: analyses, plan: plan, overrides: overrides,
            selectedPageIndices: selectedPageIndices, excludedPageReasons: reasons, autoSkippedPageIndices: skipped,
            sourceHeaderPageIndex: sourceHeaderPageIndex,
            suggestedSourceHeader: suggestedSourceHeader, sourcePDFData: sourcePDFData, rectifications: rectifications,
            directionIssues: directionIssues, directionReferences: directionReferences)
        review.captureDirectionBindings()
        return review
    }

    mutating func replan() {
        captureDirectionBindings()
        var next = makePlan()
        let stale = directionBindings.compactMap { pageIndex, binding -> Int? in
            guard excludedPageReasons[pageIndex] == nil else { return nil }
            guard let page = analyses.first(where: { $0.pageIndex == pageIndex }) else { return pageIndex }
            return binding.profile != profile || binding.staves != page.staves
                || binding.ignoredCandidateIDs != (overrides.first { $0.pageIndex == pageIndex }?.ignoredCandidateIDs?.sorted() ?? [])
                || binding.assignments != directionAssignments(on: pageIndex, plan: next) ? pageIndex : nil
        }
        for pageIndex in stale { clearAutomaticDirections(on: pageIndex) }
        if !stale.isEmpty { next = makePlan() }
        plan = next
    }

    private func makePlan() -> ScoreExtractionPlan {
        let input = beforeMovementTrim.isEmpty ? self : planningWithoutCutEndings()
        return ScoreExtractionPlanner.plan(pages: input.analyses.filter { excludedPageReasons[$0.pageIndex] == nil },
            profile: profile, overrides: input.overrides.filter { excludedPageReasons[$0.pageIndex] == nil })
    }

    func nextPageNeedingReview(after pageIndex: Int) -> Int? {
        let unresolved = plan.pages.filter { !$0.unresolvedReasons.isEmpty }.map(\.pageIndex).sorted()
        return unresolved.first { $0 > pageIndex } ?? unresolved.first
    }

    enum PageExclusionError: LocalizedError {
        case unavailablePage, missingReason
        var errorDescription: String? {
            switch self {
            case .unavailablePage: return "This source page is no longer available. Run Auto again."
            case .missingReason: return "Enter why this page has no score music, such as a blank page or publisher catalogue."
            }
        }
    }

    /// Successfully read pages without detected staves are optional to inspect.
    /// Call only for a new detection result so restoring a page remains effective.
    mutating func automaticallyExcludePagesWithoutStaves() {
        for page in analyses where Self.canAutomaticallySkip(page) && excludedPageReasons[page.pageIndex] == nil {
            excludedPageReasons[page.pageIndex] = "No staves were detected on this page."
            autoSkippedPageIndices.insert(page.pageIndex)
        }
        replan()
    }

    fileprivate static func canAutomaticallySkip(_ page: ScorePageAnalysis) -> Bool {
        page.staves.isEmpty && page.imageWidth > 0 && page.imageHeight > 0
            && page.pageWidth.isFinite && page.pageWidth > 0
            && page.pageHeight.isFinite && page.pageHeight > 0
    }

    mutating func restoreExcludedPage(_ pageIndex: Int) {
        excludedPageReasons.removeValue(forKey: pageIndex)
        autoSkippedPageIndices.remove(pageIndex)
        replan()
    }

    /// Records an optional explicit exclusion and returns a useful next page to inspect.
    @discardableResult
    mutating func excludePageAsNonMusic(_ pageIndex: Int, reason: String) throws -> Int? {
        guard analyses.contains(where: { $0.pageIndex == pageIndex }) else { throw PageExclusionError.unavailablePage }
        let reviewedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reviewedReason.isEmpty else { throw PageExclusionError.missingReason }
        excludedPageReasons[pageIndex] = reviewedReason
        autoSkippedPageIndices.remove(pageIndex)
        replan()
        return nextPageNeedingReview(after: pageIndex)
            ?? plan.pages.first(where: { !$0.assignments.isEmpty })?.pageIndex
    }

    enum CropEditError: LocalizedError {
        case unavailableBand, invalidEdges, incompletePage
        var errorDescription: String? {
            switch self {
            case .unavailableBand: return "This crop is no longer available. Review the current page assignments first."
            case .invalidEdges: return "Keep the crop inside the source page, with Top above Bottom and every assigned staff line, including its tilted ends, inside it."
            case .incompletePage: return "Resolve this page's staff assignments before changing crop edges."
            }
        }
    }

    /// Edits only the proposal. Applying the complete review remains one undoable edit.
    mutating func setCropEdges(for bandID: String, top: Double, bottom: Double) throws {
        guard let band = plan.bands.first(where: { $0.id == bandID }),
              band.generatedRest == nil,
              let page = analyses.first(where: { $0.pageIndex == band.pageIndex }) else {
            throw CropEditError.unavailableBand
        }
        let staves = page.staves.filter { band.candidateIDs.contains($0.id) }
        let skewReach = abs(tan(page.analysisSkewDegrees * .pi / 180)) * page.pageWidth / 2
        guard top.isFinite, bottom.isFinite, top >= 0, top < bottom, bottom <= page.pageHeight,
              skewReach.isFinite,
              staves.allSatisfy({
                  max(0, ($0.staffLineFractions.first ?? -1) * page.pageHeight - skewReach) >= top
                      && min(page.pageHeight, ($0.staffLineFractions.last ?? 2) * page.pageHeight + skewReach) <= bottom
              }) else { throw CropEditError.invalidEdges }
        try setCrop(for: band, rect: [band.leftFraction * page.pageWidth, top,
                                      (1 - band.rightFraction) * page.pageWidth, bottom])
    }

    mutating func resetCropEdges(for bandID: String) throws {
        guard let band = plan.bands.first(where: { $0.id == bandID }), band.generatedRest == nil else { throw CropEditError.unavailableBand }
        try setCrop(for: band, rect: nil)
    }

    private mutating func setCrop(for band: ScorePlannedBand, rect: [Double]?) throws {
        guard let page = analyses.first(where: { $0.pageIndex == band.pageIndex }),
              let pagePlan = plan.pages.first(where: { $0.pageIndex == band.pageIndex }),
              pagePlan.unresolvedReasons.isEmpty, excludedPageReasons[band.pageIndex] == nil else {
            throw CropEditError.incompletePage
        }
        // Existing overrides carry omission reasons, movement headings, cues and
        // shared markings. Preserve them verbatim when changing a single edge.
        let existing = overrides.first(where: { $0.pageIndex == band.pageIndex })
        var correction = ScoreSystemAssignment.pageOverride(page: page, pagePlan: pagePlan, existingOverride: existing)
        if existing == nil { correction.reason = "Crop edges reviewed in Auto Extract." }
        guard let systemIndex = correction.systems.firstIndex(where: { $0.systemIndex == band.systemIndex }),
              let bandIndex = correction.systems[systemIndex].bands.firstIndex(where: { $0.partID == band.partID }) else {
            throw CropEditError.unavailableBand
        }
        correction.systems[systemIndex].bands[bandIndex].rect = rect
        var proposal = self
        proposal.overrides.removeAll { $0.pageIndex == band.pageIndex }
        proposal.overrides.append(correction)
        proposal.replan()
        guard proposal.plan.pages.first(where: { $0.pageIndex == band.pageIndex })?.unresolvedReasons.isEmpty == true else {
            throw CropEditError.incompletePage
        }
        self = proposal
    }
}

final class PartsmithDocument: ReferenceFileDocument, ObservableObject {
    static var readableContentTypes: [UTType] { [.partsmithProject] }
    private static let defaultPartPalette: [NSColor] = [
        .systemBlue,
        .systemRed,
        .systemGreen,
        .systemOrange,
        .systemPurple,
        .systemTeal,
        .systemPink,
        .systemIndigo
    ]
    private static let rectificationLogger = Logger(subsystem: "Partsmith", category: "Rectification")
    private static let barNumberLogger = Logger(subsystem: "Partsmith", category: "BarNumbers")
    private var isApplyingStateSnapshot = false
    private var isInvalidatingRestReplacements = false

    @Published var project: ProjectData {
        didSet {
            if project.pageRectifications != oldValue.pageRectifications {
                invalidateInstrumentNameHighlights()
            }
            if !isApplyingStateSnapshot && !isInvalidatingRestReplacements {
                invalidateRestReplacements(relativeTo: oldValue, sourceChanged: false)
            }
        }
    }
    @Published var sourcePDFData: Data? {
        didSet {
            if sourcePDFData != oldValue {
                invalidateInstrumentNameHighlights()
                if !isApplyingStateSnapshot {
                    invalidateRestReplacements(relativeTo: project, sourceChanged: true)
                }
            }
        }
    }
    @Published var selectedPartID: UUID?
    @Published var selectedBandID: UUID?
    @Published var revealBandRequest: UUID?
    @Published var currentPageIndex: Int {
        didSet {
            if currentPageIndex != oldValue,
               instrumentNameDraft != nil || instrumentNameOperation != nil {
                clearPendingInstrumentNameSelection(message: "The displayed page changed. Select the instrument again.")
            }
        }
    }
    @Published var canvasMode: CanvasMode {
        didSet {
            if canvasMode == .source, let group = selectedCombination {
                selectedPartID = group.memberIDs.first
                selectedBandID = nil
            }
        }
    }
    @Published var zoomMode: ZoomMode
    @Published var isEditingHeaderSelection: Bool {
        didSet {
            if isEditingHeaderSelection, !oldValue,
               instrumentNameDraft != nil || instrumentNameOperation != nil {
                clearPendingInstrumentNameSelection(message: "Finish selecting the header, then select the instrument again.")
            }
        }
    }
    @Published var isEditingPageRectification: Bool {
        didSet {
            if isEditingPageRectification, !oldValue,
               instrumentNameDraft != nil || instrumentNameOperation != nil {
                clearPendingInstrumentNameSelection(message: "The displayed page changed. Select the instrument again.")
            }
        }
    }
    @Published private(set) var rectificationAutoProgress: RectificationAutoProgress?
    @Published private(set) var scoreDetectionProgress: ScoreDetectionProgress?
    @Published private(set) var restAutoProgress: RestAutoProgress?
    @Published var previewScaleInfo: PartRenderScaleInfo?
    @Published private(set) var restAutoStatus: String?
    @Published var isPickingInstrumentNames = false {
        didSet {
            if !isPickingInstrumentNames, oldValue {
                clearPendingInstrumentNameSelection()
                instrumentNameHighlights = []
            }
        }
    }
    @Published private(set) var instrumentNamePick: ScoreInstrumentNamePick?
    @Published private(set) var instrumentNameDraft: ScoreInstrumentNameDraft?
    @Published private(set) var instrumentNameHighlights: [ScoreInstrumentNamePick] = []
    @Published private(set) var instrumentNamePickMessage: String?
    @Published private(set) var isRecognizingInstrumentName = false

    weak var undoManager: UndoManager?

    private var cachedPDFDocument: PDFDocument?
    private var sourcePageRenderCache: SourcePageRenderCache?
    private var bandTemplateHalfHeight: Double?
    private var rectificationAutoRunID: UUID?
    private var rectificationAutoOperation: BlockOperation?
    private var rectificationAutoCompletion: ((RectificationAutoResult) -> Void)?
    private var restAutoRunID: UUID?
    private var restAutoOperation: BlockOperation?
    private var restAutoCompletion: ((RestAutoResult) -> Void)?
    private let restDetectionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Partsmith.RestDetection"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let barNumberDetectionQueue = DispatchQueue(label: "Partsmith.BarNumberDetection", qos: .userInitiated)
    // A tie-breaker for conflicting manual labels. Re-read the value from the
    // current project so deleted bands and undone edits cannot seed new ones.
    private var lastManualBarBandID: UUID?
    private var staffDetectionOperation: BlockOperation?
    private var scoreDetectionOperation: BlockOperation?
    private var instrumentNameOperation: BlockOperation?
    private var instrumentNameDraftContext: (id: UUID, source: Data, rectification: PageRectification?)?
    private let instrumentNameQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Partsmith.InstrumentNameRecognition"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let staffDetectionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Partsmith.StaffDetection"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private enum BandCopyScope {
        case allParts
        case selectedPart(UUID)
    }

    init(project: ProjectData = .empty, sourcePDFData: Data? = nil) {
        self.project = project
        self.sourcePDFData = sourcePDFData
        self.selectedPartID = project.parts.first?.id
        self.selectedBandID = nil
        self.currentPageIndex = 0
        self.canvasMode = .source
        self.zoomMode = .fitWidth
        self.isEditingHeaderSelection = false
        self.isEditingPageRectification = false
        self.bandTemplateHalfHeight = project.bands.max(by: { $0.createdAt < $1.createdAt }).map { band in
            Self.bandHalfHeight(for: band)
        }
        rebuildPDFCache()
    }

    deinit {
        restAutoOperation?.cancel()
    }

    required init(configuration: ReadConfiguration) throws {
        let loadedProject: ProjectData
        let loadedSourcePDFData: Data?

        if let wrappers = configuration.file.fileWrappers, let projectWrapper = wrappers["project.json"]?.regularFileContents {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(StoredProjectEnvelope.self, from: projectWrapper)
            loadedProject = envelope.project
            loadedSourcePDFData = wrappers["source.pdf"]?.regularFileContents
        } else if let regularContents = configuration.file.regularFileContents {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(StoredProjectEnvelope.self, from: regularContents)
            loadedProject = envelope.project
            loadedSourcePDFData = nil
        } else {
            loadedProject = .empty
            loadedSourcePDFData = nil
        }

        self.project = loadedProject
        self.sourcePDFData = loadedSourcePDFData
        self.selectedPartID = loadedProject.parts.first?.id
        self.selectedBandID = nil
        self.currentPageIndex = 0
        self.canvasMode = .source
        self.zoomMode = .fitWidth
        self.isEditingHeaderSelection = false
        self.isEditingPageRectification = false
        self.bandTemplateHalfHeight = loadedProject.bands.max(by: { $0.createdAt < $1.createdAt }).map { band in
            Self.bandHalfHeight(for: band)
        }
        rebuildPDFCache()
        clampSelectionsToCurrentState()
    }

    func snapshot(contentType: UTType) throws -> DocumentStateSnapshot {
        currentState()
    }

    func fileWrapper(snapshot: DocumentStateSnapshot, configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let jsonWrapper = FileWrapper(regularFileWithContents: try encoder.encode(StoredProjectEnvelope(project: snapshot.project)))
        jsonWrapper.preferredFilename = "project.json"

        var wrappers: [String: FileWrapper] = ["project.json": jsonWrapper]

        if let sourcePDFData = snapshot.sourcePDFData {
            let pdfWrapper = FileWrapper(regularFileWithContents: sourcePDFData)
            pdfWrapper.preferredFilename = "source.pdf"
            wrappers["source.pdf"] = pdfWrapper
        }

        let directoryWrapper = FileWrapper(directoryWithFileWrappers: wrappers)
        directoryWrapper.preferredFilename = "\(snapshot.project.projectName).partsmithproject"
        return directoryWrapper
    }

    var pdfDocument: PDFDocument? {
        if cachedPDFDocument == nil, let sourcePDFData {
            cachedPDFDocument = PDFDocument(data: sourcePDFData)
            if let cachedPDFDocument {
                sourcePageRenderCache = SourcePageRenderCache(pdfDocument: cachedPDFDocument)
            }
        }
        return cachedPDFDocument
    }

    var selectedPart: PartModel? {
        guard let selectedPartID else { return nil }
        return part(withID: selectedPartID)
    }

    var selectedCombination: CombinedPart? {
        project.combinedParts.first { $0.id == selectedPartID }
    }

    var selectedBand: BandModel? {
        guard let selectedBandID else { return nil }
        return project.bands.first(where: { $0.id == selectedBandID })
    }

    func part(withID partID: UUID) -> PartModel? {
        project.parts.first(where: { $0.id == partID })
            ?? project.combinedParts.first(where: { $0.id == partID })?.output
    }

    func band(withID bandID: UUID) -> BandModel? {
        project.bands.first(where: { $0.id == bandID })
    }

    func bands(on pageIndex: Int) -> [BandModel] {
        project.bands(on: pageIndex)
    }

    func bandCount(for partID: UUID) -> Int {
        project.bands.filter { $0.partID == partID && !$0.excluded }.count
    }

    func outputBands(for partID: UUID) -> [BandModel] {
        project.sortedBands(for: partID).filter { !$0.excluded }
    }

    func colorMap() -> [UUID: NSColor] {
        Dictionary(uniqueKeysWithValues: project.parts.map { ($0.id, $0.nsColor) })
    }

    var suggestedNewPartColor: NSColor {
        Self.defaultPartPalette[project.parts.count % Self.defaultPartPalette.count]
    }

    var canCopyCurrentPageBandsToNextPage: Bool {
        canCopyBands(from: currentPageIndex, to: [currentPageIndex + 1], scope: .allParts)
    }

    var canCopySelectedPartBandsToNextPage: Bool {
        guard let selectedPartID else { return false }
        return canCopyBands(from: currentPageIndex, to: [currentPageIndex + 1], scope: .selectedPart(selectedPartID))
    }

    var canCopyCurrentPageBandsToRemainingPages: Bool {
        canCopyBands(from: currentPageIndex, to: remainingPageIndices(after: currentPageIndex), scope: .allParts)
    }

    var canCopySelectedPartBandsToRemainingPages: Bool {
        guard let selectedPartID else { return false }
        return canCopyBands(
            from: currentPageIndex,
            to: remainingPageIndices(after: currentPageIndex),
            scope: .selectedPart(selectedPartID)
        )
    }

    var headerSelection: SourceHeaderSelection? {
        project.projectSettings.headerSelection
    }

    var headerSelectionOnCurrentPage: SourceHeaderSelection? {
        guard let headerSelection, headerSelection.pageIndex == currentPageIndex else { return nil }
        return headerSelection
    }

    var currentPageRectification: PageRectification? {
        project.pageRectifications.first(where: { $0.pageIndex == currentPageIndex })
    }

    var isAutoEstimatingPageRectifications: Bool {
        rectificationAutoProgress != nil
    }

    var canAutoEstimateCurrentPageRectification: Bool {
        isEditingPageRectification == false &&
        isAutoEstimatingPageRectifications == false &&
        pdfDocument?.page(at: currentPageIndex) != nil
    }

    var canAutoEstimateAllPageRectifications: Bool {
        isEditingPageRectification == false &&
        isAutoEstimatingPageRectifications == false &&
        (pdfDocument?.pageCount ?? 0) > 0
    }

    var usesRectifiedDisplayForCurrentPage: Bool {
        isEditingPageRectification == false && currentPageRectification != nil
    }

    var sourceDisplayPageIndex: Int {
        usesRectifiedDisplayForCurrentPage ? 0 : currentPageIndex
    }

    func sourceDisplayDocumentForCurrentPage() -> PDFDocument? {
        guard let pdfDocument else { return nil }
        guard usesRectifiedDisplayForCurrentPage else { return pdfDocument }
        guard let currentPageRectification else { return pdfDocument }
        return sourcePageRenderCache?.rectifiedDisplayDocument(for: currentPageIndex, rectification: currentPageRectification) ?? pdfDocument
    }

    func sourceDisplayImageForCurrentPage() -> CGImage? {
        guard usesRectifiedDisplayForCurrentPage else { return nil }
        guard let currentPageRectification else { return nil }
        return sourcePageRenderCache?.rectifiedDisplayImage(
            for: currentPageIndex,
            rectification: currentPageRectification
        )
    }

    func sourceDisplayPageBoundsForCurrentPage() -> CGRect? {
        guard let pdfDocument else { return nil }
        if usesRectifiedDisplayForCurrentPage {
            return sourcePageRenderCache?.pageBounds(for: currentPageIndex)
        }
        return pdfDocument.page(at: currentPageIndex)?.bounds(for: .mediaBox)
    }

    func detectStaffBands(completion: @escaping (StaffDetectionPage?) -> Void) {
        cancelStaffDetection()
        guard let sourcePDFData else { completion(nil); return }
        let pageIndex = currentPageIndex
        let rectification = currentPageRectification
        let operation = BlockOperation()
        staffDetectionOperation = operation
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            // Each worker owns its PDFKit document and render cache. No mutable
            // PDFKit/AppKit state crosses from the editor into this queue.
            let backgroundPDF = PDFDocument(data: sourcePDFData)
            let bounds = backgroundPDF?.page(at: pageIndex)?.bounds(for: .mediaBox)
            let cache = backgroundPDF.map {
                SourcePageRenderCache(pdfDocument: $0, rasterScale: 1800 / max(bounds?.width ?? 612, 1))
            }
            let detectionImage: CGImage?
            if let rectification {
                // Never detect in original coordinates after a failed
                // rectification: the editor's bands refer to corrected space.
                detectionImage = cache?.rectifiedDisplayImage(for: pageIndex, rectification: rectification)
            } else {
                detectionImage = cache?.imageForDetection(pageIndex: pageIndex, rectification: nil)?.image
            }
            guard !operation.isCancelled else { return }
            let review = detectionImage.map {
                StaffDetectionPage(
                    pageIndex: pageIndex, image: $0,
                    result: StaffBandDetector.detect(in: $0, isCancelled: { operation.isCancelled }),
                    sourcePDFData: sourcePDFData, rectification: rectification
                )
            }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, let operation,
                      self.staffDetectionOperation === operation, !operation.isCancelled else { return }
                self.staffDetectionOperation = nil
                guard let review, self.isStaffDetectionCurrent(review) else { completion(nil); return }
                completion(review)
            }
        }
        staffDetectionQueue.addOperation(operation)
    }

    func cancelStaffDetection() {
        staffDetectionOperation?.cancel()
        staffDetectionOperation = nil
    }

    /// Analyze the selected source pages with an explicitly supplied instrument order.
    /// Each worker owns its PDFKit objects; only small geometric results return to the UI.
    func detectScore(profile: ScoreExtractionProfile, findSourceHeader: Bool = false,
                     sourceHeaderPageIndex: Int? = nil,
                     pageIndices: Set<Int>? = nil,
                     copySharedDirections: Bool = false, directionRunner: ScoreSharedDirectionRunner? = nil,
                     completion: @escaping (ScoreDetectionReview?) -> Void) {
        cancelScoreDetection()
        cancelStaffDetection()
        guard let data = sourcePDFData, let pageCount = pdfDocument?.pageCount, pageCount > 0 else {
            completion(nil); return
        }
        let selectedPages = pageIndices?.sorted() ?? Array(0..<pageCount)
        let headerPage = findSourceHeader ? sourceHeaderPageIndex : nil
        guard !selectedPages.isEmpty, selectedPages.allSatisfy({ (0..<pageCount).contains($0) }),
              headerPage.map({ (0..<pageCount).contains($0) }) ?? true else {
            completion(nil); return
        }
        let rectifications = project.pageRectifications
        let operation = BlockOperation()
        scoreDetectionOperation = operation
        scoreDetectionProgress = ScoreDetectionProgress(completedPages: 0, totalPages: selectedPages.count)
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled, let pdf = PDFDocument(data: data) else { return }
            var analyses: [ScorePageAnalysis] = []
            var suggestedSourceHeader: SourceHeaderSelection?
            var triedSourceHeader = false
            func renderPage(_ pageIndex: Int) -> CGImage? {
                if let rectification = rectifications.first(where: { $0.pageIndex == pageIndex }) {
                    // Let each corrected raster go when its page has been processed.
                    let cache = SourcePageRenderCache(pdfDocument: pdf, rasterScale: 2.5)
                    return cache.rectifiedDisplayImage(for: pageIndex, rectification: rectification)
                }
                return pdf.page(at: pageIndex).flatMap { NativeScorePageAnalyzer.render($0) }
            }
            // A separate header page never enters assignment, direction copying or rest counting.
            if let headerPage, !selectedPages.contains(headerPage) {
                autoreleasepool {
                    guard let image = renderPage(headerPage) else { return }
                    suggestedSourceHeader = ScoreSourceHeaderDetector.detect(in: image, pageIndex: headerPage,
                        allowTitlePage: true, isCancelled: { operation.isCancelled })?.selection
                }
            }
            for (selectedOffset, pageIndex) in selectedPages.enumerated() {
                guard !operation.isCancelled else { return }
                let analysis: ScorePageAnalysis = autoreleasepool {
                    let page = pdf.page(at: pageIndex)
                    let bounds = page?.bounds(for: .mediaBox) ?? .zero
                    guard let image = renderPage(pageIndex) else {
                        return ScorePageAnalysis(pageIndex: pageIndex, pageWidth: bounds.width, pageHeight: bounds.height,
                            imageWidth: 0, imageHeight: 0, staves: [], warnings: ["Page could not be rendered; review or restore the source."])
                    }
                    let analysis = NativeScorePageAnalyzer.analyze(pageIndex: pageIndex, image: image,
                        pageWidth: bounds.width, pageHeight: bounds.height, isCancelled: { operation.isCancelled })
                    if findSourceHeader, !triedSourceHeader,
                       headerPage.map({ $0 == pageIndex }) ?? !analysis.staves.isEmpty {
                        triedSourceHeader = true
                        suggestedSourceHeader = ScoreSourceHeaderDetector.detect(in: image, pageIndex: pageIndex,
                            staves: analysis.staves, allowTitlePage: headerPage != nil,
                            isCancelled: { operation.isCancelled })?.selection
                    }
                    return analysis
                }
                analyses.append(analysis)
                DispatchQueue.main.async { [weak self, weak operation] in
                    guard let self, let operation, self.scoreDetectionOperation === operation, !operation.isCancelled else { return }
                    self.scoreDetectionProgress = ScoreDetectionProgress(completedPages: selectedOffset + 1, totalPages: selectedPages.count)
                }
            }
            var directionIssues: [ScoreDirectionIssue] = []
            var directionReferences: [ScoreDirectionReference] = []
            if copySharedDirections, !operation.isCancelled {
                let runner: ScoreSharedDirectionRunner = directionRunner ?? ScoreSharedDirectionWorkflow.run
                let result = runner(pdf, analyses, profile, rectifications, { value in
                    DispatchQueue.main.async { [weak self, weak operation] in
                        guard let self, let operation, self.scoreDetectionOperation === operation, !operation.isCancelled else { return }
                        self.scoreDetectionProgress = ScoreDetectionProgress(completedPages: value.completedPages,
                            totalPages: value.totalPages, directionPhase: value.phase)
                    }
                }, { operation.isCancelled })
                guard !operation.isCancelled else { return }
                analyses = result.analyses
                directionIssues = result.issues
                directionReferences = result.references
            }
            let review = ScoreDetectionReview.initial(profile: profile, analyses: analyses,
                                               selectedPageIndices: pageIndices,
                                               sourceHeaderPageIndex: headerPage,
                                               suggestedSourceHeader: suggestedSourceHeader,
                                               sourcePDFData: data, rectifications: rectifications,
                                               directionIssues: directionIssues, directionReferences: directionReferences,
                                               isCancelled: { operation.isCancelled })
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, let operation, self.scoreDetectionOperation === operation, !operation.isCancelled else { return }
                self.scoreDetectionOperation = nil
                self.scoreDetectionProgress = nil
                completion(self.isScoreDetectionCurrent(review) ? review : nil)
            }
        }
        staffDetectionQueue.addOperation(operation)
    }

    func cancelScoreDetection() {
        scoreDetectionOperation?.cancel()
        scoreDetectionOperation = nil
        scoreDetectionProgress = nil
    }

    var savedScoreProfile: ScoreExtractionProfile? {
        guard let setup = project.projectSettings.instrumentationSetup else { return nil }
        return ScoreExtractionProfile(parts: setup.instruments.map {
            ScorePartDefinition(id: $0.id, name: $0.name, staffCount: $0.staffCount,
                topPaddingStaffSpaces: $0.topPaddingStaffSpaces, bottomPaddingStaffSpaces: $0.bottomPaddingStaffSpaces, hasLyrics: $0.hasLyrics)
        }, topPaddingStaffSpaces: setup.topPaddingStaffSpaces, bottomPaddingStaffSpaces: setup.bottomPaddingStaffSpaces,
           leftTrimPoints: setup.leftTrimPoints, rightTrimPoints: setup.rightTrimPoints, cropMode: setup.cropMode,
           requiresSystemAssignment: setup.requiresSystemAssignment)
    }

    private static func instrumentationSetup(for profile: ScoreExtractionProfile) -> ScoreInstrumentationSetup {
        ScoreInstrumentationSetup(instruments: profile.parts.map {
            ScoreInstrumentationSetup.Instrument(id: $0.id, name: $0.name, staffCount: $0.staffCount,
                topPaddingStaffSpaces: $0.topPaddingStaffSpaces, bottomPaddingStaffSpaces: $0.bottomPaddingStaffSpaces, hasLyrics: $0.hasLyrics)
        }, topPaddingStaffSpaces: profile.topPaddingStaffSpaces, bottomPaddingStaffSpaces: profile.bottomPaddingStaffSpaces,
           leftTrimPoints: profile.leftTrimPoints, rightTrimPoints: profile.rightTrimPoints, cropMode: profile.cropMode,
           requiresSystemAssignment: profile.requiresSystemAssignment)
    }

    func saveScoreProfile(_ profile: ScoreExtractionProfile) {
        let setup = Self.instrumentationSetup(for: profile)
        guard project.projectSettings.instrumentationSetup != setup else { return }
        commit(actionName: "Save Instrumentation Setup") { project, _ in
            project.projectSettings.instrumentationSetup = setup
        }
    }

    func isScoreDetectionCurrent(_ review: ScoreDetectionReview) -> Bool {
        let pageCount = pdfDocument?.pageCount ?? 0
        let selectedPages = review.selectedPageIndices?.sorted() ?? Array(0..<pageCount)
        return !selectedPages.isEmpty && selectedPages.allSatisfy({ (0..<pageCount).contains($0) })
            && review.sourcePDFData == sourcePDFData && review.rectifications == project.pageRectifications
            && review.analyses.map(\.pageIndex) == selectedPages
    }

    func scoreReviewImage(pageIndex: Int) -> CGImage? {
        guard let page = pdfDocument?.page(at: pageIndex) else { return nil }
        if let rectification = project.pageRectifications.first(where: { $0.pageIndex == pageIndex }) {
            return sourcePageRenderCache?.rectifiedDisplayImage(for: pageIndex, rectification: rectification)
        }
        return NativeScorePageAnalyzer.render(page)
    }

    /// The point is normalized in the currently displayed page, top to bottom.
    /// No project data changes until the user accepts the instrument setup.
    func pickInstrumentName(at point: CGPoint, pageIndex: Int) {
        pickInstrumentName(at: point, region: nil, pageIndex: pageIndex)
    }

    /// Reread a user-drawn box in displayed-page coordinates.
    func pickInstrumentName(in region: CGRect, pageIndex: Int) {
        pickInstrumentName(at: CGPoint(x: region.midX, y: region.midY), region: region, pageIndex: pageIndex)
    }

    private func pickInstrumentName(at point: CGPoint, region: CGRect?, pageIndex: Int) {
        clearPendingInstrumentNameSelection()
        guard isPickingInstrumentNames else { return }
        guard region.map(Self.isValidInstrumentNameRegion) ?? true else { return }
        guard pageIndex == currentPageIndex, !isEditingPageRectification, !isEditingHeaderSelection,
              point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y),
              let data = sourcePDFData, let image = scoreReviewImage(pageIndex: pageIndex) else {
            instrumentNamePickMessage = "Show a score page, then click a name or draw a box beside an unnamed staff."
            return
        }
        let rectification = currentPageRectification
        let draftBounds = region ?? CGRect(x: max(0, min(point.x - 0.08, 0.84)),
            y: max(0, min(point.y - 0.0125, 0.975)), width: 0.16, height: 0.025)
        let operation = BlockOperation()
        instrumentNameOperation = operation
        isRecognizingInstrumentName = true
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let candidate: ScoreInstrumentNameDetector.Candidate?
            if let region {
                candidate = ScoreInstrumentNameDetector.recognize(in: image, region: region,
                    isCancelled: { operation.isCancelled })
            } else {
                candidate = ScoreInstrumentNameDetector.recognize(in: image, at: point,
                    isCancelled: { operation.isCancelled })
            }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, let operation, self.instrumentNameOperation === operation,
                      !operation.isCancelled else { return }
                self.instrumentNameOperation = nil
                self.isRecognizingInstrumentName = false
                guard self.isPickingInstrumentNames else { return }
                guard self.sourcePDFData == data, self.currentPageIndex == pageIndex,
                      self.currentPageRectification == rectification,
                      !self.isEditingPageRectification, !self.isEditingHeaderSelection else {
                    self.instrumentNamePickMessage = "The displayed page changed. Click its instrument name again."
                    return
                }
                guard let candidate else {
                    let draft = ScoreInstrumentNameDraft(id: UUID(), pageIndex: pageIndex, bounds: draftBounds)
                    self.instrumentNameDraftContext = (draft.id, data, rectification)
                    self.instrumentNameDraft = draft
                    self.instrumentNamePickMessage = "No printed name found. Type a name below."
                    return
                }
                let pick = ScoreInstrumentNamePick(id: UUID(), name: candidate.text,
                    suggestedStaffCount: ScoreInstrumentNameDetector.suggestedStaffCount(for: candidate.text),
                    pageIndex: pageIndex, bounds: candidate.bounds)
                self.publishInstrumentNamePick(pick)
            }
        }
        instrumentNameQueue.addOperation(operation)
    }

    /// Manual and recognized names share the same occurrence identity and list
    /// uniquing path. Neither changes the project before Auto is accepted.
    @discardableResult
    func confirmInstrumentNameDraft(name: String, staffCount: Int) -> Bool {
        guard let draft = instrumentNameDraft, let context = instrumentNameDraftContext,
              context.id == draft.id, isPickingInstrumentNames,
              !isEditingPageRectification, !isEditingHeaderSelection,
              currentPageIndex == draft.pageIndex, sourcePDFData == context.source,
              currentPageRectification == context.rectification,
              Self.isValidInstrumentNameRegion(draft.bounds) else {
            cancelInstrumentNameDraft()
            return false
        }
        let trimmedName = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !trimmedName.isEmpty, (1...4).contains(staffCount) else { return false }
        let pick = ScoreInstrumentNamePick(id: draft.id, name: trimmedName,
            suggestedStaffCount: staffCount, pageIndex: draft.pageIndex, bounds: draft.bounds)
        clearPendingInstrumentNameSelection()
        publishInstrumentNamePick(pick)
        return true
    }

    func cancelInstrumentNameDraft() {
        clearPendingInstrumentNameSelection()
    }

    private static func isValidInstrumentNameRegion(_ bounds: CGRect) -> Bool {
        !bounds.isNull && !bounds.isEmpty && bounds.width > 0 && bounds.height > 0
            && [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite)
            && bounds.minX >= 0 && bounds.minY >= 0 && bounds.maxX <= 1 && bounds.maxY <= 1
    }

    private func clearPendingInstrumentNameSelection(message: String? = nil) {
        instrumentNameOperation?.cancel()
        instrumentNameOperation = nil
        instrumentNameDraftContext = nil
        instrumentNameDraft = nil
        instrumentNamePick = nil
        instrumentNamePickMessage = message
        isRecognizingInstrumentName = false
    }

    private func publishInstrumentNamePick(_ pick: ScoreInstrumentNamePick) {
        // A repeat selection updates its existing label without leaving stacked
        // highlights. The same geometry-based identity applies to typed names.
        if let index = instrumentNameHighlights.firstIndex(where: { previous in
            guard previous.pageIndex == pick.pageIndex else { return false }
            let intersection = previous.bounds.intersection(pick.bounds)
            let smallerArea = min(previous.bounds.width * previous.bounds.height,
                                  pick.bounds.width * pick.bounds.height)
            return !intersection.isNull && smallerArea > 0
                && intersection.width * intersection.height >= smallerArea * 0.5
        }) {
            instrumentNameHighlights[index] = pick
        } else {
            instrumentNameHighlights.append(pick)
        }
        instrumentNamePick = pick
    }

    /// Keep on-score feedback consistent with an automatically unique list name.
    func updateInstrumentNameHighlight(id: UUID, name: String) {
        guard let index = instrumentNameHighlights.firstIndex(where: { $0.id == id }) else { return }
        let pick = instrumentNameHighlights[index]
        instrumentNameHighlights[index] = ScoreInstrumentNamePick(id: pick.id, name: name,
            suggestedStaffCount: pick.suggestedStaffCount, pageIndex: pick.pageIndex, bounds: pick.bounds)
    }

    func cancelInstrumentNamePicking() {
        isPickingInstrumentNames = false
        clearPendingInstrumentNameSelection()
        instrumentNameHighlights = []
    }

    /// Rectification, source import, and undo can replace the displayed page
    /// while the picker stays open. Never retain boxes from the old geometry.
    private func invalidateInstrumentNameHighlights() {
        guard isPickingInstrumentNames || !instrumentNameHighlights.isEmpty
                || instrumentNameOperation != nil || instrumentNameDraft != nil else { return }
        clearPendingInstrumentNameSelection(message: isPickingInstrumentNames
            ? "The displayed page changed. Select the instrument again." : nil)
        instrumentNameHighlights = []
    }

    /// Add every reviewed part atomically. Existing populated parts of the same
    /// name are rejected, so re-running Auto cannot silently duplicate their music.
    @discardableResult
    func addScoreParts(from review: ScoreDetectionReview, sourceHeader: SourceHeaderSelection? = nil) -> Int? {
        guard isScoreDetectionCurrent(review), review.plan.canApply, !review.plan.bands.isEmpty,
              review.excludedPageReasons.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              review.autoSkippedPageIndices.allSatisfy({ pageIndex in
                  review.excludedPageReasons[pageIndex] != nil && review.analyses.contains {
                      $0.pageIndex == pageIndex && ScoreDetectionReview.canAutomaticallySkip($0)
                  }
              }),
              Set(review.plan.pages.map(\.pageIndex)) == Set(review.analyses.map(\.pageIndex)).subtracting(review.excludedPageReasons.keys),
              review.plan.parts == review.profile.parts,
              Set(review.profile.parts.map { $0.name.lowercased() }).count == review.profile.parts.count else { return nil }
        if let sourceHeader {
            guard project.projectSettings.headerSelection == nil,
                  sourceHeader.pageIndex >= 0, sourceHeader.pageIndex < project.pageCount,
                  review.canUseHeader(on: sourceHeader.pageIndex),
                  [sourceHeader.topFraction, sourceHeader.bottomFraction, sourceHeader.leftFraction, sourceHeader.rightFraction]
                    .allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
                  sourceHeader.topFraction < sourceHeader.bottomFraction,
                  sourceHeader.leftFraction + sourceHeader.rightFraction < 1 else { return nil }
        }
        let now = Date()
        var parts: [PartModel] = []
        var partIDs: [String: UUID] = [:]
        for definition in review.profile.parts {
            let existing = project.parts.filter { $0.name.caseInsensitiveCompare(definition.name) == .orderedSame }
            guard existing.count <= 1 else { return nil }
            if let part = existing.first {
                guard !project.bands.contains(where: { $0.partID == part.id }) else { return nil }
                partIDs[definition.id] = part.id
            } else {
                let id = UUID()
                partIDs[definition.id] = id
                parts.append(PartModel(id: id, name: definition.name,
                    color: ColorData(nsColor: Self.defaultPartPalette[(project.parts.count + parts.count) % Self.defaultPartPalette.count]),
                    layoutSettings: defaultPartLayoutSettings(), createdAt: now))
            }
        }
        var bands: [BandModel] = []
        for planned in review.plan.bands {
            guard let partID = partIDs[planned.partID],
                  let analysis = review.analyses.first(where: { $0.pageIndex == planned.pageIndex }),
                  review.excludedPageReasons[planned.pageIndex] == nil,
                  [planned.topFraction, planned.bottomFraction, planned.leftFraction, planned.rightFraction].allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
                  planned.topFraction < planned.bottomFraction, planned.leftFraction + planned.rightFraction < 1 else { return nil }
            let generated = planned.generatedRest.map {
                BandGeneratedRest(barCount: $0.barCount, startBarNumber: $0.startBarNumber,
                                  sourceSystemIndex: planned.systemIndex)
            }
            if let generated {
                guard generated.isValid, planned.kind == "generated-rest", planned.candidateIDs.isEmpty else { return nil }
            } else if planned.kind == "generated-rest" { return nil }
            let startBarNumber = planned.startBarNumber ?? generated?.startBarNumber
            guard startBarNumber == nil || startBarNumber! > 0 else { return nil }
            let lines = analysis.staves.filter { planned.candidateIDs.contains($0.id) }.flatMap(\.staffLineFractions)
            let band = BandModel(id: UUID(), pageIndex: planned.pageIndex, partID: partID,
                topFraction: planned.topFraction, bottomFraction: planned.bottomFraction,
                leftFraction: planned.leftFraction, rightFraction: planned.rightFraction,
                excluded: false, createdAt: now, barNumberMode: startBarNumber == nil ? .hidden : .manual,
                barNumberValue: startBarNumber,
                editorialLabel: planned.editorialLabel, pageBreakBefore: planned.pageBreakBefore,
                sourceMarkings: planned.sourceMarkings.map { BandSourceMarking(topFraction: $0.topFraction,
                    bottomFraction: $0.bottomFraction, leftFraction: $0.leftFraction, rightFraction: $0.rightFraction,
                    isBelow: $0.isBelow) },
                generatedRest: generated, sourceSystemIndex: planned.systemIndex,
                staffCenterFraction: BandModel.staffCenter(for: lines))
            guard band.sourceMarkings.allSatisfy({ $0.isValid(in: band) }) else { return nil }
            bands.append(band)
        }
        commit(actionName: "Auto Extract Reviewed Parts") { project, _ in
            project.parts.append(contentsOf: parts)
            project.bands.append(contentsOf: bands)
            project.projectSettings.showPartNameInHeader = true
            project.projectSettings.instrumentationSetup = Self.instrumentationSetup(for: review.profile)
            if let sourceHeader {
                project.projectSettings.headerSelection = sourceHeader.normalized()
                project.projectSettings.headerDisplayMode = .sourceSelection
                project.projectSettings.showTitleBlock = true
            }
        }
        selectedPartID = review.profile.parts.first.flatMap { partIDs[$0.id] }
        selectedBandID = bands.first?.id
        currentPageIndex = bands.first?.pageIndex ?? 0
        canvasMode = .source
        return bands.count
    }

    func isStaffDetectionCurrent(_ review: StaffDetectionPage) -> Bool {
        review.pageIndex == currentPageIndex && review.sourcePDFData == sourcePDFData
            && review.rectification == currentPageRectification
    }

    /// Applies explicitly reviewed consecutive groups as one undoable edit.
    /// Returns nil for a stale/invalid review and skips existing overlapping bands.
    @discardableResult
    func addStaffBands(from review: StaffDetectionPage, groups: [[Int]], partID: UUID) -> Int? {
        guard isStaffDetectionCurrent(review), project.parts.contains(where: { $0.id == partID }) else { return nil }
        let candidates = review.result.candidates
        var usedIDs = Set<Int>()
        var additions: [BandModel] = []
        for group in groups {
            let ids = group.sorted()
            guard !ids.isEmpty, ids.allSatisfy({ candidates.indices.contains($0) && usedIDs.insert($0).inserted }),
                  zip(ids, ids.dropFirst()).allSatisfy({ $1 == $0 + 1 }) else { return nil }
            let selected = ids.map { candidates[$0] }
            guard let top = selected.map(\.topFraction).min(),
                  let bottom = selected.map(\.bottomFraction).max(),
                  top.isFinite, bottom.isFinite, top >= 0, bottom <= 1, bottom > top else { return nil }
            let overlapsExisting = project.bands.contains { band in
                guard band.partID == partID, band.pageIndex == review.pageIndex else { return false }
                return selected.contains { candidate in
                    let center = candidate.staffLineFractions.reduce(0, +) / 5
                    return center >= band.topFraction && center <= band.bottomFraction
                }
            }
            if overlapsExisting { continue }
            additions.append(BandModel(
                id: UUID(), pageIndex: review.pageIndex, partID: partID,
                topFraction: top, bottomFraction: bottom, leftFraction: 0, rightFraction: 0,
                excluded: false, createdAt: .now,
                staffCenterFraction: BandModel.staffCenter(for: selected.flatMap(\.staffLineFractions))
            ).normalized())
        }
        guard !additions.isEmpty else { return 0 }
        commit(actionName: "Add Detected Staff Bands") { project, _ in
            project.bands.append(contentsOf: additions)
        }
        selectedPartID = partID
        selectedBandID = additions.first?.id
        canvasMode = .source
        isEditingHeaderSelection = false
        isEditingPageRectification = false
        return additions.count
    }

    func selectPart(_ partID: UUID?) {
        if project.combinedParts.contains(where: { $0.id == partID }) {
            guard !isPickingInstrumentNames else { return }
            selectedBandID = nil
            canvasMode = .preview
        }
        if partID != nil {
            isEditingHeaderSelection = false
            isEditingPageRectification = false
        }
        selectedPartID = partID
        guard let partID else {
            selectedBandID = nil
            return
        }

        if let selectedBandID,
           let selectedBand = project.bands.first(where: { $0.id == selectedBandID }),
           selectedBand.partID != partID
        {
            self.selectedBandID = nil
        }
    }

    func selectBand(_ bandID: UUID?) {
        if bandID != nil {
            isEditingHeaderSelection = false
            isEditingPageRectification = false
        }
        selectedBandID = bandID
        guard let bandID,
              let band = project.bands.first(where: { $0.id == bandID })
        else { return }

        selectedPartID = band.partID
    }

    func revealBand(_ bandID: UUID) {
        guard let band = project.bands.first(where: { $0.id == bandID }) else { return }
        canvasMode = .source
        setCurrentPage(band.pageIndex)
        selectBand(bandID)
        revealBandRequest = UUID()
    }

    func nextPage() {
        guard currentPageIndex + 1 < project.pageCount else { return }
        currentPageIndex += 1
        selectedBandID = nil
        isEditingPageRectification = false
    }

    func previousPage() {
        guard currentPageIndex > 0 else { return }
        currentPageIndex -= 1
        selectedBandID = nil
        isEditingPageRectification = false
    }

    func setCurrentPage(_ pageIndex: Int) {
        currentPageIndex = max(0, min(pageIndex, max(0, project.pageCount - 1)))
        selectedBandID = nil
        isEditingPageRectification = false
    }

    func importSourcePDF(from url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let pdfDocument = PDFDocument(data: data) else {
            throw NSError(domain: "Partsmith", code: 1001, userInfo: [NSLocalizedDescriptionKey: "The selected file could not be opened as a PDF."])
        }

        commit(actionName: "Import PDF") { project, sourceData in
            sourceData = data
            project.sourceFilename = url.lastPathComponent
            project.pageCount = pdfDocument.pageCount
            project.projectSettings.headerSelection = nil
            project.bands.removeAll()
            project.pageRectifications.removeAll()
        }

        currentPageIndex = 0
        selectedBandID = nil
        canvasMode = .source
        isEditingHeaderSelection = false
        isEditingPageRectification = false
    }

    func createPart(name: String, color: NSColor) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let part = PartModel(
            id: UUID(),
            name: trimmedName.isEmpty ? "Part \(project.parts.count + 1)" : trimmedName,
            color: ColorData(nsColor: color),
            layoutSettings: defaultPartLayoutSettings(),
            createdAt: .now
        )

        commit(actionName: "Create Part") { project, _ in
            project.parts.append(part)
        }

        selectedPartID = part.id
        selectedBandID = nil
        isEditingHeaderSelection = false
        isEditingPageRectification = false
    }

    @discardableResult
    func saveCombinedPart(id: UUID? = nil, name: String, memberIDs: [UUID]) -> UUID? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = project.combinedParts.first { $0.id == id }
        guard !isPickingInstrumentNames, id == nil || existing != nil,
              !name.isEmpty, project.combinationIssue(memberIDs: memberIDs) == nil,
              !(project.parts + project.combinedParts.map(\.output)).contains(where: {
                  $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                      .caseInsensitiveCompare(name) == .orderedSame
              }) else { return nil }
        var output = existing?.output ?? PartModel(id: UUID(), name: name,
            color: ColorData(nsColor: .systemBlue), layoutSettings: defaultPartLayoutSettings(), createdAt: .now)
        output.name = name
        let combination = CombinedPart(output: output, memberIDs: memberIDs,
                                       showInstrumentNames: existing?.showInstrumentNames ?? false)
        if combination != existing {
            commit(actionName: existing == nil ? "Combine Parts" : "Edit Combined Part") { project, _ in
                if let index = project.combinedParts.firstIndex(where: { $0.id == id }) {
                    project.combinedParts[index] = combination
                } else {
                    project.combinedParts.append(combination)
                }
            }
        }
        selectPart(output.id)
        return output.id
    }

    func updateCombinedPartHeader(_ partID: UUID, enabled: Bool) {
        guard project.combinedParts.contains(where: { $0.id == partID }) else { return }
        updatePart(partID: partID, actionName: "Change Combined Part Header") { part in
            part.layoutSettings.showPartNameLabel = enabled
        }
    }

    func updateCombinedInstrumentNames(_ partID: UUID, enabled: Bool) {
        commit(actionName: "Change Instrument Labels") { project, _ in
            guard let index = project.combinedParts.firstIndex(where: { $0.id == partID }) else { return }
            project.combinedParts[index].showInstrumentNames = enabled
        }
    }

    func deletePart(_ partID: UUID) {
        let isCombined = project.combinedParts.contains { $0.id == partID }
        commit(actionName: isCombined ? "Delete Combined Part" : "Delete Part") { project, _ in
            if isCombined {
                project.combinedParts.removeAll { $0.id == partID }
                return
            }
            for index in project.combinedParts.indices {
                project.combinedParts[index].memberIDs.removeAll { $0 == partID }
            }
            project.combinedParts.removeAll { $0.memberIDs.count < 2 }
            project.parts.removeAll { $0.id == partID }
            project.bands.removeAll { $0.partID == partID }
        }

        if selectedPartID == partID {
            selectedPartID = project.parts.first?.id
        }
        selectedBandID = nil
    }

    func updatePartName(_ partID: UUID, name: String) {
        updatePart(partID: partID, actionName: "Rename Part") { part in
            part.name = name.isEmpty ? part.name : name
        }
    }

    func updatePartColor(_ partID: UUID, color: NSColor) {
        updatePart(partID: partID, actionName: "Change Part Color") { part in
            part.color = ColorData(nsColor: color)
        }
    }

    func updateProjectShowTitleBlock(_ showTitleBlock: Bool) {
        commit(actionName: "Toggle Title Block") { project, _ in
            project.projectSettings.showTitleBlock = showTitleBlock
        }
    }

    func updatePartScale(_ partID: UUID, scale: Double) {
        guard scale.isFinite, let part = part(withID: partID) else { return }
        let value = max(0.6, min(scale, 1.4))
        if part.layoutSettings.usesSharedLayout == true {
            commit(actionName: "Change Score Scale") { project, _ in
                project.projectSettings.defaultScale = value
            }
            return
        }
        updatePart(partID: partID, actionName: "Change Scale") { part in
            part.layoutSettings.scale = value
        }
    }

    func updatePartGap(_ partID: UUID, gap: Double) {
        guard gap.isFinite, let part = part(withID: partID) else { return }
        let value = max(PartLayoutSettings.systemGapRange.lowerBound,
            min(gap, PartLayoutSettings.systemGapRange.upperBound))
        if part.layoutSettings.usesSharedLayout == true {
            commit(actionName: "Change Score System Gap") { project, _ in
                project.projectSettings.interSystemGap = value
            }
            return
        }
        updatePart(partID: partID, actionName: "Change System Gap") { part in
            part.layoutSettings.interSystemGap = value
        }
    }

    func updatePartSideMargins(_ partID: UUID, points: Double?) {
        guard points == nil || (points!.isFinite && (0...144).contains(points!)) else { return }
        guard let part = part(withID: partID) else { return }
        if part.layoutSettings.usesSharedLayout == true {
            guard let points else { return }
            commit(actionName: "Change Score Side Margins") { project, _ in
                project.projectSettings.margins.leading = points
                project.projectSettings.margins.trailing = points
            }
            return
        }
        updatePart(partID: partID, actionName: "Change Side Margins") { part in
            part.layoutSettings.sideMarginPoints = points
            part.layoutSettings.sideMarginOverride = nil
        }
    }

    func setPartLayoutOverride(_ partID: UUID, enabled: Bool) {
        guard let part = part(withID: partID),
              (part.layoutSettings.usesSharedLayout != true) != enabled else { return }
        let effective = part.layoutSettings.resolved(in: project.projectSettings)
        let margins = effective.outputMargins(in: project.projectSettings)
        updatePart(partID: partID, actionName: enabled ? "Customize Part Layout" : "Use Score Layout") { part in
            part.layoutSettings.scale = effective.scale
            part.layoutSettings.interSystemGap = effective.interSystemGap
            part.layoutSettings.usesSharedLayout = !enabled
            part.layoutSettings.sideMarginPoints = nil
            part.layoutSettings.sideMarginOverride = enabled
                ? PartSideMargins(leading: margins.leading, trailing: margins.trailing) : nil
        }
    }

    func applyPartLayoutToAllParts(_ partID: UUID) {
        guard let part = part(withID: partID) else { return }
        let effective = part.layoutSettings.resolved(in: project.projectSettings)
        let margins = effective.outputMargins(in: project.projectSettings)
        commit(actionName: "Use Layout for All Parts") { project, _ in
            project.projectSettings.defaultScale = effective.scale
            project.projectSettings.interSystemGap = effective.interSystemGap
            project.projectSettings.margins.leading = margins.leading
            project.projectSettings.margins.trailing = margins.trailing
            func link(_ settings: inout PartLayoutSettings) {
                settings.usesSharedLayout = true
                settings.sideMarginPoints = nil
                settings.sideMarginOverride = nil
            }
            for index in project.parts.indices { link(&project.parts[index].layoutSettings) }
            for index in project.combinedParts.indices { link(&project.combinedParts[index].output.layoutSettings) }
        }
    }

    func updatePartBalancedPages(_ partID: UUID, enabled: Bool) {
        updatePart(partID: partID, actionName: "Balance Part Pages") { part in
            part.layoutSettings.balancePages = enabled
        }
    }

    func updatePartConsistentScale(_ partID: UUID, enabled: Bool) {
        updatePart(partID: partID, actionName: "Change Part Scaling") { part in
            part.layoutSettings.useConsistentScale = enabled
        }
    }

    func updatePartTitleText(_ partID: UUID, titleText: String) {
        updatePart(partID: partID, actionName: "Edit Title") { part in
            part.layoutSettings.titleText = titleText
        }
    }

    func updatePartComposerText(_ partID: UUID, composerText: String) {
        updatePart(partID: partID, actionName: "Edit Composer") { part in
            part.layoutSettings.composerText = composerText
        }
    }

    func updateProjectTitleText(_ titleText: String) {
        commit(actionName: "Edit Project Title") { project, _ in
            project.projectSettings.defaultTitleText = titleText
        }
    }

    func updateProjectComposerText(_ composerText: String) {
        commit(actionName: "Edit Project Subtitle") { project, _ in
            project.projectSettings.defaultComposerText = composerText
        }
    }

    func updateProjectShowPartNameInHeader(_ showPartNameInHeader: Bool) {
        commit(actionName: "Toggle Part Name Header") { project, _ in
            project.projectSettings.showPartNameInHeader = showPartNameInHeader
        }
    }

    func updateProjectHeaderDisplayMode(_ mode: HeaderDisplayMode) {
        commit(actionName: "Change Header Mode") { project, _ in
            project.projectSettings.headerDisplayMode = mode
        }

        if mode == .sourceSelection {
            canvasMode = .source
        } else {
            isEditingHeaderSelection = false
        }
    }

    func setHeaderSelectionEditing(_ isEditing: Bool) {
        isEditingHeaderSelection = isEditing
        if isEditing {
            canvasMode = .source
            selectedBandID = nil
            isEditingPageRectification = false
            if let headerSelection = project.projectSettings.headerSelection {
                currentPageIndex = max(0, min(headerSelection.pageIndex, max(0, project.pageCount - 1)))
            }
        }
    }

    func setPageRectificationEditing(_ isEditing: Bool) {
        guard isAutoEstimatingPageRectifications == false else { return }
        isEditingPageRectification = isEditing
        if isEditing {
            canvasMode = .source
            selectedBandID = nil
            isEditingHeaderSelection = false
        }
    }

    func updateHeaderSelection(
        pageIndex: Int,
        topFraction: Double,
        bottomFraction: Double,
        leftFraction: Double,
        rightFraction: Double
    ) {
        let selection = SourceHeaderSelection(
            pageIndex: pageIndex,
            topFraction: topFraction,
            bottomFraction: bottomFraction,
            leftFraction: leftFraction,
            rightFraction: rightFraction
        ).normalized()

        commit(actionName: "Select Source Header") { project, _ in
            project.projectSettings.headerDisplayMode = .sourceSelection
            project.projectSettings.headerSelection = selection
        }
    }

    func clearHeaderSelection() {
        commit(actionName: "Clear Source Header") { project, _ in
            project.projectSettings.headerSelection = nil
        }

        isEditingHeaderSelection = false
    }

    func updatePageRectification(_ rectification: PageRectification) {
        let rectification = rectification.normalized()
        commit(actionName: "Rectify Page") { project, _ in
            project.pageRectifications.removeAll { $0.pageIndex == rectification.pageIndex }
            project.pageRectifications.append(rectification)
        }
    }

    func clearCurrentPageRectification() {
        guard isAutoEstimatingPageRectifications == false else { return }
        let pageIndex = currentPageIndex
        commit(actionName: "Clear Page Rectification") { project, _ in
            project.pageRectifications.removeAll { $0.pageIndex == pageIndex }
        }
        isEditingPageRectification = false
    }

    func autoEstimateCurrentPageRectification() {
        guard isAutoEstimatingPageRectifications == false else { return }
        guard let estimate = estimatedRectification(for: currentPageIndex) else { return }

        updatePageRectification(estimate)
        isEditingPageRectification = false
    }

    /// Returns an ownership token so a temporary workflow can cancel its own run
    /// without interrupting an estimate started elsewhere in the document.
    @discardableResult
    func autoEstimateAllPageRectifications(
        onlyUnrectified: Bool = false,
        pageIndices: Set<Int>? = nil,
        completion: ((RectificationAutoResult) -> Void)? = nil
    ) -> UUID? {
        guard isAutoEstimatingPageRectifications == false, let sourcePDFData else {
            completion?(.unavailable)
            return nil
        }
        let sourcePageCount = pdfDocument?.pageCount ?? 0
        let selectedPages = pageIndices?.sorted() ?? Array(0..<sourcePageCount)
        guard !selectedPages.isEmpty, selectedPages.allSatisfy({ (0..<sourcePageCount).contains($0) }) else {
            completion?(.unavailable)
            return nil
        }
        let totalPageCount = selectedPages.count

        let runID = UUID()
        let startingRectifications = project.pageRectifications
        let excludedPageIndices = onlyUnrectified ? Set(startingRectifications.map(\.pageIndex)) : []
        let operation = BlockOperation()
        rectificationAutoRunID = runID
        rectificationAutoOperation = operation
        rectificationAutoCompletion = completion
        rectificationAutoProgress = RectificationAutoProgress(
            completedPageCount: 0,
            totalPageCount: totalPageCount,
            estimatedPageCount: 0
        )
        isEditingPageRectification = false
        Self.rectificationLogger.notice("Auto All started for \(totalPageCount, privacy: .public) pages")

        operation.addExecutionBlock { [weak self, weak operation, sourcePDFData] in
            guard let operation, !operation.isCancelled else { return }
            guard let backgroundDocument = PDFDocument(data: sourcePDFData) else {
                Self.rectificationLogger.error("Auto All failed to open background PDF document")
                DispatchQueue.main.async { [weak self] in
                    self?.finishAutoEstimateAllPageRectifications(
                        [],
                        sourcePDFData: sourcePDFData,
                        startingRectifications: startingRectifications,
                        runID: runID,
                        preserveExistingCrops: onlyUnrectified,
                        failed: true
                    )
                }
                return
            }

            var estimatedRectifications: [PageRectification] = []
            estimatedRectifications.reserveCapacity(selectedPages.count)

            for (selectedOffset, pageIndex) in selectedPages.enumerated() {
                guard !operation.isCancelled else { return }
                if !excludedPageIndices.contains(pageIndex) {
                    let estimate = autoreleasepool {
                        Self.estimatedRectification(for: pageIndex, in: backgroundDocument)
                    }
                    if let estimate { estimatedRectifications.append(estimate) }
                }
                guard !operation.isCancelled else { return }

                let progress = RectificationAutoProgress(
                    completedPageCount: selectedOffset + 1,
                    totalPageCount: totalPageCount,
                    estimatedPageCount: estimatedRectifications.count
                )
                if progress.completedPageCount == totalPageCount || progress.completedPageCount.isMultiple(of: 8) {
                    Self.rectificationLogger.debug(
                        "Auto All progress \(progress.completedPageCount, privacy: .public)/\(progress.totalPageCount, privacy: .public), estimates \(progress.estimatedPageCount, privacy: .public)"
                    )
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.rectificationAutoRunID == runID else { return }
                    self.rectificationAutoProgress = progress
                }
            }

            DispatchQueue.main.async { [weak self] in
                self?.finishAutoEstimateAllPageRectifications(
                    estimatedRectifications,
                    sourcePDFData: sourcePDFData,
                    startingRectifications: startingRectifications,
                    runID: runID,
                    preserveExistingCrops: onlyUnrectified
                )
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { operation.start() }
        return runID
    }

    @discardableResult
    func cancelAutoEstimateAllPageRectifications(runID: UUID? = nil) -> Bool {
        guard let activeRunID = rectificationAutoRunID,
              runID == nil || runID == activeRunID else { return false }
        rectificationAutoOperation?.cancel()
        let completion = rectificationAutoCompletion
        rectificationAutoRunID = nil
        rectificationAutoOperation = nil
        rectificationAutoCompletion = nil
        rectificationAutoProgress = nil
        completion?(.cancelled)
        return true
    }

    func createBand(on pageIndex: Int, centerFraction: Double, partID: UUID) {
        guard project.parts.contains(where: { $0.id == partID }) else { return }
        let halfHeight = preferredHalfHeight()
        let band = BandModel(
            id: UUID(),
            pageIndex: pageIndex,
            partID: partID,
            topFraction: max(0, centerFraction - halfHeight),
            bottomFraction: min(1, centerFraction + halfHeight),
            leftFraction: 0,
            rightFraction: 0,
            excluded: false,
            createdAt: .now
        ).normalized()

        commit(actionName: "Create Band") { project, _ in
            project.bands.append(band)
        }

        bandTemplateHalfHeight = halfHeight
        selectedBandID = band.id
        selectedPartID = partID
        refreshBarNumber(for: band.id)
    }

    func updateBand(_ bandID: UUID, topFraction: Double, bottomFraction: Double) {
        guard topFraction.isFinite, bottomFraction.isFinite,
              let band = band(withID: bandID), band.generatedRest == nil else { return }
        commit(actionName: "Resize Band") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].topFraction = topFraction
            project.bands[index].bottomFraction = bottomFraction
            var resized = project.bands[index].normalized()
            // Whiteouts are absolute source-page selections. Keep their source
            // positions while intersecting with the resized crop, in the same
            // undo transaction as the edge edit.
            resized.exclusions = resized.exclusions.compactMap { exclusion in
                guard [exclusion.topFraction, exclusion.bottomFraction,
                       exclusion.leftFraction, exclusion.rightFraction].allSatisfy(\.isFinite) else { return nil }
                var clipped = exclusion
                clipped.topFraction = max(exclusion.topFraction, resized.topFraction)
                clipped.bottomFraction = min(exclusion.bottomFraction, resized.bottomFraction)
                clipped.leftFraction = max(exclusion.leftFraction, resized.leftFraction)
                clipped.rightFraction = max(exclusion.rightFraction, resized.rightFraction)
                return clipped.isValid(in: resized) ? clipped : nil
            }
            project.bands[index] = resized
        }

        if let updatedBand = project.bands.first(where: { $0.id == bandID }) {
            bandTemplateHalfHeight = Self.bandHalfHeight(for: updatedBand)
            if updatedBand.barNumberMode == .automatic {
                refreshBarNumber(for: bandID)
            }
        }
    }

    /// Adds source context without moving any crop edge inward or changing whiteout areas.
    @discardableResult
    func expandBandCrop(_ bandID: UUID, by points: Double) -> Bool {
        guard points.isFinite, points > 0,
              let band = project.bands.first(where: { $0.id == bandID }), band.pageIndex >= 0,
              band.generatedRest == nil,
              let bounds = pdfDocument?.page(at: band.pageIndex)?.bounds(for: .mediaBox),
              bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
              [band.topFraction, band.bottomFraction, band.leftFraction, band.rightFraction]
                .allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
              band.topFraction < band.bottomFraction, band.leftFraction + band.rightFraction < 1
        else { return false }

        var expanded = band
        expanded.topFraction = max(0, band.topFraction - points / bounds.height)
        expanded.bottomFraction = min(1, band.bottomFraction + points / bounds.height)
        expanded.leftFraction = max(0, band.leftFraction - points / bounds.width)
        expanded.rightFraction = max(0, band.rightFraction - points / bounds.width)
        guard expanded != band else { return false }

        commit(actionName: "Expand Band Crop") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index] = expanded
        }
        bandTemplateHalfHeight = Self.bandHalfHeight(for: expanded)
        return true
    }

    func updateBandExclusions(_ bandID: UUID, exclusions: [BandExclusion]) {
        guard let band = band(withID: bandID), band.generatedRest == nil else { return }
        commit(actionName: "Edit Band Exclusions") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].exclusions = exclusions
        }
    }

    /// The source crop and its markings remain stored verbatim. A replacement
    /// is an explicit output choice, restored together with its count by Undo.
    @discardableResult
    func updateBandRestReplacement(_ bandID: UUID, barCount: Int?, joinWithPrevious: Bool = true) -> Bool {
        if let barCount, !(2...999).contains(barCount) { return false }
        guard let band = project.bands.first(where: { $0.id == bandID }), band.generatedRest == nil else { return false }
        let replacement = barCount.map {
            BandRestReplacement(barCount: $0, joinWithPrevious: joinWithPrevious,
                                sourceContext: band.restReplacement?.sourceContext)
        }
        guard replacement != band.restReplacement else { return true }
        commit(actionName: replacement == nil ? "Restore Source Music" : "Replace With Multi-Bar Rest") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].restReplacement = replacement
        }
        return true
    }

    /// A silent omitted part has no source strip to restore. Its confirmed
    /// duration remains a distinct, undoable choice tied to the source system.
    @discardableResult
    func updateBandGeneratedRestCount(_ bandID: UUID, barCount: Int) -> Bool {
        updateBandGeneratedRest(bandID, barCount: barCount,
            joinWithPrevious: band(withID: bandID)?.generatedRest?.joinsWithPrevious ?? true)
    }

    @discardableResult
    func updateBandGeneratedRest(_ bandID: UUID, barCount: Int, joinWithPrevious: Bool) -> Bool {
        guard let band = band(withID: bandID), var generated = band.generatedRest else { return false }
        generated.barCount = barCount
        generated.joinWithPrevious = joinWithPrevious
        guard generated.isValid else { return false }
        guard generated != band.generatedRest else { return true }
        commit(actionName: "Change Inserted Rest") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].generatedRest = generated
        }
        return true
    }

    /// Recognizes complete rest-only strips using an independent PDF document.
    /// Nil scope means every part; an explicit band set intersects that scope.
    /// Existing rest choices are preserved, and every new choice is one undo.
    @discardableResult
    func autoDetectRestReplacements(
        partID: UUID? = nil,
        bandIDs: Set<UUID>? = nil,
        recognizer: RestAutoBandRecognizer? = nil,
        completion: ((RestAutoResult) -> Void)? = nil
    ) -> UUID? {
        cancelAutoDetectRestReplacements()
        guard let sourcePDFData, let pdfDocument, pdfDocument.pageCount > 0,
              partID == nil || project.parts.contains(where: { $0.id == partID }) else {
            restAutoStatus = "Open a score and extract its parts before finding rests."
            completion?(.unavailable)
            return nil
        }
        let partIDs = Set(project.parts.map(\.id))
        let startingBands = project.bands.filter {
            !$0.excluded && $0.restReplacement == nil && $0.generatedRest == nil && partIDs.contains($0.partID)
                && (partID == nil || $0.partID == partID)
                && (bandIDs == nil || bandIDs!.contains($0.id))
        }
        guard !startingBands.isEmpty else {
            restAutoStatus = "No original music strips to check. Existing rest choices were kept."
            completion?(.completed(replacedBands: 0, totalBars: 0, examinedBands: 0))
            return nil
        }
        let pageIndices = Set(startingBands.map(\.pageIndex))
        let startingRectifications = project.pageRectifications.filter { pageIndices.contains($0.pageIndex) }
        let recognize = recognizer ?? { image, band, staves, isCancelled in
            ScoreRestDetector.detect(in: image, band: band, staffDetection: staves, isCancelled: isCancelled)
        }
        let runID = UUID()
        let operation = BlockOperation()
        restAutoRunID = runID
        restAutoOperation = operation
        restAutoCompletion = completion
        restAutoStatus = nil
        restAutoProgress = RestAutoProgress(completedBands: 0, totalBands: startingBands.count, recognizedBands: 0)

        operation.addExecutionBlock { [weak self, weak operation, sourcePDFData] in
            guard let operation, !operation.isCancelled else { return }
            guard let pdf = PDFDocument(data: sourcePDFData) else {
                DispatchQueue.main.async { [weak self] in
                    self?.finishAutoDetectRestReplacements([:], startingBands: startingBands,
                        sourcePDFData: sourcePDFData, startingRectifications: startingRectifications,
                        unreadablePages: pageIndices.count, runID: runID, failed: true)
                }
                return
            }
            let bandsByPage = Dictionary(grouping: startingBands, by: \.pageIndex)
            var replacements: [UUID: BandRestReplacement] = [:]
            var completedBands = 0
            var unreadablePages = 0
            for pageIndex in pageIndices.sorted() {
                guard !operation.isCancelled else { return }
                let pageBands = bandsByPage[pageIndex] ?? []
                autoreleasepool {
                    let image: CGImage?
                    let page = pageIndex >= 0 ? pdf.page(at: pageIndex) : nil
                    if let page,
                       let correction = startingRectifications.first(where: { $0.pageIndex == pageIndex }) {
                        // Each page owns a temporary cache so a long scanned score
                        // never retains all its full-size corrected rasters.
                        let bounds = page.bounds(for: .mediaBox)
                        let scale = min(1800 / bounds.width, 2600 / bounds.height)
                        image = scale.isFinite && scale > 0
                            ? SourcePageRenderCache(pdfDocument: pdf, rasterScale: scale)
                                .rectifiedDisplayImage(for: pageIndex, rectification: correction)
                            : nil
                    } else {
                        image = page.flatMap { NativeScorePageAnalyzer.render($0) }
                    }
                    guard let image else {
                        unreadablePages += 1
                        completedBands += pageBands.count
                        return
                    }
                    let staves = StaffBandDetector.detect(in: image, isCancelled: { operation.isCancelled })
                    for band in pageBands {
                        guard !operation.isCancelled else { return }
                        let crop = CGRect(x: band.leftFraction, y: band.topFraction,
                            width: 1 - band.leftFraction - band.rightFraction,
                            height: band.bottomFraction - band.topFraction)
                        // Opening directions can extend past the clef/meter
                        // fragment. Keep copies that end before the first rest
                        // glyph; later directions retain their original strip.
                        if let found = recognize(image, crop, staves, { operation.isCancelled }),
                           band.sourceMarkings.allSatisfy({ $0.isValid(in: band)
                               && 1 - $0.rightFraction <= (found.restBounds.map(\.minX).min()
                                   ?? found.prefixBounds.maxX) + 1e-9 }),
                           let replacement = Self.restReplacement(from: found, in: band) {
                            replacements[band.id] = replacement
                        }
                        completedBands += 1
                    }
                }
                guard !operation.isCancelled else { return }
                let progress = RestAutoProgress(completedBands: completedBands, totalBands: startingBands.count,
                                                recognizedBands: replacements.count)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.restAutoRunID == runID else { return }
                    self.restAutoProgress = progress
                }
            }
            guard !operation.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                self?.finishAutoDetectRestReplacements(replacements, startingBands: startingBands,
                    sourcePDFData: sourcePDFData, startingRectifications: startingRectifications,
                    unreadablePages: unreadablePages, runID: runID)
            }
        }
        restDetectionQueue.addOperation(operation)
        return runID
    }

    @discardableResult
    func cancelAutoDetectRestReplacements(runID: UUID? = nil) -> Bool {
        guard let activeRunID = restAutoRunID, runID == nil || runID == activeRunID else { return false }
        restAutoOperation?.cancel()
        let completion = restAutoCompletion
        restAutoRunID = nil
        restAutoOperation = nil
        restAutoCompletion = nil
        restAutoProgress = nil
        restAutoStatus = "Rest compression cancelled. Original music was kept."
        completion?(.cancelled)
        return true
    }

    private static func restReplacement(from detection: ScoreRestDetector.Detection,
                                        in band: BandModel) -> BandRestReplacement? {
        func snapped(_ value: Double, to edge: Double) -> Double {
            abs(value - edge) < 1e-9 ? edge : value
        }
        func marking(_ rect: CGRect) -> BandSourceMarking {
            // CGRect's origin + extent can move an exact crop boundary by one
            // floating-point step. Snap only that numerical noise, never a
            // genuinely out-of-crop fragment returned by a recognizer.
            BandSourceMarking(topFraction: snapped(rect.minY, to: band.topFraction),
                bottomFraction: snapped(rect.maxY, to: band.bottomFraction),
                leftFraction: snapped(rect.minX, to: band.leftFraction),
                rightFraction: snapped(1 - rect.maxX, to: band.rightFraction))
        }
        let context = BandRestSourceContext(prefix: marking(detection.prefixBounds),
            suffix: detection.suffixBounds.map(marking), staffLineFractions: detection.staffLineFractions,
            skewDegrees: detection.skewDegrees, staffLeftFraction: detection.staffLeftFraction,
            staffRightFraction: detection.staffRightFraction,
            staffLineGroups: detection.staffLineGroups,
            canExtendThroughFollowingRests: detection.canExtendThroughFollowingRests)
        let replacement = BandRestReplacement(barCount: detection.barCount, sourceContext: context)
        return replacement.isValid && context.isValid(in: band) ? replacement : nil
    }

    private func finishAutoDetectRestReplacements(
        _ proposals: [UUID: BandRestReplacement],
        startingBands: [BandModel],
        sourcePDFData: Data,
        startingRectifications: [PageRectification],
        unreadablePages: Int,
        runID: UUID,
        failed: Bool = false
    ) {
        guard restAutoRunID == runID else { return }
        let completion = restAutoCompletion
        restAutoRunID = nil
        restAutoOperation = nil
        restAutoCompletion = nil
        restAutoProgress = nil
        let pageIndices = Set(startingBands.map(\.pageIndex))
        let currentBands = Dictionary(project.bands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentPartIDs = Set(project.parts.map(\.id))
        guard self.sourcePDFData == sourcePDFData,
              project.pageRectifications.filter({ pageIndices.contains($0.pageIndex) }) == startingRectifications,
              startingBands.allSatisfy({ previous in
                  guard let current = currentBands[previous.id], currentPartIDs.contains(current.partID) else { return false }
                  return previous.pageIndex == current.pageIndex && previous.partID == current.partID
                      && previous.topFraction == current.topFraction && previous.bottomFraction == current.bottomFraction
                      && previous.leftFraction == current.leftFraction && previous.rightFraction == current.rightFraction
                      && previous.excluded == current.excluded && previous.exclusions == current.exclusions
                      && previous.sourceMarkings == current.sourceMarkings
              }) else {
            restAutoStatus = "The source or crops changed. Run Find Rests again to check the current music."
            completion?(.sourceChanged)
            return
        }
        guard !failed else {
            restAutoStatus = "The source score could not be read. Original music was kept."
            completion?(.unavailable)
            return
        }
        // A manual choice made during recognition takes precedence over its
        // background proposal, even when the source geometry is unchanged.
        let replacements = proposals.filter {
            currentBands[$0.key]?.restReplacement == nil && currentBands[$0.key]?.generatedRest == nil
        }
        let totalBars = replacements.values.reduce(0) { $0 + $1.barCount }
        if !replacements.isEmpty {
            commit(actionName: "Automatically Compress Rests") { project, _ in
                for index in project.bands.indices {
                    if let replacement = replacements[project.bands[index].id] {
                        project.bands[index].restReplacement = replacement
                    }
                }
            }
        }
        let unchanged = startingBands.count - replacements.count
        if replacements.isEmpty {
            restAutoStatus = "No complete rest runs were confidently recognized. Original music was kept."
        } else {
            let strips = replacements.count == 1 ? "strip" : "strips"
            restAutoStatus = "Compressed \(replacements.count) rest \(strips) (\(totalBars) bars)."
            if unchanged > 0 {
                restAutoStatus! += " \(unchanged) \(unchanged == 1 ? "strip was" : "strips were") left unchanged."
            }
        }
        if unreadablePages > 0 {
            restAutoStatus! += " \(unreadablePages) source \(unreadablePages == 1 ? "page could" : "pages could") not be read."
        }
        completion?(.completed(replacedBands: replacements.count, totalBars: totalBars, examinedBands: startingBands.count))
    }

    func updateBandEditorialLabel(_ bandID: UUID, label: String) {
        guard project.bands.contains(where: { $0.id == bandID }) else { return }
        commit(actionName: "Edit Band Label") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].editorialLabel = label
        }
    }

    func updateBandSourceMarkings(_ bandID: UUID, markings: [BandSourceMarking]) {
        guard project.bands.contains(where: { $0.id == bandID }) else { return }
        commit(actionName: "Edit Shared Score Markings") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].sourceMarkings = markings
        }
    }

    func updateBandPageBreakBefore(_ bandID: UUID, pageBreakBefore: Bool) {
        guard project.bands.contains(where: { $0.id == bandID }) else { return }
        commit(actionName: "Change Band Page Break") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].pageBreakBefore = pageBreakBefore
        }
    }

    func copyCurrentPageBandsToNextPage() {
        copyBands(
            from: currentPageIndex,
            to: [currentPageIndex + 1],
            scope: .allParts,
            actionName: "Copy Bands To Next Page",
            advanceToFirstDestination: true
        )
    }

    func copySelectedPartBandsToNextPage() {
        guard let selectedPartID else { return }
        copyBands(
            from: currentPageIndex,
            to: [currentPageIndex + 1],
            scope: .selectedPart(selectedPartID),
            actionName: "Copy Selected Part To Next Page",
            advanceToFirstDestination: true
        )
    }

    func copyCurrentPageBandsToRemainingPages() {
        copyBands(
            from: currentPageIndex,
            to: remainingPageIndices(after: currentPageIndex),
            scope: .allParts,
            actionName: "Copy Bands To Remaining Pages",
            advanceToFirstDestination: false
        )
    }

    func copySelectedPartBandsToRemainingPages() {
        guard let selectedPartID else { return }
        copyBands(
            from: currentPageIndex,
            to: remainingPageIndices(after: currentPageIndex),
            scope: .selectedPart(selectedPartID),
            actionName: "Copy Selected Part To Remaining Pages",
            advanceToFirstDestination: false
        )
    }

    func nudgeBandTop(_ bandID: UUID, delta: Double) {
        guard let band = project.bands.first(where: { $0.id == bandID }) else { return }
        updateBand(bandID, topFraction: band.topFraction + delta, bottomFraction: band.bottomFraction)
    }

    func nudgeBandBottom(_ bandID: UUID, delta: Double) {
        guard let band = project.bands.first(where: { $0.id == bandID }) else { return }
        updateBand(bandID, topFraction: band.topFraction, bottomFraction: band.bottomFraction + delta)
    }

    func toggleBandExclusion(_ bandID: UUID, excluded: Bool) {
        commit(actionName: excluded ? "Exclude Band" : "Include Band") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].excluded = excluded
        }
    }

    func deleteBand(_ bandID: UUID) {
        commit(actionName: "Delete Band") { project, _ in
            project.bands.removeAll { $0.id == bandID }
        }
        if selectedBandID == bandID {
            selectedBandID = nil
        }
    }

    func updateBandBarNumberMode(_ bandID: UUID, mode: BarNumberMode) {
        guard let band = band(withID: bandID) else { return }
        if mode == .automatic, band.generatedRest != nil { return }
        let inherited = mode == .manual ? manualBarNumberInSystem(of: band) : nil
        commit(actionName: "Change Bar Number Mode") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            project.bands[index].barNumberMode = mode

            switch mode {
            case .automatic:
                project.bands[index].barNumberValue = nil
                project.bands[index].barNumberConfidence = nil
                project.bands[index].barNumberDetectionMethod = nil
            case .manual:
                // Restore this band's own manual edit when it was hidden.
                // A confirmed peer takes precedence over an OCR suggestion.
                let own = band.barNumberMode != .automatic && band.barNumberDetectionMethod == nil
                    ? band.barNumberValue : nil
                Self.setManualNumber(own ?? inherited ?? band.barNumberValue ?? 1, on: &project.bands[index])
            case .hidden:
                break
            }
        }

        if mode == .automatic {
            refreshBarNumber(for: bandID)
        } else if mode == .manual {
            lastManualBarBandID = bandID
        }
    }

    private static func setManualNumber(_ value: Int?, on band: inout BandModel) {
        band.barNumberMode = .manual
        band.barNumberValue = value
        band.barNumberConfidence = nil
        band.barNumberDetectionMethod = nil
        band.generatedRest?.startBarNumber = value
    }

    private func manualBarNumberInSystem(of band: BandModel) -> Int? {
        let peers = scoreSystemBands(containing: band).filter {
            $0.id != band.id && !$0.excluded && $0.barNumberMode == .manual && $0.barNumberValue != nil
        }
        if let last = peers.first(where: { $0.id == lastManualBarBandID }) { return last.barNumberValue }
        let values = Set(peers.compactMap(\.barNumberValue))
        return values.count == 1 ? values.first : nil
    }

    /// Bulk edits require the page-local system identity from Auto Extract.
    /// For hand-drawn crops the geometry alone is too weak for a bulk edit.
    func applyBarNumberToSystem(_ bandID: UUID) {
        guard let band = band(withID: bandID), !band.excluded, band.barNumberMode == .manual,
              let value = band.displayedBarNumber, band.scoreSystemIndex != nil else { return }
        setSystemBarNumber(bandID, value: value)
    }

    /// Review edits only cross instruments with an explicit page-local system ID.
    /// A manually drawn crop is always a separate row.
    func setSystemBarNumber(_ bandID: UUID, value: Int?, partID: UUID? = nil) {
        guard let band = band(withID: bandID), !band.excluded,
              partID == nil || partID == band.partID, value.map({ $0 > 0 }) ?? true else { return }
        let indices = project.bands.indices.filter { index in
            let other = project.bands[index]
            return !other.excluded && (partID == nil || other.partID == partID)
                && other.barNumberGroup == band.barNumberGroup
                && (other.barNumberMode != .manual || other.barNumberValue != value)
        }
        guard !indices.isEmpty else { return }
        commit(actionName: partID == nil ? "Apply Bar Number to Whole System" : "Edit Bar Number") { project, _ in
            for index in indices { Self.setManualNumber(value, on: &project.bands[index]) }
        }
        lastManualBarBandID = bandID
    }

    func setAllBarNumbersManual(partID: UUID? = nil) {
        let included = project.bands.filter { !$0.excluded }
        let groups = Dictionary(grouping: included, by: \.barNumberGroup)
        // Take a snapshot before changing modes. Newly converted OCR values
        // must not become manual evidence for other staves during this pass.
        let confirmed = groups.compactMapValues { bands -> Int? in
            let numbers = Set(bands.filter { $0.barNumberMode == .manual }.compactMap(\.barNumberValue))
            return numbers.count == 1 ? numbers.first : nil
        }
        guard included.contains(where: { (partID == nil || $0.partID == partID) && $0.barNumberMode != .manual })
        else { return }
        commit(actionName: "Set All Bar Numbers to Manual") { project, _ in
            for index in project.bands.indices {
                let band = project.bands[index]
                guard !band.excluded, partID == nil || band.partID == partID,
                      band.barNumberMode != .manual else { continue }
                let saved = band.barNumberMode == .hidden && band.barNumberDetectionMethod == nil
                    ? band.barNumberValue : nil
                let number = saved ?? confirmed[band.barNumberGroup] ?? band.displayedBarNumber
                Self.setManualNumber(number, on: &project.bands[index])
            }
        }
    }

    func updateBandBarNumberValue(_ bandID: UUID, value: Int?) {
        let clampedValue = value.map { max(1, min($0, 999)) }
        commit(actionName: "Edit Bar Number") { project, _ in
            guard let index = project.bands.firstIndex(where: { $0.id == bandID }) else { return }
            Self.setManualNumber(clampedValue, on: &project.bands[index])
        }
        lastManualBarBandID = bandID
    }

    func refreshBarNumber(for bandID: UUID) {
        guard let band = band(withID: bandID) else { return }
        guard band.barNumberMode == .automatic, band.generatedRest == nil else { return }
        guard let sourcePDFData else { return }

        let bandSnapshot = band
        let systemBandsSnapshot = scoreSystemBands(containing: bandSnapshot)
        let pageRectification = project.pageRectifications.first(where: { $0.pageIndex == band.pageIndex })
        Self.barNumberLogger.debug("Refreshing bar number for band \(bandID.uuidString, privacy: .public)")

        barNumberDetectionQueue.async { [weak self, sourcePDFData] in
            guard let self else { return }
            guard let pdfDocument = PDFDocument(data: sourcePDFData) else { return }

            let renderCache = SourcePageRenderCache(pdfDocument: pdfDocument)
            let detection = BarNumberDetector.detect(
                band: bandSnapshot,
                systemBands: systemBandsSnapshot,
                pdfDocument: pdfDocument,
                rectification: pageRectification,
                sourcePageCache: renderCache
            )

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.sourcePDFData == sourcePDFData else { return }
                guard let currentBand = self.band(withID: bandID) else { return }
                guard currentBand.barNumberMode == .automatic else { return }
                guard Self.matchesDetectionSnapshot(currentBand, snapshot: bandSnapshot) else { return }
                let manual = self.manualBarNumberInSystem(of: currentBand)
                let resolvedDetection = manual.map {
                    BarNumberDetector.Detection(value: $0, confidence: 0.9, method: .nearbyBand)
                } ?? detection ?? self.inferredBarNumberFromNearbyBands(for: currentBand)
                self.applyAutomaticBarNumberDetection(resolvedDetection, toSystemContaining: currentBand)
            }
        }
    }

    func refreshAutomaticBarNumbers(for partID: UUID) {
        project.sortedBands(for: partID)
            .filter { $0.excluded == false && $0.barNumberMode == .automatic }
            .forEach { refreshBarNumber(for: $0.id) }
    }

    private func updatePart(partID: UUID, actionName: String, mutation: (inout PartModel) -> Void) {
        commit(actionName: actionName) { project, _ in
            if let index = project.parts.firstIndex(where: { $0.id == partID }) {
                mutation(&project.parts[index])
            } else if let index = project.combinedParts.firstIndex(where: { $0.id == partID }) {
                mutation(&project.combinedParts[index].output)
            }
        }
    }

    private func defaultPartLayoutSettings() -> PartLayoutSettings {
        PartLayoutSettings(
            showTitle: true,
            titleText: "",
            composerText: "",
            scale: max(0.6, min(project.projectSettings.defaultScale, 1.4)),
            interSystemGap: max(PartLayoutSettings.systemGapRange.lowerBound,
                min(project.projectSettings.interSystemGap, PartLayoutSettings.systemGapRange.upperBound)),
            showPartNameLabel: false,
            usesSharedLayout: true
        )
    }

    private func preferredHalfHeight() -> Double {
        if let selectedBandID,
           let selectedBand = project.bands.first(where: { $0.id == selectedBandID })
        {
            return Self.bandHalfHeight(for: selectedBand)
        }

        if let bandTemplateHalfHeight {
            return bandTemplateHalfHeight
        }

        if let mostRecentBand = project.bands.max(by: { $0.createdAt < $1.createdAt }) {
            return Self.bandHalfHeight(for: mostRecentBand)
        }

        return 0.055
    }

    private static func bandHalfHeight(for band: BandModel) -> Double {
        let normalizedBand = band.normalized()
        let rawHalfHeight = (normalizedBand.bottomFraction - normalizedBand.topFraction) / 2
        return max(0.01, min(rawHalfHeight, 0.49))
    }

    private func remainingPageIndices(after pageIndex: Int) -> [Int] {
        guard pageIndex + 1 < project.pageCount else { return [] }
        return Array((pageIndex + 1)..<project.pageCount)
    }

    private func canCopyBands(from sourcePageIndex: Int, to destinationPageIndices: [Int], scope: BandCopyScope) -> Bool {
        guard destinationPageIndices.isEmpty == false else { return false }
        return sourceBandsForCopy(on: sourcePageIndex, scope: scope).isEmpty == false
    }

    private func sourceBandsForCopy(on pageIndex: Int, scope: BandCopyScope) -> [BandModel] {
        project.bands(on: pageIndex).filter { band in
            guard band.generatedRest == nil else { return false }
            switch scope {
            case .allParts:
                return true
            case .selectedPart(let partID):
                return band.partID == partID
            }
        }
    }

    private func copyBands(
        from sourcePageIndex: Int,
        to destinationPageIndices: [Int],
        scope: BandCopyScope,
        actionName: String,
        advanceToFirstDestination: Bool
    ) {
        let destinationPageIndices = destinationPageIndices.filter { $0 >= 0 && $0 < project.pageCount && $0 != sourcePageIndex }
        guard destinationPageIndices.isEmpty == false else { return }

        let sourceBands = sourceBandsForCopy(on: sourcePageIndex, scope: scope)
        guard sourceBands.isEmpty == false else { return }

        let copyStartDate = Date()
        var copyIndex = 0
        var copiedBands: [BandModel] = []
        copiedBands.reserveCapacity(sourceBands.count * destinationPageIndices.count)

        for destinationPageIndex in destinationPageIndices {
            for band in sourceBands {
                // A source crop template does not establish that an explicitly
                // silent part is printed on the destination page.
                guard !project.bands.contains(where: {
                    $0.pageIndex == destinationPageIndex && $0.partID == band.partID && $0.generatedRest != nil
                }) else { continue }
                var copy = band
                copy.id = UUID()
                copy.pageIndex = destinationPageIndex
                copy.staffCenterFraction = nil
                copy.sourceSystemIndex = nil
                copy.restReplacement = nil
                copy.createdAt = copyStartDate.addingTimeInterval(Double(copyIndex) * 0.001)
                copy.barNumberMode = .automatic
                copy.barNumberValue = nil
                copy.barNumberConfidence = nil
                copy.barNumberDetectionMethod = nil
                copiedBands.append(copy)
                copyIndex += 1
            }
        }

        commit(actionName: actionName) { project, _ in
            for destinationPageIndex in destinationPageIndices {
                let silentParts = Set(project.bands.filter {
                    $0.pageIndex == destinationPageIndex && $0.generatedRest != nil
                }.map(\.partID))
                switch scope {
                case .allParts:
                    project.bands.removeAll { $0.pageIndex == destinationPageIndex && $0.generatedRest == nil
                        && !silentParts.contains($0.partID) }
                case .selectedPart(let partID):
                    if !silentParts.contains(partID) {
                        project.bands.removeAll { $0.pageIndex == destinationPageIndex && $0.partID == partID }
                    }
                }
            }
            project.bands.append(contentsOf: copiedBands)
        }

        if advanceToFirstDestination, let firstDestination = destinationPageIndices.first {
            currentPageIndex = firstDestination
        }
        selectedBandID = nil

        copiedBands.forEach { copy in
            refreshBarNumber(for: copy.id)
        }
    }

    private func currentState() -> DocumentStateSnapshot {
        DocumentStateSnapshot(project: project, sourcePDFData: sourcePDFData)
    }

    private func estimatedRectification(for pageIndex: Int) -> PageRectification? {
        guard let pdfDocument, let page = pdfDocument.page(at: pageIndex) else { return nil }
        return PageRectificationEstimator.estimate(for: page, pageIndex: pageIndex)?.rectification.normalized()
    }

    private static func estimatedRectification(for pageIndex: Int, in pdfDocument: PDFDocument) -> PageRectification? {
        guard let page = pdfDocument.page(at: pageIndex) else { return nil }
        return PageRectificationEstimator.estimate(for: page, pageIndex: pageIndex)?.rectification.normalized()
    }

    private func finishAutoEstimateAllPageRectifications(
        _ estimatedRectifications: [PageRectification],
        sourcePDFData: Data,
        startingRectifications: [PageRectification],
        runID: UUID,
        preserveExistingCrops: Bool,
        failed: Bool = false
    ) {
        guard rectificationAutoRunID == runID else { return }
        let completion = rectificationAutoCompletion
        rectificationAutoRunID = nil
        rectificationAutoOperation = nil
        rectificationAutoCompletion = nil
        rectificationAutoProgress = nil
        var result = RectificationAutoResult.unavailable
        defer { completion?(result) }

        guard self.sourcePDFData == sourcePDFData, project.pageRectifications == startingRectifications else {
            Self.rectificationLogger.notice("Auto All ignored because the source PDF or corrections changed during processing")
            result = .sourceChanged
            return
        }
        guard !failed else { return }
        let estimatedPageIndices = Set(estimatedRectifications.map(\.pageIndex))
        let affectsBands = project.bands.contains { estimatedPageIndices.contains($0.pageIndex) }
        let affectsHeader = project.projectSettings.headerSelection.map {
            estimatedPageIndices.contains($0.pageIndex)
        } ?? false
        guard !preserveExistingCrops || (!affectsBands && !affectsHeader) else {
            Self.rectificationLogger.notice("Auto All ignored because an affected page now has crops or a selected header")
            result = .sourceChanged
            return
        }
        result = .completed(appliedPageCount: estimatedRectifications.count)
        guard estimatedRectifications.isEmpty == false else {
            Self.rectificationLogger.notice("Auto All finished with no estimated rectifications")
            return
        }

        commit(actionName: "Auto Rectify All Pages") { project, _ in
            project.pageRectifications.removeAll { estimatedPageIndices.contains($0.pageIndex) }
            project.pageRectifications.append(contentsOf: estimatedRectifications)
        }
        Self.rectificationLogger.notice(
            "Auto All finished with \(estimatedRectifications.count, privacy: .public) rectified pages"
        )
    }

    private func commit(actionName: String, mutation: (inout ProjectData, inout Data?) -> Void) {
        let previousState = currentState()
        var projectCopy = previousState.project
        var sourceCopy = previousState.sourcePDFData

        mutation(&projectCopy, &sourceCopy)
        projectCopy = Self.invalidatingRestReplacements(in: projectCopy, relativeTo: previousState.project,
                                                       sourceChanged: sourceCopy != previousState.sourcePDFData)
        projectCopy.modifiedAt = .now

        applyState(DocumentStateSnapshot(project: projectCopy, sourcePDFData: sourceCopy))

        undoManager?.registerUndo(withTarget: self) { target in
            target.restore(previousState, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    private func applyDerivedProjectMutation(_ mutation: (inout ProjectData) -> Void) {
        var projectCopy = project
        mutation(&projectCopy)
        projectCopy.modifiedAt = .now
        project = projectCopy
        clampSelectionsToCurrentState()
    }

    private func applyAutomaticBarNumberDetection(_ detection: BarNumberDetector.Detection?, toSystemContaining band: BandModel) {
        let targetIDs: Set<UUID>
        if detection == nil {
            targetIDs = [band.id]
        } else {
            targetIDs = Set(scoreSystemBands(containing: band).map(\.id))
        }

        applyDerivedProjectMutation { project in
            for targetID in targetIDs {
                guard let index = project.bands.firstIndex(where: { $0.id == targetID }) else { continue }
                guard project.bands[index].barNumberMode == .automatic else { continue }
                project.bands[index].barNumberValue = detection?.value
                project.bands[index].barNumberConfidence = detection?.confidence
                project.bands[index].barNumberDetectionMethod = detection?.method
            }
        }
    }

    private func scoreSystemBands(containing band: BandModel) -> [BandModel] {
        if let system = band.scoreSystemIndex {
            return project.bands.filter { $0.pageIndex == band.pageIndex && $0.scoreSystemIndex == system }
        }
        let pageBands = project.bands(on: band.pageIndex)
        // Partition unindexed crops from the top so the same group is found
        // whichever staff is selected, even when neighboring systems touch.
        var group = [BandModel]()
        var parts = Set<UUID>()
        for next in pageBands {
            if let previous = group.last, next.scoreSystemIndex != nil || parts.contains(next.partID)
                || !likelySharesScoreSystem(previous, next) {
                if group.contains(where: { $0.id == band.id }) { return group }
                group.removeAll(keepingCapacity: true)
                parts.removeAll(keepingCapacity: true)
            }
            guard next.scoreSystemIndex == nil else { continue }
            group.append(next)
            parts.insert(next.partID)
        }
        return group.contains(where: { $0.id == band.id }) ? group : [band]
    }

    private func inferredBarNumberFromNearbyBands(for band: BandModel) -> BarNumberDetector.Detection? {
        let candidateBands = scoreSystemBands(containing: band)
            .filter { otherBand in
                otherBand.id != band.id && !otherBand.excluded && otherBand.displayedBarNumber != nil
            }
            .sorted { lhs, rhs in
                let lhsPriority = barNumberInferencePriority(for: lhs)
                let rhsPriority = barNumberInferencePriority(for: rhs)
                if lhsPriority != rhsPriority {
                    return lhsPriority < rhsPriority
                }

                let lhsConfidence = lhs.barNumberConfidence ?? (lhs.barNumberMode == .manual ? 1.0 : 0.5)
                let rhsConfidence = rhs.barNumberConfidence ?? (rhs.barNumberMode == .manual ? 1.0 : 0.5)
                if lhsConfidence != rhsConfidence {
                    return lhsConfidence > rhsConfidence
                }

                let lhsGap = systemGapDistance(between: band, and: lhs)
                let rhsGap = systemGapDistance(between: band, and: rhs)
                if lhsGap != rhsGap {
                    return lhsGap < rhsGap
                }

                return lhs.normalized().topFraction < rhs.normalized().topFraction
            }

        guard let sourceBand = candidateBands.first,
              let value = sourceBand.displayedBarNumber
        else {
            return nil
        }

        let inheritedConfidence = min(0.95, max(0.55, (sourceBand.barNumberConfidence ?? 0.78) * 0.9))
        return BarNumberDetector.Detection(
            value: value,
            confidence: inheritedConfidence,
            method: .nearbyBand
        )
    }

    private func barNumberInferencePriority(for band: BandModel) -> Int {
        switch band.barNumberMode {
        case .manual:
            return 0
        case .automatic:
            if band.barNumberDetectionMethod == .nearbyBand {
                return 2
            }
            return 1
        case .hidden:
            return 3
        }
    }

    private func likelySharesScoreSystem(_ lhs: BandModel, _ rhs: BandModel) -> Bool {
        systemGapDistance(between: lhs, and: rhs) <= systemAdjacencyThreshold(between: lhs, and: rhs)
    }

    private func systemGapDistance(between lhs: BandModel, and rhs: BandModel) -> Double {
        let lhsNormalized = lhs.normalized()
        let rhsNormalized = rhs.normalized()

        if lhsNormalized.bottomFraction < rhsNormalized.topFraction {
            return rhsNormalized.topFraction - lhsNormalized.bottomFraction
        }

        if rhsNormalized.bottomFraction < lhsNormalized.topFraction {
            return lhsNormalized.topFraction - rhsNormalized.bottomFraction
        }

        return 0
    }

    private func systemAdjacencyThreshold(between lhs: BandModel, and rhs: BandModel) -> Double {
        let lhsHeight = lhs.normalized().bottomFraction - lhs.normalized().topFraction
        let rhsHeight = rhs.normalized().bottomFraction - rhs.normalized().topFraction
        return max(0.01, min(0.035, (lhsHeight + rhsHeight) * 0.45))
    }

    private static func matchesDetectionSnapshot(_ lhs: BandModel, snapshot rhs: BandModel) -> Bool {
        lhs.pageIndex == rhs.pageIndex &&
        abs(lhs.topFraction - rhs.topFraction) < 0.0001 &&
        abs(lhs.bottomFraction - rhs.bottomFraction) < 0.0001 &&
        abs(lhs.leftFraction - rhs.leftFraction) < 0.0001 &&
        abs(lhs.rightFraction - rhs.rightFraction) < 0.0001
    }

    private func restore(_ snapshot: DocumentStateSnapshot, actionName: String) {
        let redoSnapshot = currentState()
        applyState(snapshot)

        undoManager?.registerUndo(withTarget: self) { target in
            target.restore(redoSnapshot, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    private func applyState(_ snapshot: DocumentStateSnapshot) {
        // A complete undo/load snapshot already contains the correct source and
        // replacement state. Do not invalidate the replacement being restored.
        isApplyingStateSnapshot = true
        defer { isApplyingStateSnapshot = false }
        restAutoStatus = nil
        let sourceChanged = sourcePDFData != snapshot.sourcePDFData
        project = snapshot.project
        sourcePDFData = snapshot.sourcePDFData
        if sourceChanged {
            rebuildPDFCache()
        }
        clampSelectionsToCurrentState()
    }

    private func invalidateRestReplacements(relativeTo previous: ProjectData, sourceChanged: Bool) {
        guard !isInvalidatingRestReplacements else { return }
        let updated = Self.invalidatingRestReplacements(in: project, relativeTo: previous, sourceChanged: sourceChanged)
        guard updated != project else { return }
        isInvalidatingRestReplacements = true
        defer { isInvalidatingRestReplacements = false }
        project = updated
    }

    private static func invalidatingRestReplacements(in project: ProjectData, relativeTo previous: ProjectData,
                                                     sourceChanged: Bool) -> ProjectData {
        guard project.bands.contains(where: { $0.restReplacement != nil }) else { return project }
        var updated = project
        var oldBands: [UUID: BandModel] = [:]
        for band in previous.bands where oldBands[band.id] == nil { oldBands[band.id] = band }
        var oldCorrections: [Int: PageRectification] = [:]
        for correction in previous.pageRectifications where oldCorrections[correction.pageIndex] == nil {
            oldCorrections[correction.pageIndex] = correction
        }
        var newCorrections: [Int: PageRectification] = [:]
        for correction in project.pageRectifications where newCorrections[correction.pageIndex] == nil {
            newCorrections[correction.pageIndex] = correction
        }
        for index in updated.bands.indices where updated.bands[index].restReplacement != nil {
            let band = updated.bands[index]
            guard !sourceChanged, let old = oldBands[band.id],
                  old.pageIndex == band.pageIndex, old.partID == band.partID,
                  old.topFraction == band.topFraction, old.bottomFraction == band.bottomFraction,
                  old.leftFraction == band.leftFraction, old.rightFraction == band.rightFraction,
                  old.exclusions == band.exclusions, old.sourceMarkings == band.sourceMarkings,
                  oldCorrections[band.pageIndex] == newCorrections[band.pageIndex] else {
                updated.bands[index].restReplacement = nil
                continue
            }
        }
        return updated
    }

    private func rebuildPDFCache() {
        if let sourcePDFData {
            cachedPDFDocument = PDFDocument(data: sourcePDFData)
            if let cachedPDFDocument {
                sourcePageRenderCache = SourcePageRenderCache(pdfDocument: cachedPDFDocument)
            } else {
                sourcePageRenderCache = nil
            }
        } else {
            cachedPDFDocument = nil
            sourcePageRenderCache = nil
        }
    }

    private func clampSelectionsToCurrentState() {
        if let selectedPartID, part(withID: selectedPartID) == nil {
            self.selectedPartID = project.parts.first?.id
        }

        if let selectedBandID, project.bands.contains(where: { $0.id == selectedBandID }) == false {
            self.selectedBandID = nil
        }

        if let headerSelection = project.projectSettings.headerSelection,
           headerSelection.pageIndex < 0 || headerSelection.pageIndex >= project.pageCount
        {
            project.projectSettings.headerSelection = nil
        }

        project.pageRectifications.removeAll { rectification in
            rectification.pageIndex < 0 || rectification.pageIndex >= project.pageCount
        }

        currentPageIndex = max(0, min(currentPageIndex, max(0, project.pageCount - 1)))
    }
}

/// Lightweight, worker-owned source analysis reused across preview scale/gap
/// changes. Call prepare(for:) before sharing it with a new source document.
/// No source image, detected note, crop edit or whiteout is stored here.
final class SourceHorizontalContentCache {
    fileprivate struct Rows {
        var width: Int
        var height: Int
        var left: [Int]
        var right: [Int]
    }
    private struct Entry {
        var rectification: PageRectification?
        var rasterScale: CGFloat
        var bounds: CGRect
        var rows: Rows
    }
    private var sourceData: Data?
    private var entries: [Int: Entry] = [:]
    private var order: [Int] = []
    private(set) var analysisCount = 0

    func prepare(for sourcePDFData: Data) {
        guard sourceData != sourcePDFData else { return }
        sourceData = sourcePDFData
        entries.removeAll()
        order.removeAll()
    }

    fileprivate func rows(pageIndex: Int, rectification: PageRectification?, scale: CGFloat,
                          bounds: CGRect, build: () -> Rows?) -> Rows? {
        if let entry = entries[pageIndex], entry.rectification == rectification,
           entry.rasterScale == scale, entry.bounds == bounds { return entry.rows }
        guard let rows = build() else { return nil }
        analysisCount += 1
        entries[pageIndex] = Entry(rectification: rectification, rasterScale: scale, bounds: bounds, rows: rows)
        order.removeAll { $0 == pageIndex }
        order.append(pageIndex)
        if order.count > 256 { entries.removeValue(forKey: order.removeFirst()) }
        return rows
    }
}

final class SourcePageRenderCache {
    private struct CachedRectifiedPage {
        var rectification: PageRectification
        var pageBounds: CGRect
        var image: CGImage
        var displayDocument: PDFDocument
    }

    private static let ciContext = CIContext(options: nil)

    private let pdfDocument: PDFDocument
    private let rasterScale: CGFloat
    private let horizontalContentCache: SourceHorizontalContentCache
    private var rectifiedPages: [Int: CachedRectifiedPage] = [:]

    init(pdfDocument: PDFDocument, rasterScale: CGFloat = 300.0 / 72.0,
         horizontalContentCache: SourceHorizontalContentCache? = nil) {
        self.pdfDocument = pdfDocument
        self.rasterScale = rasterScale
        self.horizontalContentCache = horizontalContentCache ?? SourceHorizontalContentCache()
    }

    func rectifiedDisplayDocument(for pageIndex: Int, rectification: PageRectification?) -> PDFDocument? {
        rectifiedPage(for: pageIndex, rectification: rectification)?.displayDocument
    }

    func rectifiedDisplayImage(for pageIndex: Int, rectification: PageRectification?) -> CGImage? {
        rectifiedPage(for: pageIndex, rectification: rectification)?.image
    }

    func pageBounds(for pageIndex: Int) -> CGRect? {
        pdfDocument.page(at: pageIndex)?.bounds(for: .mediaBox)
    }

    func imageForDetection(pageIndex: Int, rectification: PageRectification?) -> (image: CGImage, pageBounds: CGRect)? {
        if let rectifiedPage = rectifiedPage(for: pageIndex, rectification: rectification) {
            return (rectifiedPage.image, rectifiedPage.pageBounds)
        }

        guard let pdfPage = pdfDocument.page(at: pageIndex) else { return nil }
        guard let pageBounds = pageBounds(for: pageIndex) else { return nil }
        guard let image = rasterizedImage(for: pdfPage, pageBounds: pageBounds, scale: rasterScale) else { return nil }
        return (image, pageBounds)
    }

    /// Returns only a conservative horizontal inset of the original crop.
    /// Any visible ink, including scan speckles and neighboring notation, limits
    /// the inset. No connected-component cleanup or whiteout is consulted.
    func horizontalContentBounds(for band: BandModel, sourceRect: CGRect,
                                 rectification: PageRectification?,
                                 isCancelled: () -> Bool = { false }) -> CGRect? {
        guard !isCancelled(), band.generatedRest == nil,
              let page = pdfDocument.page(at: band.pageIndex),
              let bounds = pageBounds(for: band.pageIndex),
              bounds.origin == .zero, page.rotation == 0,
              bounds.width > 0, bounds.height > 0,
              !sourceRect.isEmpty, bounds.contains(sourceRect) else { return nil }
        let rows = horizontalContentCache.rows(pageIndex: band.pageIndex,
            rectification: rectification, scale: rasterScale, bounds: bounds) {
            autoreleasepool {
                let image: CGImage?
                if let rectification {
                    // Never use uncorrected ink to trim corrected notation.
                    image = rectifiedPage(for: band.pageIndex, rectification: rectification)?.image
                } else {
                    image = rasterizedImage(for: page, pageBounds: bounds, scale: rasterScale)
                }
                guard !isCancelled(), let image else { return nil }
                let width = image.width, height = image.height
                guard width > 0, height > 0,
                      let context = CGContext(data: nil, width: width, height: height,
                          bitsPerComponent: 8, bytesPerRow: width * 4,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                      let memory = context.data else { return nil }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                let pixels = memory.assumingMemoryBound(to: UInt8.self)
                var left = [Int](repeating: width, count: height)
                var right = [Int](repeating: -1, count: height)
                for y in 0..<height {
                    if y % 64 == 0 && isCancelled() { return nil }
                    let row = y * width * 4
                    for x in 0..<width {
                        let offset = row + x * 4
                        // Near-white anti-aliasing below two levels is covered
                        // by the extra three source points at both crop edges.
                        if pixels[offset] < 254 || pixels[offset + 1] < 254 || pixels[offset + 2] < 254 {
                            left[y] = min(left[y], x)
                            right[y] = x
                        }
                    }
                }
                return SourceHorizontalContentCache.Rows(width: width, height: height, left: left, right: right)
            }
        }
        guard !isCancelled(), let rows else { return nil }
        let top = max(0, Int(floor((bounds.maxY - sourceRect.maxY) / bounds.height * Double(rows.height))))
        let bottom = min(rows.height, Int(ceil((bounds.maxY - sourceRect.minY) / bounds.height * Double(rows.height))))
        guard top < bottom else { return nil }
        var first = rows.width, last = -1
        for y in top..<bottom {
            first = min(first, rows.left[y]); last = max(last, rows.right[y])
        }
        guard first <= last else { return nil }
        let left = max(sourceRect.minX, bounds.minX + Double(first) / Double(rows.width) * bounds.width - 3)
        let right = min(sourceRect.maxX, bounds.minX + Double(last + 1) / Double(rows.width) * bounds.width + 3)
        guard right > left else { return nil }
        return CGRect(x: left, y: sourceRect.minY, width: right - left, height: sourceRect.height)
    }

    func draw(
        pageIndex: Int,
        rectification: PageRectification?,
        sourceRect: CGRect,
        destinationRect: CGRect,
        in context: CGContext
    ) throws {
        guard let pdfPage = pdfDocument.page(at: pageIndex) else { throw PartLayoutError.missingSourcePage(pageIndex) }

        if let rectification {
            // Bands refer to corrected coordinates. Drawing the original page
            // after a correction failure would silently substitute different music.
            guard let rectifiedPage = rectifiedPage(for: pageIndex, rectification: rectification) else {
                throw PartLayoutError.failedRectification(pageIndex)
            }
            draw(
                image: rectifiedPage.image,
                pageBounds: rectifiedPage.pageBounds,
                sourceRect: sourceRect,
                destinationRect: destinationRect,
                in: context
            )
        } else {
            draw(
                pdfPage: pdfPage,
                sourceRect: sourceRect,
                destinationRect: destinationRect,
                in: context
            )
        }
    }

    private func rectifiedPage(for pageIndex: Int, rectification: PageRectification?) -> CachedRectifiedPage? {
        guard let rectification else { return nil }
        guard let pdfPage = pdfDocument.page(at: pageIndex) else { return nil }

        let normalizedRectification = rectification.normalized()
        if let cached = rectifiedPages[pageIndex], cached.rectification == normalizedRectification {
            return cached
        }

        let pageBounds = pdfPage.bounds(for: .mediaBox)
        guard let rasterizedImage = rasterizedImage(
            for: pdfPage,
            pageBounds: pageBounds,
            scale: rasterScale
        ) else {
            return nil
        }

        guard let correctedImage = rectifiedImage(
            from: rasterizedImage,
            rectification: normalizedRectification
        ) else {
            return nil
        }

        guard let displayDocument = makeDisplayDocument(
            from: correctedImage,
            pageBounds: pageBounds
        ) else {
            return nil
        }

        let cachedPage = CachedRectifiedPage(
            rectification: normalizedRectification,
            pageBounds: pageBounds,
            image: correctedImage,
            displayDocument: displayDocument
        )
        rectifiedPages[pageIndex] = cachedPage
        return cachedPage
    }

    private func rasterizedImage(
        for page: PDFPage,
        pageBounds: CGRect,
        scale: CGFloat
    ) -> CGImage? {
        let pixelWidth = max(1, Int((pageBounds.width * scale).rounded(.up)))
        let pixelHeight = max(1, Int((pageBounds.height * scale).rounded(.up)))

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    private func rectifiedImage(from image: CGImage, rectification: PageRectification) -> CGImage? {
        let ciImage = CIImage(cgImage: image)
        let sourceExtent = ciImage.extent
        let sourceQuad = sourceQuadPoints(for: rectification, in: sourceExtent)
        let targetRect = targetRectForRectification(rectification: rectification, sourceExtent: sourceExtent)
        let targetQuad = targetQuadPoints(for: targetRect)

        guard let homography = solveHomography(from: sourceQuad, to: targetQuad) else {
            return nil
        }

        let pageCorners = [
            CGPoint(x: sourceExtent.minX, y: sourceExtent.maxY),
            CGPoint(x: sourceExtent.maxX, y: sourceExtent.maxY),
            CGPoint(x: sourceExtent.maxX, y: sourceExtent.minY),
            CGPoint(x: sourceExtent.minX, y: sourceExtent.minY)
        ]
        let transformedCorners = pageCorners.map { applyingHomography($0, coefficients: homography) }

        let filter = CIFilter.perspectiveTransform()
        filter.inputImage = ciImage
        filter.topLeft = transformedCorners[0]
        filter.topRight = transformedCorners[1]
        filter.bottomRight = transformedCorners[2]
        filter.bottomLeft = transformedCorners[3]

        guard let outputImage = filter.outputImage else { return nil }

        let whiteBackground = CIImage(color: CIColor.white).cropped(to: sourceExtent)
        let compositedImage = outputImage
            .composited(over: whiteBackground)
            .cropped(to: sourceExtent)
        return Self.ciContext.createCGImage(compositedImage, from: sourceExtent)
    }

    private func sourceQuadPoints(for rectification: PageRectification, in sourceExtent: CGRect) -> [CGPoint] {
        [
            CGPoint(
                x: sourceExtent.minX + rectification.topLeft.x * sourceExtent.width,
                y: sourceExtent.maxY - rectification.topLeft.y * sourceExtent.height
            ),
            CGPoint(
                x: sourceExtent.minX + rectification.topRight.x * sourceExtent.width,
                y: sourceExtent.maxY - rectification.topRight.y * sourceExtent.height
            ),
            CGPoint(
                x: sourceExtent.minX + rectification.bottomRight.x * sourceExtent.width,
                y: sourceExtent.maxY - rectification.bottomRight.y * sourceExtent.height
            ),
            CGPoint(
                x: sourceExtent.minX + rectification.bottomLeft.x * sourceExtent.width,
                y: sourceExtent.maxY - rectification.bottomLeft.y * sourceExtent.height
            )
        ]
    }

    private func targetRectForRectification(
        rectification: PageRectification,
        sourceExtent: CGRect
    ) -> CGRect {
        let quad = sourceQuadPoints(for: rectification, in: sourceExtent)
        let topLeft = quad[0]
        let topRight = quad[1]
        let bottomRight = quad[2]
        let bottomLeft = quad[3]

        let center = CGPoint(
            x: (topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) / 4,
            y: (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) / 4
        )

        let averageHorizontal = (distance(from: topLeft, to: topRight) + distance(from: bottomLeft, to: bottomRight)) / 2
        let averageVertical = (distance(from: topLeft, to: bottomLeft) + distance(from: topRight, to: bottomRight)) / 2
        let width = min(max(averageHorizontal, 1), sourceExtent.width)
        let height = min(max(averageVertical, 1), sourceExtent.height)
        var rect = CGRect(
            x: center.x - width / 2,
            y: center.y - height / 2,
            width: width,
            height: height
        )

        if rect.minX < sourceExtent.minX {
            rect.origin.x = sourceExtent.minX
        }
        if rect.maxX > sourceExtent.maxX {
            rect.origin.x = sourceExtent.maxX - rect.width
        }
        if rect.minY < sourceExtent.minY {
            rect.origin.y = sourceExtent.minY
        }
        if rect.maxY > sourceExtent.maxY {
            rect.origin.y = sourceExtent.maxY - rect.height
        }

        return rect
    }

    private func targetQuadPoints(for rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.minY)
        ]
    }

    private func distance(from start: CGPoint, to end: CGPoint) -> CGFloat {
        hypot(end.x - start.x, end.y - start.y)
    }

    private func solveHomography(from source: [CGPoint], to destination: [CGPoint]) -> [Double]? {
        guard source.count == 4, destination.count == 4 else { return nil }

        var matrix = Array(
            repeating: Array(repeating: 0.0, count: 9),
            count: 8
        )

        for index in 0..<4 {
            let sourcePoint = source[index]
            let destinationPoint = destination[index]
            let x = Double(sourcePoint.x)
            let y = Double(sourcePoint.y)
            let u = Double(destinationPoint.x)
            let v = Double(destinationPoint.y)

            matrix[index * 2] = [x, y, 1, 0, 0, 0, -x * u, -y * u, u]
            matrix[index * 2 + 1] = [0, 0, 0, x, y, 1, -x * v, -y * v, v]
        }

        guard gaussianEliminationSolve(&matrix) else { return nil }

        return matrix.enumerated().map { rowIndex, row in
            row[row.count - 1]
        } + [1.0]
    }

    private func gaussianEliminationSolve(_ matrix: inout [[Double]]) -> Bool {
        let rowCount = matrix.count
        let columnCount = matrix.first?.count ?? 0
        guard rowCount == 8, columnCount == 9 else { return false }

        for pivotIndex in 0..<rowCount {
            var bestRow = pivotIndex
            var bestValue = abs(matrix[pivotIndex][pivotIndex])

            for candidateRow in (pivotIndex + 1)..<rowCount {
                let candidateValue = abs(matrix[candidateRow][pivotIndex])
                if candidateValue > bestValue {
                    bestValue = candidateValue
                    bestRow = candidateRow
                }
            }

            guard bestValue > 1e-9 else { return false }

            if bestRow != pivotIndex {
                matrix.swapAt(bestRow, pivotIndex)
            }

            let pivot = matrix[pivotIndex][pivotIndex]
            for columnIndex in pivotIndex..<columnCount {
                matrix[pivotIndex][columnIndex] /= pivot
            }

            for rowIndex in 0..<rowCount where rowIndex != pivotIndex {
                let factor = matrix[rowIndex][pivotIndex]
                guard factor != 0 else { continue }
                for columnIndex in pivotIndex..<columnCount {
                    matrix[rowIndex][columnIndex] -= factor * matrix[pivotIndex][columnIndex]
                }
            }
        }

        return true
    }

    private func applyingHomography(_ point: CGPoint, coefficients: [Double]) -> CGPoint {
        let x = Double(point.x)
        let y = Double(point.y)
        let denominator = coefficients[6] * x + coefficients[7] * y + coefficients[8]
        guard abs(denominator) > 1e-9 else { return point }

        let mappedX = (coefficients[0] * x + coefficients[1] * y + coefficients[2]) / denominator
        let mappedY = (coefficients[3] * x + coefficients[4] * y + coefficients[5]) / denominator
        return CGPoint(x: mappedX, y: mappedY)
    }

    private func makeDisplayDocument(from image: CGImage, pageBounds: CGRect) -> PDFDocument? {
        let mutableData = NSMutableData()
        var mediaBox = pageBounds

        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return nil
        }

        context.beginPDFPage(nil as CFDictionary?)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(pageBounds)
        context.draw(image, in: pageBounds)
        context.endPDFPage()
        context.closePDF()

        return PDFDocument(data: mutableData as Data)
    }

    private func draw(
        pdfPage: PDFPage,
        sourceRect: CGRect,
        destinationRect: CGRect,
        in context: CGContext
    ) {
        context.saveGState()
        context.clip(to: destinationRect)

        let xScale = destinationRect.width / sourceRect.width
        let yScale = destinationRect.height / sourceRect.height

        context.translateBy(
            x: destinationRect.minX - sourceRect.minX * xScale,
            y: destinationRect.minY - sourceRect.minY * yScale
        )
        context.scaleBy(x: xScale, y: yScale)
        pdfPage.draw(with: .mediaBox, to: context)

        context.restoreGState()
    }

    private func draw(
        image: CGImage,
        pageBounds: CGRect,
        sourceRect: CGRect,
        destinationRect: CGRect,
        in context: CGContext
    ) {
        context.saveGState()
        context.clip(to: destinationRect)

        let xScale = destinationRect.width / sourceRect.width
        let yScale = destinationRect.height / sourceRect.height

        context.translateBy(
            x: destinationRect.minX - sourceRect.minX * xScale,
            y: destinationRect.minY - sourceRect.minY * yScale
        )
        context.scaleBy(x: xScale, y: yScale)
        context.draw(image, in: pageBounds)

        context.restoreGState()
    }
}
