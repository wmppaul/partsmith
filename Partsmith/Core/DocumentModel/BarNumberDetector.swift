import CoreGraphics
import Foundation
import PDFKit
import Vision

enum BarNumberDetector {
    struct Detection {
        var value: Int
        var confidence: Double
        var method: BarNumberDetectionMethod
    }

    static func detect(
        band: BandModel,
        systemBands: [BandModel],
        pdfDocument: PDFDocument,
        rectification: PageRectification?,
        sourcePageCache: SourcePageRenderCache
    ) -> Detection? {
        guard let page = pdfDocument.page(at: band.pageIndex),
              let bounds = sourcePageCache.pageBounds(for: band.pageIndex),
              bounds.width > 0, bounds.height > 0 else { return nil }
        // Generated rests have ordering anchors, not printed staff coordinates.
        // A bottom part must look in exactly the same place as the top part.
        let printed = (systemBands + [band]).filter {
            $0.pageIndex == band.pageIndex && $0.scoreSystemIndex == band.scoreSystemIndex && $0.generatedRest == nil
        }
        guard let first = printed.min(by: { $0.topFraction < $1.topFraction }) else { return nil }
        let top = first.cropRect(in: bounds)
        // PDF coordinates increase upwards. Include a small gap above the crop
        // for detached numbers. Never search the rest of this or the next system.
        let above = min(bounds.height * 0.01, top.height * 0.25)
        let below = min(bounds.height * 0.04, top.height * 0.75)
        let search = CGRect(x: bounds.minX, y: top.maxY - below,
            width: bounds.width * 0.16, height: above + below).intersection(bounds)
        guard !search.isEmpty else { return nil }

        // PDFKit selects by text range and can include distant text in musical
        // fonts. Check each line's position and let Vision handle invalid bounds.
        // After rectification the original PDF text positions no longer match.
        if rectification == nil, let selection = page.selection(for: search) {
            let values = Set(selection.selectionsByLine().compactMap { line -> Int? in
                let rect = line.bounds(for: page)
                guard !rect.isEmpty, rect.height <= search.height,
                      search.contains(CGPoint(x: rect.midX, y: rect.midY)),
                      let text = line.string else { return nil }
                return standaloneNumber(in: text)
            })
            guard values.count <= 1 else { return nil }
            if let value = values.first { return Detection(value: value, confidence: 0.99, method: .pdfText) }
        }

        guard let raster = sourcePageCache.imageForDetection(pageIndex: band.pageIndex, rectification: rectification)
        else { return nil }
        let sx = CGFloat(raster.image.width) / bounds.width
        let sy = CGFloat(raster.image.height) / bounds.height
        // CGImage crops have a top-left origin. A physical crop prevents digits
        // on other systems from competing, even if this system has no number.
        let pixels = CGRect(x: (search.minX - bounds.minX) * sx, y: (bounds.maxY - search.maxY) * sy,
            width: search.width * sx, height: search.height * sy).integral
        // Vision sometimes misses a lone digit when it nearly touches a crop
        // edge. Retry with more context, accepting centers in the same area.
        let context = CGRect(x: pixels.minX, y: pixels.minY - above * sy * 1.5,
            width: pixels.width * 1.65, height: pixels.height + above * sy * 1.5)
        let imageBounds = CGRect(x: 0, y: 0, width: raster.image.width, height: raster.image.height)
        for crop in [pixels, context.integral.intersection(imageBounds)] {
            guard let image = raster.image.cropping(to: crop) else { continue }
            let candidates = recognize(image, crop: crop, search: pixels)
            guard candidates.count <= 1 else { return nil }
            if let candidate = candidates.first {
                return Detection(value: candidate.key, confidence: candidate.value, method: .ocr)
            }
        }
        return nil
    }

    private static func recognize(_ image: CGImage, crop: CGRect, search: CGRect) -> [Int: Double] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return [:]
        }
        var candidates = [Int: Double]()
        for observation in request.results ?? [] {
            let box = observation.boundingBox
            let center = CGPoint(x: crop.minX + box.midX * crop.width, y: crop.minY + (1 - box.midY) * crop.height)
            guard search.contains(center), let text = observation.topCandidates(1).first, text.confidence >= 0.35,
                  let value = standaloneNumber(in: text.string) else { continue }
            candidates[value] = max(candidates[value] ?? 0, Double(text.confidence))
        }
        return candidates
    }

    /// Ignore numbers embedded in instrument names, time signatures and directions.
    private static func standaloneNumber(in text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]()"))
        guard trimmed.count <= 3, let number = Int(trimmed), (1...999).contains(number) else { return nil }
        return number
    }
}
