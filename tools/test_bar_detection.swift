import AppKit
import PDFKit

@main
enum BarDetectionTests {
    static var checks = 0
    static func check(_ ok: Bool, _ message: String) {
        precondition(ok, message)
        checks += 1
    }

    static func band(_ system: Int, _ top: Double, _ height: Double = 0.055) -> BandModel {
        BandModel(id: UUID(), pageIndex: 0, partID: UUID(), topFraction: top, bottomFraction: top + height,
            leftFraction: 0, rightFraction: 0, excluded: false, createdAt: .now, sourceSystemIndex: system)
    }

    static func fixture(missing: Bool = false) -> PDFDocument {
        var bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
        let data = NSMutableData()
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &bounds, nil)!
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (i, number) in [7, 13, 19].enumerated() {
            let y = CGFloat(570 - 120 * i)
            if !(missing && i == 1) {
                (String(number) as NSString).draw(at: CGPoint(x: 50, y: y),
                    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.black])
            }
            for staff in [0, 55] {
                for line in 0..<5 {
                    context.fill(CGRect(x: 43, y: y - CGFloat(staff + line * 4 + 6), width: 518, height: 0.65))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage(); context.closePDF()
        return PDFDocument(data: data as Data)!
    }

    static func rasterized(_ pdf: PDFDocument) -> PDFDocument {
        let cache = SourcePageRenderCache(pdfDocument: pdf, rasterScale: 3)
        let raster = cache.imageForDetection(pageIndex: 0, rectification: nil)!
        var bounds = raster.pageBounds
        let data = NSMutableData()
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &bounds, nil)!
        context.beginPDFPage(nil)
        context.draw(raster.image, in: bounds)
        context.endPDFPage(); context.closePDF()
        return PDFDocument(data: data as Data)!
    }

    static func main() {
        setbuf(stdout, nil)
        var results: [String] = []
        for missing in [false, true] {
            let pdf = fixture(missing: missing)
            for (doc, method) in [(pdf, BarNumberDetectionMethod.pdfText), (rasterized(pdf), .ocr)] {
                let cache = SourcePageRenderCache(pdfDocument: doc)
                let systems = (0..<3).map { i -> [BandModel] in
                    let y = Double(580 - 120 * i)
                    var rest = band(i, 0.01)
                    rest.generatedRest = BandGeneratedRest(barCount: 6, startBarNumber: nil, sourceSystemIndex: i)
                    rest.sourceSystemIndex = nil
                    return [rest, band(i, 1 - y / 800), band(i, 1 - (y - 55) / 800)]
                }
                for (index, system) in systems.enumerated() {
                    let expected = missing && index == 1 ? nil : [7, 13, 19][index]
                    let result = BarNumberDetector.detect(band: system[2], systemBands: systems.flatMap { $0 },
                        pdfDocument: doc, rectification: nil, sourcePageCache: cache)
                    print(method, "expected", expected as Any, "found", result as Any)
                    if result?.value != expected || (expected != nil && result?.method != method) {
                        results.append("Incorrect bar number or detection path for \(method), system \(index)")
                    }
                    checks += 1
                }
                check(BarNumberDetector.detect(band: systems[1][0], systemBands: [systems[1][0]],
                    pdfDocument: doc, rectification: nil, sourcePageCache: cache) == nil,
                    "A generated rest alone has no printed measure number to detect")
            }
        }
        let mozart = PDFDocument(url: URL(fileURLWithPath: "Tests/extraction/sources/mozart-k488-page-17.pdf"))!
        let cache = SourcePageRenderCache(pdfDocument: mozart)
        let raster = cache.imageForDetection(pageIndex: 0, rectification: nil)!
        let analysis = NativeScorePageAnalyzer.analyze(pageIndex: 0, image: raster.image,
            pageWidth: raster.pageBounds.width, pageHeight: raster.pageBounds.height, isCancelled: { false })
        check(analysis.staves.count == 18, "Expected the three systems in the reviewed Mozart excerpt")
        for (i, start) in [0, 6, 8].enumerated() {
            let staff = analysis.staves[start]
            let b = band(i, staff.staffLineFractions[0] - 0.018)
            let result = BarNumberDetector.detect(band: b, systemBands: [b], pdfDocument: mozart,
                rectification: nil, sourcePageCache: cache)
            let expected = [144, 150, 153][i]
            print("Mozart", expected, result as Any)
            if result?.value != expected { results.append("Mozart expected \(expected)") }
            checks += 1
        }
        precondition(results.isEmpty, results.joined(separator: "\n"))
        print("PASS: \(checks) bar detection checks")
    }
}
