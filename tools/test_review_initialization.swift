import Foundation
import AppKit
import PDFKit

@main enum ReviewInitializationTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1; if !condition() { fatalError(message) }
    }
    static func checkKeepOut(source: Data, profile: ScoreExtractionProfile, page: ScorePageAnalysis) throws {
        var left = page
        left.pageIndex = 2
        left.sharedNavigation = nil
        var mixed = page
        mixed.pageIndex = 5
        mixed.sharedNavigation = nil
        mixed.staves = (0..<16).map { row in
            let top = 0.05 + Double(row) * 0.055
            return ScoreObservedStaff(StaffBandCandidate(id: row, staffLineFractions: (0..<5).map { top + Double($0) * 0.004 },
                topFraction: top - 0.006, bottomFraction: top + 0.022, confidence: 1, warnings: []))
        }
        mixed.inkComponents = [.init(bounds: [0.15, 0.60, 0.18, 0.62], staffIDs: [10])]
        var eight = profile
        eight.parts = (1...8).map { ScorePartDefinition(id: "p\($0)", name: "Instrument \($0)", staffCount: 1) }
        left.staves = Array(mixed.staves.prefix(8))
        var review = ScoreDetectionReview.initial(profile: eight, analyses: [left, mixed], selectedPageIndices: [2, 5],
            sourcePDFData: source, rectifications: [])
        let original = review
        try review.setKeepOut(on: 5, staffIDs: Set(8...15))
        check(review.plan.canApply && review.plan.pages[1].assignments.flatMap(\.candidateIDs) == Array(0...7),
              "Keep only the first eight of sixteen staves on page six")
        check(review.plan.pages[0] == original.plan.pages[0] && review.analyses[0] == left && review.selectedPageIndices == [2, 5],
              "Sparse ranges and other source pages are unchanged")
        check(review.plan.bands.allSatisfy { $0.generatedRest == nil && !$0.warnings.contains { $0.contains("evidence is unavailable") } },
              "Kept-out staff ink still supports compact crops without generating rests")
        try review.setKeepOut(on: 5, staffIDs: Set(0...3).union(12...15))
        check(review.plan.canApply && review.plan.pages[1].assignments.flatMap(\.candidateIDs) == Array(4...11),
              "Both ends of one page can be skipped and original IDs retained")
        try review.setKeepOut(on: 5, staffIDs: Set(4...11))
        check(!review.plan.canApply, "Do not fabricate one system across a gap in the middle of the page")
        try review.setKeepOut(on: 5, staffIDs: Set(0...15))
        check(review.plan.canApply && review.excludedPageReasons[5] != nil && review.plan.pages.map(\.pageIndex) == [2],
              "An entirely grey page leaves only the other selected music")
        try review.setKeepOut(on: 5, staffIDs: [])
        check(review.analyses == original.analyses && review.plan == original.plan && review.excludedPageReasons.isEmpty,
              "Reset restores the original page exactly")
        for (index, ids) in [(2, Set([99])), (0, Set([0]))] {
            do { try review.setKeepOut(on: index, staffIDs: ids); fatalError("Rejected staff or page was accepted") }
            catch is ScoreDetectionReview.KeepOutError { check(review.plan == original.plan, "Invalid selections are atomic") }
        }
        mixed.staves.removeLast()
        var uneven = ScoreDetectionReview.initial(profile: eight, analyses: [mixed], sourcePDFData: source, rectifications: [])
        check(!uneven.plan.canApply, "Untrimmed mixed system count requires review")
        try uneven.setKeepOut(on: 5, staffIDs: Set(8...14))
        check(uneven.plan.canApply && uneven.plan.bands.count == 8, "Keep Out runs before cadence matching")
        var marked = page
        marked.sharedNavigation?.append(.init(anchorStaffID: 3, bounds: [0.4, 0.80, 0.85, 0.83], recognizedText: "Fine", isBelow: true))
        var kept = ScoreDetectionReview.initial(profile: profile, analyses: [marked], sourcePDFData: source, rectifications: [])
        try kept.setKeepOut(on: 0, staffIDs: [0, 1])
        check(kept.plan.canApply && kept.plan.bands.flatMap(\.sourceMarkings).map(\.topFraction) == [0.80],
              "Only the retained system's direction follows its new number")
        let document = PartsmithDocument(sourcePDFData: source)
        check(document.addScoreParts(from: kept) == 2 && document.project.bands.allSatisfy {
            $0.topFraction > 0.45 && $0.generatedRest == nil && $0.sourceSystemIndex == 0
        }, "Auto adds only the retained system, without silent bands for the excluded system")
        var variable = profile
        variable.requiresSystemAssignment = true
        var correction = try ScoreSystemAssignment.assign(page: page, profile: variable, pagePlan: nil, existingOverride: nil,
            systemIndex: 0, candidateIDs: [0], presentPartIDs: ["vln"], startBarNumber: 1, barCount: 5)
        correction = try ScoreSystemAssignment.assign(page: page, profile: variable, pagePlan: nil, existingOverride: correction,
            systemIndex: 1, candidateIDs: [1], presentPartIDs: ["vc"], startBarNumber: 6, barCount: 6)
        correction = try ScoreSystemAssignment.assign(page: page, profile: variable, pagePlan: nil, existingOverride: correction,
            systemIndex: 2, candidateIDs: [2, 3], presentPartIDs: ["vln", "vc"], startBarNumber: 12, barCount: 3)
        var assigned = ScoreDetectionReview.initial(profile: variable, analyses: [page], overrides: [correction],
            sourcePDFData: source, rectifications: [])
        try assigned.setKeepOut(on: 0, staffIDs: [1])
        check(assigned.plan.canApply && assigned.plan.bands.compactMap(\.generatedRest).map(\.barCount) == [5]
              && assigned.plan.bands.flatMap(\.candidateIDs) == [0, 2, 3] && assigned.overrides[0].systems.last?.systemIndex == 1,
              "Interior skip preserves complete manual assignments and only their own counted rests")
        assigned.overrides[0].systems[1].barCount = 7
        assigned.replan()
        try assigned.setKeepOut(on: 0, staffIDs: [0])
        check(assigned.plan.canApply && assigned.overrides[0].systems.map(\.barCount) == [6, 7],
              "Expanding one edge revives the earlier system while preserving a later bar-count edit")
        try assigned.setKeepOut(on: 0, staffIDs: [])
        check(assigned.overrides == [correction] && assigned.plan.canApply, "Reset recovers original assignment edits")
        var earlier = page, later = page
        earlier.sharedNavigation = nil
        later.sharedNavigation = nil
        later.pageIndex = 1
        let first = ScoreEndingMember(sourcePageIndex: 0, sourceSystemIndex: 1, anchorStaffID: 2,
            bounds: [0.15, 0.49, 0.35, 0.53], role: .first, evidence: [])
        let second = ScoreEndingMember(sourcePageIndex: 1, sourceSystemIndex: 0, anchorStaffID: 0,
            bounds: [0.15, 0.13, 0.35, 0.17], role: .second, evidence: [])
        earlier.sharedEndings = [.init(sourcePageIndex: 0, anchorStaffID: 2, systemIndex: 1,
            bounds: first.bounds, members: [first, second])]
        later.sharedEndings = [.init(sourcePageIndex: 1, anchorStaffID: 0, systemIndex: 0,
            bounds: second.bounds, members: [first, second])]
        var paired = ScoreDetectionReview.initial(profile: profile, analyses: [earlier, later], sourcePDFData: source, rectifications: [])
        let pairPlan = paired.plan
        check(pairPlan.bands.flatMap(\.sourceMarkings).count == 2, "Both printed endings are copied before trimming")
        try paired.setKeepOut(on: 0, staffIDs: [2, 3])
        check(paired.plan.canApply && paired.plan.bands.flatMap(\.sourceMarkings).isEmpty,
              "Removing one ending also suppresses the other automatic copy")
        try paired.setKeepOut(on: 0, staffIDs: [])
        check(paired.plan == pairPlan && paired.analyses == [earlier, later],
              "Reset restores both halves of a paired ending including the unaffected source page")
    }
    static func main() throws {
        let source = Data([1, 2, 3])
        let header = SourceHeaderSelection(pageIndex: 5, topFraction: 0.02, bottomFraction: 0.10,
                                           leftFraction: 0.08, rightFraction: 0.08)
        let corrections = [PageRectification.default(pageIndex: 5)]
        let profile = ScoreExtractionProfile(parts: [.init(id: "vln", name: "Violin", staffCount: 1)], cropMode: "compact")
        let staff = ScoreObservedStaff(StaffBandCandidate(id: 0, staffLineFractions: [0.25, 0.26, 0.27, 0.28, 0.29],
            topFraction: 0.20, bottomFraction: 0.34, confidence: 1, warnings: ["Source warning"]))
        let music = ScorePageAnalysis(pageIndex: 5, pageWidth: 600, pageHeight: 800, imageWidth: 1200, imageHeight: 1600,
            staves: [staff], warnings: [], inkComponents: [],
            sharedHeadings: [.init(anchorStaffID: 0, bounds: [0.1, 0.1, 0.5, 0.13], recognizedText: "Allegro")])
        let blank = ScorePageAnalysis(pageIndex: 1, pageWidth: 600, pageHeight: 800, imageWidth: 1200, imageHeight: 1600,
            staves: [], warnings: ["No staves"], inkComponents: [])
        var failed = blank; failed.pageIndex = 3; failed.imageWidth = 0; failed.imageHeight = 0
        var narrowBlank = blank; narrowBlank.pageIndex = 7; narrowBlank.pageWidth = 1
        let override = ScorePageOverride(pageIndex: 1, reason: "Existing reviewed nonmusic page", systems: [],
                                         nonMusicReason: "Cover")
        for analyses in [[blank, music], [failed, music], [blank, failed, music], [blank], [music], [], [narrowBlank, music]] {
            for overrides in [[], [override]] {
                var legacy = ScoreDetectionReview(profile: profile, analyses: analyses,
                    plan: ScoreExtractionPlanner.plan(pages: analyses, profile: profile, overrides: overrides),
                    overrides: overrides, selectedPageIndices: Set(analyses.map(\.pageIndex)),
                    suggestedSourceHeader: header, sourcePDFData: source, rectifications: corrections)
                legacy.automaticallyExcludePagesWithoutStaves()
                let review = ScoreDetectionReview.initial(profile: profile, analyses: analyses, overrides: overrides,
                    selectedPageIndices: Set(analyses.map(\.pageIndex)), suggestedSourceHeader: header,
                    sourcePDFData: source, rectifications: corrections)
                check(review.plan == legacy.plan, "One-pass initialization changed plan, warnings or order")
                check(review.excludedPageReasons == legacy.excludedPageReasons && review.autoSkippedPageIndices == legacy.autoSkippedPageIndices,
                      "One-pass initialization changed nonmusic exclusions")
                check(review.analyses == analyses && review.overrides == overrides && review.selectedPageIndices == legacy.selectedPageIndices,
                      "Initialization dropped source analyses, stored overrides or input scope")
                check(review.suggestedSourceHeader == header && review.sourcePDFData == source && review.rectifications == corrections,
                      "Initialization changed source header/data/rectification identity")
            }
        }
        var review = ScoreDetectionReview.initial(profile: profile, analyses: [blank, music], sourcePDFData: source, rectifications: [])
        check(review.plan.canApply && review.autoSkippedPageIndices == [1], "Valid music with optional blank was blocked")
        check(review.plan.bands[0].sourceMarkings.count == 1, "Single-pass initialization dropped a shared source heading")
        review.restoreExcludedPage(1)
        check(review.excludedPageReasons.isEmpty && review.autoSkippedPageIndices.isEmpty, "Restored page stayed excluded")
        check(review.plan.pages.map(\.pageIndex) == [1, 5] && !review.plan.canApply,
              "Restored zero-staff page must return to the review plan")
        var withOverride = ScoreDetectionReview.initial(profile: profile, analyses: [blank, music], overrides: [override],
                                                        sourcePDFData: source, rectifications: [])
        withOverride.restoreExcludedPage(1)
        check(withOverride.plan.canApply && withOverride.overrides == [override] && !withOverride.plan.pages[0].omissions.isEmpty,
              "Restoring a skipped page lost its saved reviewed override")
        var trimmed = profile; trimmed.leftTrimPoints = 4
        var reference = ScoreDetectionReview(profile: trimmed, analyses: [narrowBlank, music],
            plan: ScoreExtractionPlanner.plan(pages: [narrowBlank, music], profile: trimmed), sourcePDFData: source, rectifications: [])
        reference.automaticallyExcludePagesWithoutStaves()
        let trimmedReview = ScoreDetectionReview.initial(profile: trimmed, analyses: [narrowBlank, music], sourcePDFData: source, rectifications: [])
        check(trimmedReview.plan == reference.plan && trimmedReview.plan.canApply,
              "Planning after exclusion must rerun global profile validation on the retained pages")
        let canceled = ScoreDetectionReview.initial(profile: profile, analyses: [blank, music], sourcePDFData: source,
                                                    rectifications: [], isCancelled: { true })
        check(canceled.plan.pages.isEmpty && !canceled.plan.canApply && canceled.analyses.count == 2,
              "Canceled initial planning exposed partial output or dropped source analyses")
        var navigationPage = music
        navigationPage.pageIndex = 0
        navigationPage.sharedHeadings = nil
        navigationPage.staves = (0..<4).map { index in
            let top = 0.2 + Double(index) * 0.18
            return ScoreObservedStaff(StaffBandCandidate(id: index,
                staffLineFractions: (0..<5).map { top + Double($0) * 0.005 },
                topFraction: top - 0.02, bottomFraction: top + 0.04, confidence: 1, warnings: []))
        }
        navigationPage.sharedNavigation = [.init(anchorStaffID: 1,
            bounds: [0.4, 0.405, 0.85, 0.43], recognizedText: "Da Capo", isBelow: true)]
        let pairProfile = ScoreExtractionProfile(parts: [.init(id: "vln", name: "Violin", staffCount: 1),
            .init(id: "vc", name: "Cello", staffCount: 1)], cropMode: "compact")
        let data = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &bounds, nil)!
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        let sourcePDF = data as Data
        try checkKeepOut(source: sourcePDF, profile: pairProfile, page: navigationPage)
        var navigationReview = ScoreDetectionReview.initial(profile: pairProfile, analyses: [navigationPage],
            sourcePDFData: sourcePDF, rectifications: [])
        check(navigationReview.plan.canApply && navigationReview.plan.bands.count == 4,
              "Shared navigation keeps complete ordered system assignment")
        let recipient = navigationReview.plan.bands.first { $0.partID == "vln" && $0.systemIndex == 0 }!
        let owner = navigationReview.plan.bands.first { $0.partID == "vc" && $0.systemIndex == 0 }!
        check(recipient.sourceMarkings.count == 1 && recipient.sourceMarkings[0].isBelow == true,
              "Shared end-of-system direction is copied below the correct recipient")
        check(owner.sourceMarkings.isEmpty && owner.bottomFraction >= 0.43,
              "Original instruction expands its crop without a duplicate annotation row")
        check(navigationReview.plan.bands.filter { $0.systemIndex == 1 }.allSatisfy { $0.sourceMarkings.isEmpty },
              "Instruction found before another system is not reassigned to it")
        var navigationOverride = ScoreSystemAssignment.pageOverride(page: navigationPage,
            pagePlan: navigationReview.plan.pages[0], existingOverride: nil)
        let replanned = ScoreExtractionPlanner.plan(pages: [navigationPage], profile: pairProfile, overrides: [navigationOverride])
        check(replanned.bands.first { $0.id == recipient.id }?.sourceMarkings == recipient.sourceMarkings,
              "Assignment review preserves direction side and source rectangle")
        try navigationReview.setCropEdges(for: recipient.id, top: recipient.topFraction * 800,
            bottom: recipient.bottomFraction * 800)
        check(navigationReview.plan.bands.first { $0.id == recipient.id }?.sourceMarkings == recipient.sourceMarkings,
              "Crop editing preserves below-system source directions")
        let ownerAfterRecipientEdit = navigationReview.plan.bands.first { $0.id == owner.id }!
        check([ownerAfterRecipientEdit.topFraction, ownerAfterRecipientEdit.bottomFraction,
               ownerAfterRecipientEdit.leftFraction, ownerAfterRecipientEdit.rightFraction]
              == [owner.topFraction, owner.bottomFraction, owner.leftFraction, owner.rightFraction],
              "Editing a recipient preserves the source owner's entire expanded crop")
        var unrelatedEdit = ScoreDetectionReview.initial(profile: pairProfile, analyses: [navigationPage],
            sourcePDFData: sourcePDF, rectifications: [])
        let unrelated = unrelatedEdit.plan.bands.first { $0.partID == "vln" && $0.systemIndex == 1 }!
        try unrelatedEdit.setCropEdges(for: unrelated.id, top: unrelated.topFraction * 800,
            bottom: unrelated.bottomFraction * 800)
        let ownerAfterUnrelatedEdit = unrelatedEdit.plan.bands.first { $0.id == owner.id }!
        check([ownerAfterUnrelatedEdit.topFraction, ownerAfterUnrelatedEdit.bottomFraction,
               ownerAfterUnrelatedEdit.leftFraction, ownerAfterUnrelatedEdit.rightFraction]
              == [owner.topFraction, owner.bottomFraction, owner.leftFraction, owner.rightFraction],
              "Editing an unrelated system preserves the source owner's entire expanded crop")
        try navigationReview.resetCropEdges(for: owner.id)
        let resetOwner = navigationReview.plan.bands.first { $0.id == owner.id }!
        check(resetOwner.bottomFraction >= 0.43 && resetOwner.sourceMarkings.isEmpty,
              "Resetting automatic owner cropping restores its complete printed instruction")
        let afterReset = navigationReview.plan.bands.first { $0.id == recipient.id }!
        check(afterReset.sourceMarkings == recipient.sourceMarkings
              && !afterReset.warnings.contains { $0.contains("repeat directions overlap") },
              "Replanning copied navigation is idempotent without false collision warnings")
        var recroppedOverride = ScoreSystemAssignment.pageOverride(page: navigationPage,
            pagePlan: navigationReview.plan.pages[0], existingOverride: nil)
        for s in recroppedOverride.systems.indices {
            for b in recroppedOverride.systems[s].bands.indices { recroppedOverride.systems[s].bands[b].rect = nil }
        }
        let recomputed = ScoreExtractionPlanner.plan(pages: [navigationPage], profile: pairProfile, overrides: [recroppedOverride])
        check(recomputed.bands.first { $0.id == owner.id }!.bottomFraction >= 0.43
              && recomputed.bands.first { $0.id == recipient.id }!.sourceMarkings == recipient.sourceMarkings,
              "Reviewed assignment recomputation retains original and copied directions")
        let document = PartsmithDocument(sourcePDFData: sourcePDF)
        check(document.addScoreParts(from: navigationReview) == 4, "Auto apply accepts valid navigation review")
        let applied = document.project.bands.flatMap(\.sourceMarkings)
        check(applied.count == 1 && applied[0].isBelow == true, "Auto apply persists navigation placement in the native project")
        let saved = try JSONDecoder().decode(ProjectData.self, from: JSONEncoder().encode(document.project))
        check(saved.bands.flatMap(\.sourceMarkings) == applied, "Native save/reopen retains direction placement")
        navigationOverride.systems[0].bands[0].sourceMarkingsBelow = [true, false]
        check(!ScoreExtractionPlanner.plan(pages: [navigationPage], profile: pairProfile, overrides: [navigationOverride]).canApply,
              "Mismatched position metadata fails before silently assigning the wrong side")
        print("PASS: \(checks) initial review, Keep Out, source metadata, exclusion/restoration, shared directions, global validation and cancellation checks")
    }
}
