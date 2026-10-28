import AppKit
import SwiftUI

/// Asks to save before quitting.
final class FotonAppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: ShowController?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            controller?.shouldTerminate() ?? true ? .terminateNow : .terminateCancel
        }
    }
}

@main
struct FotonApp: App {
    @State private var controller = ShowController()
    @NSApplicationDelegateAdaptor(FotonAppDelegate.self) private var appDelegate

    init() {
        // Needed when launched as a bare SwiftPM executable (no .app bundle).
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate() }
    }

    var body: some Scene {
        WindowGroup("Foton") {
            ContentView()
                .environment(controller)
                .frame(minWidth: 1200, minHeight: 720)
                .onAppear {
                    appDelegate.controller = controller
                    // After the window is up, so recovery prompts have something to sit on.
                    DispatchQueue.main.async { controller.launch() }
                }
        }
        .defaultSize(width: 1560, height: 940)

        Window("Patch", id: "patch") {
            PatchWindow()
                .environment(controller)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1400, height: 760)

        Window("Hoja de cues", id: "cues") {
            CueSheetWindow()
                .environment(controller)
        }
        .defaultSize(width: 980, height: 520)

        Window("Color", id: "color") {
            ColorWindow()
                .environment(controller)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nuevo show") { controller.newShow() }.keyboardShortcut("n")
                Button("Abrir…") { controller.openShow() }.keyboardShortcut("o")
                Button("Show de ejemplo") { controller.openDemo() }
            }
            CommandGroup(after: .newItem) {
                RecentShowsMenu(controller: controller)
                Toggle("Reabrir el último show al iniciar", isOn: Binding(
                    get: { controller.reopenLastShow }, set: { controller.reopenLastShow = $0 }))
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Deshacer") { controller.undo() }
                    .keyboardShortcut("z")
                    .disabled(!controller.canUndo)
                Button("Rehacer") { controller.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!controller.canRedo)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Guardar") { controller.saveShow() }.keyboardShortcut("s")
                Button("Guardar como…") { controller.saveShow(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandMenu("Cues") {
                Button("GO") { controller.go() }.keyboardShortcut("g")
                Button("Atrás") { controller.back() }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Terminar fade") { controller.finishFade() }.keyboardShortcut(".", modifiers: [.command])
                Button("Clear programmer") { controller.clearProgrammer() }.keyboardShortcut("k")
                Divider()
                Button("Grabar cue") { controller.storeCue() }.keyboardShortcut("r")
                Button("Off lista seleccionada") { controller.off() }
                Divider()
                OpenWindowButton(title: "Hoja de cues", id: "cues", key: "e")
                Button("Tap tempo") { controller.tap() }.keyboardShortcut("t", modifiers: [.command, .option])
            }
            CommandMenu("Luminarias") {
                OpenPatchButton()
                OpenColorButton()
                Button("Importar librería…") { controller.importLibrary() }.keyboardShortcut("i")
                Divider()
                Button("Duplicar") { controller.duplicateSelected() }.keyboardShortcut("d")
                Button("Seleccionar todo") { controller.selection = Set(controller.show.fixtures.map(\.id)) }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Guardar grupo con la selección") { controller.storeGroup() }
                    .keyboardShortcut("g", modifiers: [.command, .option])
                OrderMenu(action: controller.orderSelection) { Text("Ordenar selección") }
                Divider()
                Button("Siguiente") { controller.step(1) }.keyboardShortcut("]")
                Button("Anterior") { controller.step(-1) }.keyboardShortcut("[")
                Button("Volver al conjunto") { controller.selectStepSet() }.keyboardShortcut("\\")
                Button("Impares de la selección") { controller.selectAlternate(odd: true) }
                Button("Pares de la selección") { controller.selectAlternate(odd: false) }
                Button("Invertir selección") { controller.invertSelection() }.keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Seleccionar mismo tipo") { controller.selectSameType() }
                Divider()
                Toggle("Highlight", isOn: Binding(get: { controller.highlight }, set: { controller.highlight = $0 }))
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Locate") { controller.locate() }.keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Seguir marcador activo") { controller.followSelected() }
                    .keyboardShortcut("t")
                Divider()
                Button(controller.blackout ? "Quitar blackout" : "Blackout") { controller.blackout.toggle() }
                    .keyboardShortcut("b")
            }
        }
    }
}

/// Menu command that opens the patch window.
struct OpenPatchButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Ventana de patch") { openWindow(id: "patch") }
            .keyboardShortcut("p", modifiers: [.command, .shift])
    }
}

/// File › Abrir reciente.
struct RecentShowsMenu: View {
    let controller: ShowController

    var body: some View {
        Menu("Abrir reciente") {
            ForEach(controller.recentFiles, id: \.self) { url in
                Button("\(url.deletingPathExtension().deletingPathExtension().lastPathComponent) — \(url.deletingLastPathComponent().lastPathComponent)") {
                    controller.openShow(at: url)
                }
                .help(url.path)
            }
            if !controller.recentFiles.isEmpty { Divider() }
            Button("Borrar lista") { controller.clearRecents() }
                .disabled(controller.recentFiles.isEmpty)
        }
    }
}
