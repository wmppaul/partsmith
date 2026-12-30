import AppKit
import SwiftUI

/// Exercises the production combination editor in a private, inactive test window.
@main @MainActor enum CombinedPartUITests {
    private struct Envelope: Decodable { var project: ProjectData }

    static func check(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        print("PASS: \(message)")
    }

    static func pump() {
        let end = Date().addingTimeInterval(0.2)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    static func value(_ object: NSObject, _ name: String) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    static func elements(_ root: NSObject) -> [NSObject] {
        var queue: [Any] = [root], result = [NSObject](), seen = Set<ObjectIdentifier>()
        while !queue.isEmpty {
            let object = queue.removeFirst() as AnyObject
            guard seen.insert(ObjectIdentifier(object)).inserted, let element = object as? NSObject else { continue }
            result.append(element)
            queue += value(element, "accessibilityChildren") as? [Any] ?? []
        }
        return result
    }
    static func label(_ object: NSObject) -> String {
        (value(object, "accessibilityLabel") as? String) ?? (value(object, "accessibilityTitle") as? String) ?? ""
    }
    static func find(_ root: NSObject, _ name: String) -> NSObject? {
        elements(root).first { label($0) == name || value($0, "accessibilityValue") as? String == name }
    }
    static func press(_ element: NSObject?) {
        guard let element else { fatalError("Missing action") }
        let selector = NSSelectorFromString("accessibilityPerformPress")
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        precondition(element.responds(to: selector))
        precondition(unsafeBitCast(element.method(for: selector), to: Press.self)(element, selector), "AX action failed: \(label(element))")
    }
    static func setText(_ field: NSObject, _ text: String) {
        let selector = NSSelectorFromString("setAccessibilityValue:")
        precondition(field.responds(to: selector))
        typealias SetValue = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        unsafeBitCast(field.method(for: selector), to: SetValue.self)(field, selector, text as NSString)
        if let native = (field as? NSTextField) ?? ((field as? NSCell)?.controlView as? NSTextField) {
            native.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: native))
        }
    }

    static func controls(_ host: NSView, role: String) -> [NSObject] {
        elements(host).filter { value($0, "accessibilityRole") as? String == role }
    }

    static func nameField(_ host: NSView) -> NSObject {
        guard let field = controls(host, role: "AXTextField").first else { fatalError("Missing part name field") }
        return field
    }

    static func selectSegment(_ option: String, in title: String, on host: NSView) {
        guard let cell = find(host, title) as? NSSegmentedCell,
              let picker = cell.controlView as? NSSegmentedControl, let action = picker.action,
              let index = (0..<picker.segmentCount).first(where: { picker.label(forSegment: $0) == option })
        else { fatalError("Missing \(title) segment for \(option)") }
        picker.selectedSegment = index
        precondition(picker.sendAction(action, to: picker.target))
        pump()
    }

    static func testSystemBarNumbers(_ window: NSWindow, fixture: ProjectData, source: Data) {
        // The tracked Ave predates Auto Extract's page-local system IDs.
        var project = fixture
        let count = project.parts.count
        for index in project.bands.indices {
            let page = project.bands[index].pageIndex
            let first = project.bands.firstIndex { $0.pageIndex == page }!
            project.bands[index].sourceSystemIndex = (index - first) / count
        }
        project.bands[2].generatedRest = BandGeneratedRest(barCount: 5, sourceSystemIndex: 0)
        project.bands[3].excluded = true
        let document = PartsmithDocument(project: project, sourcePDFData: source)
        let inspector = NSHostingView(rootView: InspectorView(document: document))
        inspector.sizingOptions = []
        window.contentView = inspector

        func selectManual(_ band: BandModel) -> NSObject {
            document.selectBand(band.id)
            pump()
            selectSegment("Manual", in: "Bar Number Mode", on: inspector)
            guard let field = controls(inspector, role: "AXTextField").first(where: {
                value($0, "accessibilityPlaceholderValue") as? String == "Bar number"
            }) else { fatalError("Missing manual bar number field") }
            return field
        }

        setText(selectManual(project.bands[0]), "13")
        pump()
        check(document.selectedBand?.displayedBarNumber == 13, "Manual entry sets the first instrument to bar 13")
        let peer = selectManual(project.bands[1])
        check(value(peer, "accessibilityValue") as? String == "13" && document.selectedBand?.displayedBarNumber == 13,
              "Manual prefills bar 13 for another instrument in this system")
        check(document.project.bands[2...].elementsEqual(project.bands[2...]), "Prefill leaves other bands unchanged")
        press(find(inspector, "Apply to Whole System"))
        pump()
        let bands = document.project.bands
        check(bands.prefix(count).filter { !$0.excluded }.allSatisfy {
            $0.barNumberMode == .manual && $0.displayedBarNumber == 13
        } && bands[2].generatedRest?.startBarNumber == 13, "Apply updates all included instruments and generated rests")
        check(bands[3] == project.bands[3] && bands.dropFirst(count).elementsEqual(project.bands.dropFirst(count)),
              "Excluded bands, other systems and later pages keep their original values")
        testBarReview(document, inspector: inspector)
    }

    static func testBarReview(_ document: PartsmithDocument, inspector: NSView) {
        let before = document.project.bands
        let selected = before[1].partID
        let otherParts = before.filter { $0.partID != selected }
        let setManual = "Set All Bar Numbers to Manual"
        let review = "Review Bar Numbers…"

        func firstBar(_ title: String) -> NSObject {
            let fields = controls(inspector, role: "AXTextField")
            guard let field = fields.first(where: { label($0) == title }) else {
                fatalError("Missing first-bar field for \(title). Available labels: \(fields.map(label))")
            }
            return field
        }

        press(find(inspector, review))
        pump()
        press(find(inspector, setManual))
        pump()
        let rows = document.project.bands.filter { $0.partID == selected }
        check(rows.allSatisfy { $0.barNumberMode == .manual } &&
              document.project.bands.filter { $0.partID != selected } == otherParts,
              "The default review sets only the selected instrument to Manual on every page")
        check(rows.first?.displayedBarNumber == 13 && rows.dropFirst().allSatisfy { $0.barNumberValue == nil },
              "Manual preserves the known start and leaves unknown numbers blank")
        guard let window = inspector.window,
              let pageOne = (firstBar("Page 1 · System 2") as? NSCell)?.controlView as? NSTextField,
              window.makeFirstResponder(pageOne) else { fatalError("Could not focus the last row on page 1") }
        pump()
        window.firstResponder?.insertTab(nil)
        pump()
        check(document.currentPageIndex == 1 && document.selectedBandID == rows[2].id,
              "Tab advances to the first system on page 2 and reveals its source")
        let nextPage = firstBar("Page 2 · System 1")
        check(value(nextPage, "accessibilityValue") as? String == "",
              "A blank first-bar field is available on the next page")
        setText(nextPage, "27")
        pump()
        check(document.band(withID: rows[2].id)?.displayedBarNumber == 27 &&
              document.project.bands.filter { $0.partID != selected } == otherParts,
              "Typing a valid number immediately updates just the selected instrument on page 2")
        window.firstResponder?.insertNewline(nil)
        pump()
        check(document.currentPageIndex == 1 && document.selectedBandID == rows[3].id,
              "Return advances to the second system on page 2")

        selectSegment("All Parts", in: "Review scope", on: inspector)
        check(value(firstBar("Page 2 · System 1"), "accessibilityPlaceholderValue") as? String == "Mixed",
              "All Parts identifies differing numbers without changing them")
        press(find(inspector, setManual))
        pump()
        check(document.project.bands.filter { !$0.excluded }.allSatisfy { $0.barNumberMode == .manual } &&
              document.project.bands[3] == before[3],
              "All Parts enables Manual across all pages and skips excluded bands")
        setText(firstBar("Page 1 · System 1"), "15")
        pump()
        let system = document.project.bands.filter { $0.pageIndex == 0 && $0.sourceSystemIndex == 0 && !$0.excluded }
        check(system.allSatisfy { $0.displayedBarNumber == 15 } && system[2].generatedRest?.startBarNumber == 15 &&
              document.project.bands[3] == before[3] && document.band(withID: rows[2].id)?.displayedBarNumber == 27,
              "A global edit updates the current system and its generated rest without affecting page 2")
        press(find(inspector, "Done"))
        pump()
        check(find(inspector, review) != nil && find(inspector, "Review scope") == nil,
              "Done returns to the Inspector")
    }

    static func main() throws {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        // Build SwiftUI's accessibility tree inside this test process.
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let folder = URL(fileURLWithPath: "output/pdf/full-score-sets/ave/Ave verum corpus, K. 618.partsmithproject")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try Data(contentsOf: folder.appendingPathComponent("project.json"))
        let fixture = try decoder.decode(Envelope.self, from: data).project
        let source = try Data(contentsOf: folder.appendingPathComponent("source.pdf"))
        let document = PartsmithDocument(project: fixture, sourcePDFData: source)
        let ids = fixture.parts.map(\.id)
        precondition(document.saveCombinedPart(name: "Voice + Bass", memberIDs: [ids[0], ids[7]]) != nil)
        precondition(document.saveCombinedPart(name: "Violin + Bass", memberIDs: [ids[4], ids[7]]) != nil)
        let existing = document.project.combinedParts
        document.canvasMode = .source
        document.selectPart(ids[0])

        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 510, height: 520),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        func show(_ group: CombinedPart?) -> NSView {
            let host = NSHostingView(rootView: CombinedPartSheet(document: document, original: group))
            window.setContentSize(host.fittingSize)
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            pump()
            return host
        }

        let create = show(nil)
        let boxes = controls(create, role: "AXCheckBox")
        check(boxes.count == ids.count, "The editor offers only individual instruments")
        press(boxes[7])
        pump()
        check(value(nameField(create), "accessibilityValue") as? String == "Soprano + Basso ed Organo",
              "The suggested name includes the preselected soprano and the checked bass")
        press(find(create, "Create Combined Part"))
        pump()
        check(document.project.combinedParts.count == 3, "Create adds a new output")
        guard let duet = document.selectedCombination else { fatalError("No combination selected") }
        check(duet.memberIDs == [ids[0], ids[7]] && document.canvasMode == .preview,
              "The new combination opens in Preview with both selected instruments")

        let edit = show(duet)
        press(controls(edit, role: "AXCheckBox")[4])
        pump()
        setText(nameField(edit), "Voice + Bass")
        pump()
        check(find(edit, "This name is already in use. Choose a different name.") != nil,
              "Name collisions show a warning")
        setText(nameField(edit), "Rehearsal Trio")
        pump()
        press(find(edit, "Save Changes"))
        pump()
        check(document.selectedCombination?.id == duet.id &&
              document.selectedCombination?.memberIDs == [ids[0], ids[4], ids[7]] &&
              document.selectedPart?.name == "Rehearsal Trio",
              "Save updates membership in score order and renames the same output")
        check(document.project.parts == fixture.parts && document.project.bands == fixture.bands &&
              document.project.combinedParts.count == 3 && document.project.combinedParts.dropLast().elementsEqual(existing),
              "Editing preserves the original parts, crops and other combined outputs")
        let inspector = NSHostingView(rootView: InspectorView(document: document))
        window.setContentSize(NSSize(width: 360, height: 800))
        inspector.sizingOptions = []
        window.contentView = inspector
        pump()
        check(document.selectedCombination?.showInstrumentNames == false &&
              document.selectedPart?.layoutSettings.showPartNameLabel == false,
              "Both added names start off")
        press(find(inspector, "Show Names Beside Staves"))
        pump()
        check(document.selectedCombination?.showInstrumentNames == true &&
              document.selectedPart?.layoutSettings.showPartNameLabel == false,
              "The Inspector can enable staff labels alone")
        press(find(inspector, "Show Combined Name in Header"))
        pump()
        check(document.selectedPart?.layoutSettings.showPartNameLabel == true &&
              document.project.projectSettings == fixture.projectSettings,
              "The combined header setting leaves individual parts alone")
        document.selectPart(ids[0])
        pump()
        check(find(inspector, "Show Part Name In Header") != nil &&
              find(inspector, "Show Names Beside Staves") == nil,
              "Individual parts still have their original header control")
        testSystemBarNumbers(window, fixture: fixture, source: source)
    }
}
