import AppKit
import PDFKit

@main enum CombinedPartTests {
    private struct Envelope: Codable { var project: ProjectData }
    private static let output = URL(fileURLWithPath: ".build/combined-parts-tests")
    private static var checks = 0

    private static func check(_ condition: Bool, _ message: String) {
        guard condition else { fatalError(message) }
        checks += 1
    }

    private static func open(_ path: String) throws -> PartsmithDocument {
        let folder = URL(fileURLWithPath: path)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let project = try decoder.decode(Envelope.self, from: Data(contentsOf: folder.appendingPathComponent("project.json"))).project
        let source = try Data(contentsOf: folder.appendingPathComponent("source.pdf"))
        return PartsmithDocument(project: project, sourcePDFData: source)
    }

    private static func plan(_ project: ProjectData, _ id: UUID) throws -> PartRenderPlan {
        try PartLayoutEngine.makePlan(project: project, pageBoundsProvider: { _ in
            CGRect(x: 37, y: -17, width: 600, height: 800)
        }, partID: id)
    }

    private static func transaction<T>(_ undo: UndoManager, _ edit: () -> T) -> T {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        return edit()
    }

    private static func lifecycle(_ d: PartsmithDocument) throws -> UUID {
        let original = d.project
        let ids = original.parts.map(\.id)
        let undo = UndoManager()
        undo.groupsByEvent = false
        d.undoManager = undo
        defer { d.undoManager = nil }
        check(original.combinedParts.isEmpty, "An older project opens with only its individual parts")
        let members = [ids[0], ids[7]]
        d.selectBand(original.bands[0].id)
        let duet = transaction(undo) { d.saveCombinedPart(name: "Voice + Bass", memberIDs: members) }!
        check(d.canvasMode == .preview && d.selectedPartID == duet && d.selectedBandID == nil,
              "Creating a combination opens Preview without a stale editable source selection")
        d.canvasMode = .source
        check(members.contains(d.selectedPartID!), "Going back to Source selects an editable instrument")
        d.selectPart(duet)
        check(d.canvasMode == .preview && d.selectedPartID == duet, "Selecting a saved combination returns to Preview")
        let saved = d.project
        check(saved.parts == original.parts && saved.bands == original.bands,
              "Creating a combined part leaves source instruments and all original crops untouched")
        undo.undo()
        check(d.project == original && d.selectedPartID != duet, "Undo removes the combination and clears its selection")
        undo.redo()
        check(d.project == saved, "Redo restores the linked output")

        for invalid in [[ids[0]], [ids[0], ids[0]], [ids[0], UUID()], [ids[0], duet]] {
            check(transaction(undo) { d.saveCombinedPart(name: "Invalid", memberIDs: invalid) } == nil && d.project == saved,
                  "A missing, duplicate or nested instrument cannot create a broken output")
        }
        for name in [" ", "Soprano", " voice + bass "] {
            check(transaction(undo) { d.saveCombinedPart(name: name, memberIDs: members) } == nil && d.project == saved,
                  "Empty names and collisions with other outputs are rejected")
        }
        transaction(undo) { d.setPartLayoutOverride(duet, enabled: true) }
        transaction(undo) { d.updatePartGap(duet, gap: 70) }
        check(try plan(d.project, duet).part.layoutSettings.interSystemGap == 70 &&
              d.project.projectSettings == saved.projectSettings && d.project.parts == original.parts,
              "A local combined output layout leaves every source part unchanged")
        undo.undo()
        undo.undo()
        let edited = transaction(undo) { d.saveCombinedPart(id: duet, name: "Trio", memberIDs: [ids[0], ids[4], ids[7]]) }
        check(edited == duet && d.project.combinedParts.count == 1 && d.project.combinedParts[0].memberIDs == [ids[0], ids[4], ids[7]],
              "Changing members edits the existing output in place")
        transaction(undo) { d.deletePart(ids[4]) }
        check(d.project.combinedParts[0].memberIDs == members, "Deleting one member of a trio leaves the remaining pair")
        undo.undo()
        undo.undo()
        check(d.project == saved, "Undoing member deletion and editing restores all links")
        transaction(undo) { d.deletePart(ids[0]) }
        check(d.project.combinedParts.isEmpty, "Deleting one member of a pair removes the invalid combination")
        undo.undo()
        transaction(undo) { d.deletePart(duet) }
        check(d.project.combinedParts.isEmpty && d.project.parts == original.parts && d.project.bands == original.bands,
              "Deleting just the combined output preserves the original score")
        undo.undo()
        check(d.project == saved, "One Undo restores the combined output")
        return duet
    }

