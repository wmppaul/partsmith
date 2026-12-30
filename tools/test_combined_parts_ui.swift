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
    }
}
