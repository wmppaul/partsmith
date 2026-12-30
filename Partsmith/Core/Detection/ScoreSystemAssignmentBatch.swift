import Foundation

/// A page-local checkpoint for Reset. The PDF and the analysis pixels are
/// shared by value. No source document changes until the user adds the parts.
struct ScoreKeepOutSnapshot {
    var page: ScorePageAnalysis
    var correction: ScorePageOverride?
    var assignments: [ScorePlannedBand]
    var binding: ScoreDirectionPageBinding?
    var retainedSystems: [Int: Int] = [:]
}

extension ScoreDetectionReview {
    enum KeepOutError: LocalizedError {
        case unavailablePage, invalidStaves
        var errorDescription: String? {
            switch self {
            case .unavailablePage: return "Choose a music page in the current review."
            case .invalidStaves: return "Choose detected staves on this page."
            }
        }
    }

    /// Supply the complete set of excluded source IDs. Trimming precedes both
    /// cadence checks and manual assignments. It never creates a silent part.
    mutating func setKeepOut(on pageIndex: Int, staffIDs: Set<Int>) throws {
        guard selectedPageIndices?.contains(pageIndex) != false,
              let index = analyses.firstIndex(where: { $0.pageIndex == pageIndex }),
              excludedPageReasons[pageIndex] == nil || analyses[index].untrimmedStaves != nil && analyses[index].staves.isEmpty
        else { throw KeepOutError.unavailablePage }
        let inventory = analyses[index].detectedStaves
        let ids = Set(inventory.map(\.id))
        guard !ids.isEmpty, ids.count == inventory.count, staffIDs.isSubset(of: ids) else {
            throw KeepOutError.invalidStaves
        }
        guard staffIDs != analyses[index].keptOutStaffIDs else { return }
        if beforeMovementTrim[pageIndex] == nil {
            beforeMovementTrim[pageIndex] = ScoreKeepOutSnapshot(page: analyses[index],
                correction: overrides.first { $0.pageIndex == pageIndex },
                assignments: plan.pages.first { $0.pageIndex == pageIndex }?.assignments ?? [],
                binding: directionBindings[pageIndex])
        }
        guard let original = beforeMovementTrim[pageIndex] else { throw KeepOutError.unavailablePage }
        let current = overrides.first { $0.pageIndex == pageIndex }
        overrides.removeAll { $0.pageIndex == pageIndex }
        excludedPageReasons.removeValue(forKey: pageIndex)
        directionBindings.removeValue(forKey: pageIndex)
        if staffIDs.isEmpty {
            analyses[index] = original.page
            if let correction = original.correction { overrides.append(correction) }
            directionBindings[pageIndex] = original.binding
            beforeMovementTrim.removeValue(forKey: pageIndex)
            replan()
            return
        }
        var page = original.page
        page.untrimmedStaves = inventory
        page.staves.removeAll { staffIDs.contains($0.id) }
        let kept = ids.subtracting(staffIDs)
        if kept.isEmpty {
            excludedPageReasons[pageIndex] = "All staves excluded with Keep Out."
        } else if var correction = current ?? original.correction {
            // Keep complete reviewed systems, including their crops, bar counts
            // and cues. Never transfer an omission or cue to a different staff.
            correction.systems = correction.systems.filter { system in
                let candidates = Set(system.bands.flatMap { $0.candidateIDs ?? [] })
                return !candidates.isEmpty && candidates.isSubset(of: kept)
            }
            // Expanding the range can bring back a previously reviewed
            // system. Recover it only if it does not overlap newer edits.
            if current != nil, let saved = original.correction {
                var occupied = Set(correction.systems.flatMap(\.bands).flatMap { $0.candidateIDs ?? [] })
                    .union(correction.ignoredCandidateIDs ?? [])
                for system in saved.systems {
                    let candidates = Set(system.bands.flatMap { $0.candidateIDs ?? [] })
                    guard !candidates.isEmpty, candidates.isSubset(of: kept), occupied.isDisjoint(with: candidates) else { continue }
                    correction.systems.append(system)
                    occupied.formUnion(candidates)
                }
                let top = Dictionary(uniqueKeysWithValues: inventory.map { ($0.id, $0.staffLineFractions.first ?? 0) })
                func firstLine(_ group: ScoreSystemOverride) -> Double {
                    group.bands.flatMap { $0.candidateIDs ?? [] }.compactMap { top[$0] }.min() ?? 1
                }
                correction.systems.sort { firstLine($0) < firstLine($1) }
            }
            for i in correction.systems.indices { correction.systems[i].systemIndex = i }
            correction.ignoredCandidateIDs?.removeAll { staffIDs.contains($0) }
            let accounted = Set(correction.systems.flatMap(\.bands).flatMap { $0.candidateIDs ?? [] })
                .union(correction.ignoredCandidateIDs ?? [])
            if !correction.systems.isEmpty && (accounted == kept || profile.requiresSystemAssignment == true) {
                overrides.append(correction)
            }
        }
        // Only copy labels and directions when their entire original system
        // still has exactly the same printed instrument ownership. A leading
        // cut can change the system number without changing that ownership.
        if page.sharedHeadings != nil || page.sharedNavigation != nil || page.sharedEndings != nil {
            page.sharedHeadings = nil
            page.sharedNavigation = nil
            let local = ScoreExtractionPlanner.plan(pages: [page], profile: profile,
                overrides: overrides.filter { $0.pageIndex == pageIndex })
            var retainedSystem: [Int: Int] = [:]
            for group in Dictionary(grouping: original.assignments, by: \.systemIndex).values {
                let printed = group.filter { !$0.candidateIDs.isEmpty }
                guard let first = printed.first,
                      let number = local.bands.first(where: { $0.candidateIDs == first.candidateIDs })?.systemIndex else { continue }
                let result = local.bands.filter { $0.systemIndex == number }
                guard group.count == result.count, group.allSatisfy({ old in
                    result.contains { $0.partID == old.partID && $0.kind == old.kind && $0.candidateIDs == old.candidateIDs }
                }) else { continue }
                for staff in printed.flatMap(\.candidateIDs) { retainedSystem[staff] = number }
            }
            beforeMovementTrim[pageIndex]?.retainedSystems = retainedSystem
            page.sharedNavigation = original.page.sharedNavigation?.filter { retainedSystem[$0.anchorStaffID] != nil }
            page.sharedHeadings = original.page.sharedHeadings?.compactMap { heading in
                guard let number = retainedSystem[heading.anchorStaffID] else { return nil }
                var updated = heading
                updated.recognitionBinding?.systemIndex = number
                return updated
            }
            // Capture against the new mapping, not the pre-cut plan. Including
            // automatic marks here matters when a later crop materializes them.
            let updated = ScoreExtractionPlanner.plan(pages: [page], profile: profile,
                overrides: overrides.filter { $0.pageIndex == pageIndex })
            if let target = plan.pages.firstIndex(where: { $0.pageIndex == pageIndex }),
               let provisional = updated.pages.first { plan.pages[target] = provisional }
            else if let provisional = updated.pages.first { plan.pages.append(provisional) }
        }
        analyses[index] = page
        replan()
    }
}