    private static func names(_ project: ProjectData, _ duet: UUID) throws {
        // Exercise opt-in settings on a separate copy. The example project and PDFs
        // below intentionally retain both defaults.
        var p = project
        p.projectSettings.showPartNameInHeader = true
        p.projectSettings.defaultTitleText = ""
        p.projectSettings.headerDisplayMode = .typed
        let members = p.combinedParts[0].memberIDs
        let solo = try plan(p, members[0])
        let plain = try plan(p, duet)
        let margins = p.projectSettings.margins
        check(!plain.showsPartNameInHeader && plain.partNameRect == nil && plain.resolvedTitle.isEmpty,
              "An untitled combined output never adds its filename as a header or title by default")
        let rightEdge = Double(plain.pageSize.width) - Double(margins.trailing)
        let placements = plain.pages.flatMap(\.placements)
        check(placements.allSatisfy { row in
            let left = Double(row.destinationRect.minX) - Double(margins.leading)
            let right = Double(row.destinationRect.maxX) - rightEdge
            return row.instrumentLabel == nil && row.instrumentLabelRect == nil &&
                abs(left) < 0.00001 && abs(right) < 0.00001
        }, "Default combined staves have no labels and use the full width between the margins")
        check(solo.showsPartNameInHeader && solo.partNameRect != nil,
              "The individual part keeps its project-level page header")

        let d = PartsmithDocument(project: p)
        let undo = UndoManager()
        undo.groupsByEvent = false
        d.undoManager = undo
        transaction(undo) { d.updateCombinedPartHeader(duet, enabled: true) }
        let header = try plan(d.project, duet)
        check(header.showsPartNameInHeader && header.partNameRect != nil &&
              header.pages.flatMap(\.placements).allSatisfy { $0.instrumentLabel == nil && $0.instrumentLabelRect == nil },
              "The combined page header can be enabled without instrument names")
        transaction(undo) { d.updateCombinedInstrumentNames(duet, enabled: true) }
        let labeled = try plan(d.project, duet)
        let top = p.sortedBands(for: members[0])
        check(labeled.pages.flatMap(\.placements).allSatisfy { row in
            guard let label = row.instrumentLabelRect else { return false }
            return label.maxX < row.destinationRect.minX && label.minX >= 0 &&
                row.instrumentLabel == (top.contains { $0.id == row.bandID } ? "Soprano" : "Basso ed Organo")
        }, "The optional gutter labels each instrument without covering its music")
        transaction(undo) { d.updateCombinedPartHeader(duet, enabled: false) }
        let namesOnly = try plan(d.project, duet)
        check(namesOnly.partNameRect == nil && namesOnly.pages[0].placements[0].instrumentLabel == "Soprano",
              "Turning off the combined page header leaves instrument labels in place")
        undo.undo()
        let edited = transaction(undo) { d.saveCombinedPart(id: duet, name: "Trio", memberIDs: members + [p.parts[4].id]) }
        let reopened = try JSONDecoder().decode(ProjectData.self, from: JSONEncoder().encode(d.project))
        let result = try plan(reopened, duet)
        check(edited == duet && result.part.name == "Trio" && result.showsPartNameInHeader &&
              result.pages[0].placements.prefix(3).compactMap(\.instrumentLabel) == ["Soprano", "Basso ed Organo", "Violino I"],
              "Editing membership and saving and reopening keep both name settings")
        check(d.project.parts == p.parts && d.project.projectSettings == p.projectSettings,
              "Neither combined name setting changes the original instruments or project defaults")
        undo.undo()
        undo.undo()
        check(d.project.combinedParts[0].output.layoutSettings.showPartNameLabel && !d.project.combinedParts[0].showInstrumentNames,
              "Undo restores the header-only state independently")
        undo.undo()
        check(d.project == p, "Undo restores both combined name defaults")
    }

