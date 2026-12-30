import AppKit
import PDFKit
import SwiftUI

/// Exercises the actual document view offscreen, without bringing the app to the front.
@main @MainActor enum WindowLayoutTests {
    private struct Envelope: Decodable { let project: ProjectData }

    static func testRestoredFrames() {
        let visible = NSRect(x: -1280, y: 38, width: 1280, height: 722)
        let inside = NSRect(x: -1180, y: 100, width: 900, height: 600)
        let disconnected = NSRect(x: 2000, y: -600, width: 900, height: 600)
        let oversized = NSRect(x: -2200, y: 77, width: 1800, height: 1120)
        for (input, expected) in [
            (inside, inside),
            (oversized, visible),
            (disconnected, NSRect(x: -900, y: 38, width: 900, height: 600))
        ] {
            precondition(ScoreExtractionWindowController.constrainedFrame(input, in: visible) == expected)
        }
    }

    static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views)
    }

    static func checkLayout(_ window: NSWindow, preview: Bool) -> PDFView {
        let host = window.contentView!
        let deadline = Date().addingTimeInterval(15)
        var pdf: PDFView?
        repeat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
            pdf = views(in: host).compactMap { $0 as? PDFView }.first { $0.document != nil }
        } while pdf == nil && Date() < deadline
        guard let pdf else { fatalError("PDF failed to load") }
        let frame = host.convert(pdf.bounds, from: pdf)
        precondition(frame.width > 250 && frame.height > 200 && host.bounds.contains(frame), "Canvas clipped: \(frame)")

        // Check actual controls, including the two segments most prone to toolbar overflow.
        var required: Set<String> = ["New Part", "Combine Parts…", "Source", "Preview", "Show Title Block"]
        required.formUnion(preview ? ["Edit…", "Export PDF"] : ["Auto Extract", "Previous Page", "Next Page"])
        var queue: [Any] = [host]
        var seen = Set<ObjectIdentifier>()
        while !required.isEmpty, let next = queue.popLast() {
            let item = next as AnyObject
            guard !(item is PDFView), seen.insert(ObjectIdentifier(item)).inserted else { continue }
            let label = item.accessibilityLabel?() ?? item.accessibilityTitle?() ?? ""
            if required.remove(label) != nil {
                let box = window.convertFromScreen(item.accessibilityFrame?() ?? .zero)
                precondition(!box.isEmpty && NSRect(origin: .zero, size: window.frame.size).contains(box),
                             "\(label) clipped at \(window.frame.size): \(box)")
            }
            queue += item.accessibilityChildren?() ?? []
        }
        precondition(required.isEmpty, "Missing controls: \(required.sorted())")
        return pdf
    }

    static func main() throws {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        // Populate SwiftUI accessibility elements within this test process.
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        testRestoredFrames()
        print("PASS: restored windows fit within the visible screen")

        let folder = URL(fileURLWithPath: "output/pdf/full-score-sets/ave/Ave verum corpus, K. 618.partsmithproject")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let fixture = try decoder.decode(Envelope.self, from: Data(contentsOf: folder.appendingPathComponent("project.json")))
        let source = try Data(contentsOf: folder.appendingPathComponent("source.pdf"))
        let document = PartsmithDocument(project: fixture.project, sourcePDFData: source)
        let ids = fixture.project.parts.map(\.id)
        let name = "Soprano and Alto with extra rehearsal lyrics"
        document.updatePartName(ids[0], name: name)
        let duet = document.saveCombinedPart(name: name + " + Basso ed Organo with contrabass", memberIDs: [ids[0], ids[7]])!
        document.updatePartScale(duet, scale: 1.4)

        for (width, height) in [(1280, 800), (1280, 720), (1024, 680), (900, 600)] {
            document.canvasMode = .source
            document.selectPart(ids[0])
            let frame = NSRect(x: -10000, y: -10000, width: width, height: height)
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer {
                window.orderOut(nil)
                window.contentView = nil
            }
            let host = NSHostingView(rootView: DocumentRootView(document: document))
            host.sizingOptions = []
            window.contentView = host
            window.setFrame(frame, display: false)
            window.orderFront(nil)
            window.setFrame(frame, display: true)
            let sourcePDF = checkLayout(window, preview: false)
            let originalSize = sourcePDF.bounds.size
            sourcePDF.scaleFactor = 4
            let zoomed = checkLayout(window, preview: false)
            precondition(zoomed.bounds.size == originalSize && zoomed.scaleFactor == 4)
            document.selectPart(duet)
            let preview = checkLayout(window, preview: true)
            precondition(preview !== sourcePDF && window.frame.size == frame.size)
            print("PASS: \(width)×\(height) source, zoom and combined preview")
        }
    }
}