/// A user's choice of one printed system. Reusing its instrument layout never
/// reuses its measure count: silent time must be established for each system.
struct ScoreSystemAssignmentChoice: Equatable, Identifiable {
    var pageIndex: Int
    var systemIndex: Int
    var candidateIDs: [Int]
    var presentPartIDs: Set<String>
    var startBarNumber: Int?
    var barCount: Int?
    var staffCounts: [String: Int] = [:]

    var id: String { "\(pageIndex):\(systemIndex)" }
}

enum ScoreSystemAssignmentBatch {
    enum ApplyError: LocalizedError {
        case emptySelection, unavailablePage, duplicateSystem, overlappingStaves, existingAssignment, outOfOrder, cancelled

        var errorDescription: String? {
            switch self {
            case .emptySelection: return "Choose at least one matching system."
            case .unavailablePage: return "A selected page is excluded or no longer available. Find matching systems again."
            case .duplicateSystem: return "Two selected layouts refer to the same system. Choose one layout for each system."
            case .overlappingStaves: return "The selected systems share staves. Check the system boundaries before assigning them."
            case .existingAssignment: return "A selected system already has an assignment. Find matching systems again to preserve your edits."
            case .outOfOrder: return "The selected system numbers do not follow the printed score order. Check their boundaries before assigning them."
            case .cancelled: return "Layout assignment stopped. Existing assignments were kept."
            }
        }
    }

