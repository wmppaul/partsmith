// Compile with the same core sources as test_scale_exports.swift.
import AppKit
import PDFKit

@main enum NumberAlignmentTests {
    static func main() throws {
        let output = URL(fileURLWithPath: ".build/number-alignment")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let source = try Data(contentsOf: URL(fileURLWithPath:
            "sample_scores/medium_skewed/05_brahms_string_quartet_no3_op67_imslp_09200.pdf"))
        let pdf = PDFDocument(data: source)!
        let analyses = [0, 1].map { index -> ScorePageAnalysis in
            let page = pdf.page(at: index)!
            let bounds = page.bounds(for: .mediaBox)
            return NativeScorePageAnalyzer.analyze(pageIndex: index, image: NativeScorePageAnalyzer.render(page)!,
                pageWidth: bounds.width, pageHeight: bounds.height)
        }
        let profile = try JSONDecoder().decode(ScoreExtractionProfile.self,
            from: Data(contentsOf: URL(fileURLWithPath: "Tests/full_scores/quartet-compact-profile.json")))
        let review = ScoreDetectionReview.initial(profile: profile, analyses: analyses, selectedPageIndices: [0, 1],
            sourcePDFData: source, rectifications: [])
        let doc = PartsmithDocument(sourcePDFData: source)
        doc.project.pageCount = pdf.pageCount
        precondition(doc.addScoreParts(from: review) != nil)
        var project = doc.project
        let part = project.parts[0]
        let numbers = [nil, 7, 13, 19, 123, 149, 155, 161, 167, 173]
        let originals = project.sortedBands(for: part.id)
        precondition(originals.count >= 5 && originals.count <= numbers.count)
        for (i, band) in originals.enumerated() {
            let index = project.bands.firstIndex { $0.id == band.id }!
            project.bands[index].barNumberMode = .manual
            project.bands[index].barNumberValue = numbers[i]
            project.bands[index].leftFraction = Double(i % 3) * 0.01
            project.bands[index].rightFraction = Double(i % 2) * 0.01
        }
        project.projectSettings.defaultTitleText = "Brahms — alignment test"
        project.projectSettings.defaultComposerText = "Sample bar numbers"
        for margin in [18.0, 0, 48] {
            project.projectSettings.margins.leading = margin
            project.projectSettings.margins.trailing = margin
            let result = try PartPDFExporter.renderResult(for: part.id, project: project, sourcePDFData: source)
            let rows = result.renderPlan.pages.flatMap(\.placements)
            precondition(rows.count == originals.count && rows[0].barNumberRect == nil)
            let column = rows[1].barNumberRect!
            precondition(column.minX >= 8 && column.width >= 21)
            func mapped(_ row: BandPlacement, _ sourceX: Double) -> Double {
                row.destinationRect.minX + (sourceX - row.sourceRect.minX) * row.destinationRect.width / row.sourceRect.width
            }
            for row in rows.dropFirst() {
                let label = row.barNumberRect!
                precondition(label.maxX == column.maxX && label.width == column.width)
                let band = originals.first { $0.id == row.bandID }!
                let owner = review.plan.bands.first { $0.partID == profile.parts[0].id && $0.pageIndex == band.pageIndex
                    && $0.systemIndex == band.scoreSystemIndex }!
                let staff = analyses[band.pageIndex].staves.first { $0.id == owner.candidateIDs[0] }!
                let expected = row.destinationRect.maxY - (staff.staffLineFractions[2] - band.topFraction)
                    / (band.bottomFraction - band.topFraction) * row.destinationRect.height
                precondition(abs(label.midY - expected) < 0.5 && label.maxX + 4 <= row.destinationRect.minX + 0.001)
                for x in [60.0, 400.0] {
                    precondition(abs(mapped(row, x) - mapped(rows[0], x)) < 0.001)
                }
            }
            if margin == 18 {
                try result.data.write(to: output.appendingPathComponent("Brahms.pdf"))
                let exported = PDFDocument(data: result.data)!
                let image = NativeScorePageAnalyzer.render(exported.page(at: 0)!, maximumWidth: 1100)!
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
                    .write(to: output.appendingPathComponent("Brahms.png"))
                print("Number column \(column.minX)–\(column.maxX), source x=60 maps to \(mapped(rows[0], 60))")
            }
        }
        print("PASS: \(originals.count) real Brahms strips at three margin sizes")
    }
}