    private static func grouping(_ project: ProjectData, _ duet: UUID) throws {
        let members = project.combinedParts[0].memberIDs
        let top = project.sortedBands(for: members[0])
        let bottom = project.sortedBands(for: members[1])
        let pairs = zip(top, bottom).map { [$0.id, $1.id] }
        var p = project
        p.bands.reverse()
        let legacy = try plan(p, duet)
        check(legacy.pages.flatMap(\.placements).map(\.bandID) == pairs.flatMap { $0 },
              "Manual bands use score order within each page regardless of insertion order")
        check(legacy.pages[0].placements.prefix(2).map(\.editorialLabel) == ["Adagio", ""],
              "Shared opening tempo appears once per combined system")
        p.bands[p.bands.firstIndex { $0.id == top[0].id }!].excluded = true
        let excluded = try plan(p, duet)
        check(excluded.pages.flatMap(\.placements).map(\.bandID) == pairs.flatMap { $0 }.filter { $0 != top[0].id },
              "Excluding one strip never advances the remaining instruments a system")
        p.bands.removeAll { $0.id == top[0].id || $0.id == bottom[2].id }
        do {
            _ = try plan(p, duet)
            fatalError("Equal total counts cannot justify pairing unequal manual systems across pages")
        } catch {
            check(!error.localizedDescription.isEmpty, "Ambiguous manual page counts have an actionable error")
        }

        p = project
        for i in p.bands.indices {
            let id = p.bands[i].id
            if let index = pairs.firstIndex(where: { $0.contains(id) }) {
                p.bands[i].sourceSystemIndex = index % 2
            }
        }
        // Deliberately displace a crop above the preceding system. Physical bounds
        // no longer establish identity once Auto has assigned system indices.
        let second = p.bands.firstIndex { $0.id == bottom[1].id }!
        p.bands[second].topFraction = 0.01
        p.bands[second].bottomFraction = 0.08
        p.bands[second].pageBreakBefore = true
        let indexed = try plan(p, duet)
        check(indexed.pages.flatMap(\.placements).map(\.bandID) == pairs.flatMap { $0 },
              "Auto system indices are page-local and take precedence over crop location")
        check(indexed.pages[0].placements.map(\.bandID) == pairs[0] && indexed.pages[1].placements.first?.bandID == top[1].id,
              "A break before the lower instrument starts the complete system on the next page")
        for page in indexed.pages {
            let ids = Set(page.placements.map(\.bandID))
            check(pairs.allSatisfy { ids.contains($0[0]) == ids.contains($0[1]) }, "Pagination keeps each pair together")
        }
        var missing = p
        missing.bands.removeAll { $0.id == top[0].id }
        let incomplete = try plan(missing, duet)
        check(incomplete.pages.first?.placements.map(\.bandID) == [bottom[0].id] &&
              incomplete.pages.dropFirst().first?.placements.prefix(2).map(\.bandID) == pairs[1],
              "A missing indexed row leaves its partner in the right system")
        p.bands[second].sourceSystemIndex = 0
        check(p.combinationIssue(memberIDs: members) != nil, "Duplicate indices on a page cannot assign two rows to one instrument")
        var empty = project
        for i in empty.bands.indices where empty.bands[i].partID == members[1] { empty.bands[i].excluded = true }
        check(empty.combinationIssue(memberIDs: members) != nil, "An entirely excluded member cannot silently disappear")
    }

