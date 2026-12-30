import AppKit
import SwiftUI

/// A document-owned, nonmodal window: the score stays usable while setting up parts.
@MainActor
final class ScoreExtractionWindowController: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var isPresented = false
    private var extractionWindow: NSWindow?
    private weak var sourceWindow: NSWindow?
    private weak var document: PartsmithDocument?
    private var frameBeforeFitting: NSRect?

    static func constrainedFrame(_ frame: NSRect, in visible: NSRect) -> NSRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return NSRect(x: max(visible.minX, min(frame.minX, visible.maxX - width)),
                      y: max(visible.minY, min(frame.minY, visible.maxY - height)),
                      width: width, height: height)
    }

    func toggleSourceWindowFit() {
        guard let window = sourceWindow, let visible = window.screen?.visibleFrame,
              !window.styleMask.contains(.fullScreen) else { return }
        if window.frame == visible, let previous = frameBeforeFitting {
            window.setFrame(Self.constrainedFrame(previous, in: visible), display: true, animate: true)
            frameBeforeFitting = nil
        } else {
            frameBeforeFitting = window.frame
            window.setFrame(visible, display: true, animate: true)
        }
    }

    // AppKit restores frames after installing the document view. Fit once on
    // presentation and when the display configuration changes, never mid-drag.
    @objc private func fitRestoredWindow(_ notification: Notification) {
        if notification.name == NSWindow.didBecomeKeyNotification {
            NotificationCenter.default.removeObserver(self, name: notification.name, object: sourceWindow)
        }
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.sourceWindow, window.isVisible, !window.inLiveResize,
                  !window.isMiniaturized, !window.styleMask.contains(.fullScreen),
                  let screen = window.screen ?? NSScreen.main else { return }
            let frame = Self.constrainedFrame(window.frame, in: screen.visibleFrame)
            if frame != window.frame { window.setFrame(frame, display: true) }
        }
    }

    func attach(to window: NSWindow?) {
        guard sourceWindow !== window else { return }
        NotificationCenter.default.removeObserver(self)
        frameBeforeFitting = nil
        sourceWindow = window
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(sourceWillClose),
                name: NSWindow.willCloseNotification, object: window)
            if NSApp.activationPolicy() != .prohibited {
                NotificationCenter.default.addObserver(self, selector: #selector(fitRestoredWindow),
                    name: NSWindow.didBecomeKeyNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(fitRestoredWindow),
                    name: NSApplication.didChangeScreenParametersNotification, object: nil)
            }
        }
    }

    func show(document: PartsmithDocument) {
        if let extractionWindow {
            extractionWindow.deminiaturize(nil)
            extractionWindow.makeKeyAndOrderFront(nil)
            return
        }
        self.document = document
        let view = ScoreExtractionView(document: document,
            onClose: { [weak self] in self?.close() },
            onShowScore: { [weak self] in self?.showScore() },
            onFinishPickingNames: { [weak self] in self?.finishPickingNames() })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Auto Extract Parts"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        window.contentMinSize = NSSize(width: 800, height: 580)
        window.delegate = self
        extractionWindow = window
        isPresented = true
        if !window.setFrameUsingName("AutoExtractParts") {
            // Hosting can initially resize a new window to the view's minimum.
            // Give the score a useful opening size after installing its view.
            window.setContentSize(NSSize(width: 1200, height: 820))
            window.center()
        }
        // Restore on the source screen if a saved position belongs to a disconnected display.
        if let screen = sourceWindow?.screen ?? NSScreen.main {
            window.setFrame(Self.constrainedFrame(window.frame, in: screen.visibleFrame), display: false)
        }
        window.setFrameAutosaveName("AutoExtractParts")
        window.makeKeyAndOrderFront(nil)
    }

    private func showScore() {
        document?.canvasMode = .source
        sourceWindow?.deminiaturize(nil)
        sourceWindow?.makeKeyAndOrderFront(nil)
    }

    /// Explicit completion returns to this document's existing setup window.
    /// Cancellation and source-window closure must never reopen or focus it.
    func finishPickingNames() {
        guard let document, document.isPickingInstrumentNames,
              !document.isRecognizingInstrumentName, document.instrumentNameDraft == nil,
              let extractionWindow else { return }
        document.cancelInstrumentNamePicking()
        extractionWindow.deminiaturize(nil)
        extractionWindow.makeKeyAndOrderFront(nil)
    }

    func close() {
        extractionWindow?.close()
    }

    func windowWillClose(_ notification: Notification) {
        document?.cancelScoreDetection()
        document?.cancelInstrumentNamePicking()
        extractionWindow?.contentViewController = nil
        extractionWindow = nil
        isPresented = false
        document = nil
    }

    @objc private func sourceWillClose(_ notification: Notification) { close() }

    deinit { NotificationCenter.default.removeObserver(self) }
}

/// Capture this document's actual window, rather than whichever app window has focus.
struct ScoreExtractionWindowAnchor: NSViewRepresentable {
    let controller: ScoreExtractionWindowController

    func makeNSView(context: Context) -> WindowAnchorView {
        let view = WindowAnchorView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: WindowAnchorView, context: Context) {
        nsView.controller = controller
        controller.attach(to: nsView.window)
    }

    final class WindowAnchorView: NSView {
        weak var controller: ScoreExtractionWindowController?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            controller?.attach(to: window)
        }
    }
}