    /// Validate the whole selection before returning any mutation. Existing
    /// assignments, explicit crop edits, copies and omitted-part counts survive.
    static func applying(_ choices: [ScoreSystemAssignmentChoice], to review: ScoreDetectionReview,
                         isCancelled: () -> Bool = { false }) throws -> ScoreDetectionReview {
        guard !isCancelled() else { throw ApplyError.cancelled }
        guard !choices.isEmpty else { throw ApplyError.emptySelection }
        guard Set(choices.map(\.id)).count == choices.count else { throw ApplyError.duplicateSystem }
        var usedByPage: [Int: Set<Int>] = [:]
        let pages = Dictionary(grouping: review.analyses, by: \.pageIndex)
        for choice in choices {
            guard !isCancelled() else { throw ApplyError.cancelled }
            guard pages[choice.pageIndex]?.count == 1,
                  review.excludedPageReasons[choice.pageIndex] == nil,
                  review.selectedPageIndices?.contains(choice.pageIndex) != false else { throw ApplyError.unavailablePage }
            let selected = Set(choice.candidateIDs)
            guard (usedByPage[choice.pageIndex] ?? []).isDisjoint(with: selected) else { throw ApplyError.overlappingStaves }
            usedByPage[choice.pageIndex, default: []].formUnion(selected)
            let corrections = review.overrides.filter { $0.pageIndex == choice.pageIndex }
            guard corrections.count <= 1 else { throw ApplyError.existingAssignment }
            if let correction = corrections.first {
                guard correction.nonMusicReason == nil,
                      Set(correction.ignoredCandidateIDs ?? []).isDisjoint(with: selected),
                      !correction.systems.contains(where: { system in
                          (system.systemIndex == choice.systemIndex &&
                           (!system.bands.isEmpty || !(system.omittedParts ?? []).isEmpty || system.requiresAssignmentReview == true)) ||
                          !Set(system.bands.flatMap { $0.candidateIDs ?? [] }).isDisjoint(with: selected)
                      }) else { throw ApplyError.existingAssignment }
            } else if review.plan.bands.contains(where: {
                $0.pageIndex == choice.pageIndex &&
                    ($0.systemIndex == choice.systemIndex || !Set($0.candidateIDs).isDisjoint(with: selected))
            }) { throw ApplyError.existingAssignment }
        }

        var result = review
        for choice in choices.sorted(by: {
            $0.pageIndex == $1.pageIndex ? $0.systemIndex < $1.systemIndex : $0.pageIndex < $1.pageIndex
        }) {
            guard !isCancelled() else { throw ApplyError.cancelled }
            let page = pages[choice.pageIndex]![0]
            let correction = try ScoreSystemAssignment.assign(page: page, profile: review.profile,
                pagePlan: nil, existingOverride: result.overrides.first { $0.pageIndex == choice.pageIndex },
                systemIndex: choice.systemIndex, candidateIDs: choice.candidateIDs,
                presentPartIDs: choice.presentPartIDs, startBarNumber: choice.startBarNumber, barCount: choice.barCount,
                staffCounts: choice.staffCounts)
            result.overrides.removeAll { $0.pageIndex == choice.pageIndex }
            result.overrides.append(correction)
        }
        // Numeric staff IDs are identifiers, not positions. A disjoint choice
        // can still reorder music if its system number is wrong. Check all
        // existing and proposed groups together in the original page geometry.
        for pageIndex in usedByPage.keys {
            let ordered = pages[pageIndex]![0].staves.sorted {
                ($0.staffLineFractions.first ?? -1) < ($1.staffLineFractions.first ?? -1)
            }
            let positions = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.id, $0.offset) })
            let correction = result.overrides.first { $0.pageIndex == pageIndex }!
            var lastPosition = -1
            for system in correction.systems.sorted(by: { $0.systemIndex < $1.systemIndex }) {
                let music = system.bands.filter { ($0.kind ?? "music") == "music" }
                if music.isEmpty { continue }
                let ids = music.flatMap { $0.candidateIDs ?? [] }
                let indices = ids.compactMap { positions[$0] }
                guard !indices.isEmpty, indices.count == ids.count,
                      music.allSatisfy({ !($0.candidateIDs ?? []).isEmpty }) else { throw ApplyError.existingAssignment }
                guard indices.min()! > lastPosition else { throw ApplyError.outOfOrder }
                lastPosition = indices.max()!
            }
        }
        result.replan()
        guard !isCancelled() else { throw ApplyError.cancelled }
        return result
    }
}
