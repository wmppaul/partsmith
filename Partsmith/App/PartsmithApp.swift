import SwiftUI

@main
struct PartsmithApp: App {
    @FocusedValue(\.documentExportCommands) private var documentExportCommands
    @FocusedValue(\.documentBandCommands) private var documentBandCommands

    var body: some Scene {
        DocumentGroup(newDocument: { PartsmithDocument() }) { file in
            DocumentRootView(document: file.document)
        }
        .defaultSize(width: min(1440, (NSScreen.main?.visibleFrame.width ?? 1220) - 36),
                     height: min(900, (NSScreen.main?.visibleFrame.height ?? 770) - 90))
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .saveItem) {
                Divider()

                Button("Export All...") {
                    documentExportCommands?.exportAllParts()
                }
                .disabled(documentExportCommands?.canExportAllParts != true)
            }

            CommandGroup(after: .pasteboard) {
                Divider()

                Button("Delete Selected Band") {
                    documentBandCommands?.deleteSelectedBand()
                }
                .disabled(documentBandCommands?.canDeleteSelectedBand != true)
            }
        }
    }
}