    private static func oversizedSystem(_ project: ProjectData, _ duet: UUID) throws {
        var p = project
        p.combinedParts[0].memberIDs = p.parts.map(\.id)
        p.combinedParts[0].showInstrumentNames = true
        p.bands = p.parts.map { project.sortedBands(for: $0.id)[0] }
        for i in p.bands.indices {
            p.bands[i].topFraction = 0.1
            p.bands[i].bottomFraction = 0.6
            p.bands[i].leftFraction = Double(i) * 0.01
        }
        let rendered = try plan(p, duet)
        let rows = rendered.pages[0].placements
        check(rendered.pages.count == 1 && rows.count == 8, "An oversized ensemble fits on a single page")
        let first = rows[0]
        let scale = first.destinationRect.width / first.sourceRect.width
        check(rows.allSatisfy { row in
            // Compare the horizontal position of a common source barline across different left trims.
            let barline = row.destinationRect.minX + (300 - row.sourceRect.minX) * scale
            let reference = first.destinationRect.minX + (300 - first.sourceRect.minX) * scale
            return abs(row.destinationRect.height / row.sourceRect.height - scale) < 0.00001 &&
                abs(row.destinationRect.width / row.sourceRect.width - scale) < 0.00001 &&
                abs(barline - reference) < 0.00001 && row.destinationRect.minY >= p.projectSettings.margins.bottom - 0.00001
        }, "Oversized members shrink uniformly, preserving barline alignment and bottom margins")
        check(zip(rows, rows.dropFirst()).allSatisfy { $0.destinationRect.minY > $1.destinationRect.maxY },
              "Adjacent ensemble staves never overlap")
        for i in p.bands.indices {
            p.bands[i].bottomFraction = 0.102
            p.bands[i].sourceSystemIndex = 0
            p.bands[i].barNumberMode = .manual
            p.bands[i].barNumberValue = 123
        }
        p.bands[0].generatedRest = BandGeneratedRest(barCount: 5, startBarNumber: 123, sourceSystemIndex: 0)
        let tiny = try plan(p, duet).pages[0].placements
        let names = tiny.compactMap(\.instrumentLabelRect)
        check(names.count == 8 && zip(names, names.dropFirst()).allSatisfy { $0.minY > $1.maxY },
              "Short crops reserve a readable row for each instrument label")
        check(tiny.allSatisfy {
            guard let name = $0.instrumentLabelRect, let number = $0.barNumberRect else { return false }
            return number.minX >= 0 && number.maxX < name.minX && name.maxX < $0.destinationRect.minX
        }, "Bar numbers stay clear of instrument names and music, including on inserted rests")
    }

    private static func pixels(_ page: PDFPage) -> Data {
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(bounds.width), height = Int(bounds.height)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.drawPDFPage(page.pageRef!)
        return Data(bytes: context.data!, count: width * height * 4)
    }

    private static func roundTrip(_ d: PartsmithDocument, _ duet: UUID) throws {
        let ids = d.project.parts.map(\.id)
        let violin = d.saveCombinedPart(name: "Violin + Bass", memberIDs: [ids[4], ids[7]])!
        let snap = try d.snapshot(contentType: .partsmithProject)
        let bundle = output.appendingPathComponent("Ave.partsmithproject")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Envelope(project: snap.project)).write(to: bundle.appendingPathComponent("project.json"))
        try snap.sourcePDFData!.write(to: bundle.appendingPathComponent("source.pdf"))
        let reopened = try open(bundle.path)
        check(reopened.project.combinedParts.map(\.id) == [duet, violin] &&
              reopened.project.combinedParts.map(\.memberIDs) == [[ids[0], ids[7]], [ids[4], ids[7]]],
              "Reopening preserves multiple named outputs sharing one instrument")

