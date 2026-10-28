import AppKit
import SwiftUI

@main
struct FotonApp: App {
    @State private var controller = ShowController()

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
        }
        .defaultSize(width: 1560, height: 940)

        Window("Patch", id: "patch") {
            PatchWindow()
                .environment(controller)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1400, height: 760)

        Window("Color", id: "color") {
            ColorWindow()
                .environment(controller)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nuevo show") { controller.newShow() }.keyboardShortcut("n")
                Button("Abrir…") { controller.openShow() }.keyboardShortcut("o")
                Button("Show de ejemplo") { controller.loadDemo() }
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