        let source = reopened.sourcePDFData!
        func snapshot(_ id: UUID) -> PartPreviewSnapshot {
            PartPreviewSnapshot(partID: id, project: reopened.project, sourcePDFData: source)
        }
        let voiceBefore = snapshot(duet), violinBefore = snapshot(violin)
        let bass = reopened.project.sortedBands(for: ids[7])[0]
        reopened.updateBand(bass.id, topFraction: bass.topFraction - 0.005, bottomFraction: bass.bottomFraction)
        let updated = snapshot(duet)
        check(updated != voiceBefore && snapshot(violin) != violinBefore, "Editing the shared bass crop updates both previews")
        let renderer = PartPreviewRenderer()
        renderer.update(voiceBefore)
        renderer.update(updated)
        let deadline = Date().addingTimeInterval(30)
        while renderer.isRendering && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check(renderer.renderedSnapshot == updated && renderer.errorMessage == nil, "Preview publishes the latest combined output")
        let preview = renderer.pdfDocument!
        // A fresh destination prevents a previous run from masking missing exports.
        let folder = output.appendingPathComponent("exports-\(UUID())")
        try PartPDFExporter.exportAll(document: reopened, to: folder)
        print("Ave exports: \(folder.path)")
        for part in reopened.project.parts {
            let file = folder.appendingPathComponent(part.name + ".pdf")
            check((PDFDocument(url: file)?.pageCount ?? 0) > 0, "Export All retains \(part.name)")
        }
        let exported = PDFDocument(url: folder.appendingPathComponent("Voice + Bass.pdf"))!
        check(exported.pageCount > 0 && exported.pageCount == preview.pageCount &&
              (0..<preview.pageCount).allSatisfy { pixels(preview.page(at: $0)!) == pixels(exported.page(at: $0)!) },
              "Export All matches the rendered combined preview on every page")
        check((PDFDocument(url: folder.appendingPathComponent("Violin + Bass.pdf"))?.pageCount ?? 0) > 0,
              "Export All includes both requested combinations")
    }

    private static func rests() throws {
        let d = try open("output/pdf/mozart-rests-2026-10-04/Mozart-K488-opening-39-bars.partsmithproject")
        let piano = d.project.parts[4].id, violin = d.project.parts[5].id
        let group = d.saveCombinedPart(name: "Piano + Violin", memberIDs: [violin, piano])!
        let rendered = try PartPDFExporter.renderResult(for: group, project: d.project, sourcePDFData: d.sourcePDFData!)
        let rows = rendered.renderPlan.pages.flatMap(\.placements)
        let instruments = rows.map { d.band(withID: $0.bandID)!.partID }
        check(instruments == Array(repeating: [violin, piano], count: 8).flatMap { $0 },
              "Member order is honored in each Mozart system, including inserted piano rests")
        check(rows.compactMap(\.restBarCount) == [5, 5, 6, 5, 4, 4, 5, 5] && rows[1].restSourcePlacement != nil,
              "Opening piano clefs and per-system rest counts remain aligned with the playing violin")
        let pianoRows = try plan(d.project, piano).pages.flatMap(\.placements)
        check(pianoRows.count == 1 && pianoRows[0].restBarCount == 39, "Standalone piano still joins all 39 bars of rest")
        try rendered.data.write(to: output.appendingPathComponent("Piano + Violin.pdf"))
    }

    private static func scannedQuartet() throws {
        let document = try open("output/pdf/auto-qc-2026-10-04/brahms-quartet-93521-reviewed-trims/Brahms — String Quartet No.3, Op.67.partsmithproject")
        let ids = document.project.parts.map(\.id)
        let duet = document.saveCombinedPart(name: "Violin I + Cello", memberIDs: [ids[0], ids[3]])!
        let result = try PartPDFExporter.renderResult(for: duet, project: document.project, sourcePDFData: document.sourcePDFData!)
        let pages = result.renderPlan.pages
        let violin = document.outputBands(for: ids[0])
        let cello = document.outputBands(for: ids[3])
        let pairs = zip(violin, cello).flatMap { [$0.id, $1.id] }
        check(violin.count == 151 && cello.count == 151 && pages.flatMap(\.placements).map(\.bandID) == pairs,
              "The scanned Brahms duet retains all 151 systems in order")
        check(pages.allSatisfy { !$0.placements.isEmpty && $0.placements.count.isMultiple(of: 2) },
              "A page turn never separates the two Brahms players")
        try result.data.write(to: output.appendingPathComponent("Violin I + Cello.pdf"))
    }

    static func main() throws {
        let document = try open("output/pdf/full-score-sets/ave/Ave verum corpus, K. 618.partsmithproject")
        let duet = try lifecycle(document)
        try names(document.project, duet)
        try grouping(document.project, duet)
        try oversizedSystem(document.project, duet)
        try roundTrip(document, duet)
        try rests()
        try scannedQuartet()
        print("PASS: \(checks) combined part checks")
    }
}
