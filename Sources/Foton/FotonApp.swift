import AppKit
import FotonCore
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
        WindowGroup("STROB3") {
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
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Acerca de STROB3") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .credits: NSAttributedString(string: ProDJLinkNotice.full,
                                                     attributes: [.font: NSFont.systemFont(ofSize: 10)])
                    ])
                }
            }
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
                Divider()
                Button("Importar MVR…") { controller.importMVR() }
                Button("Exportar MVR…") { controller.exportMVR() }
                Button("Exportar a grandMA3…") { controller.exportGrandMA3() }
                Button("Exportar patch list…") { controller.exportPatchList() }
            }
            CommandMenu("Cues") {
                Button(controller.workMode == .show ? "Modo Diseño" : "Modo Show") { controller.toggleWorkMode() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                Divider()
                Button("GO") { controller.perform(.go(list: nil)) }.keyboardShortcut("g")
                Button("Atrás") { controller.perform(.back(list: nil)) }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Terminar fade") { controller.finishFade() }.keyboardShortcut(".", modifiers: [.command])
                Button("Clear programmer") { controller.perform(.clear) }.keyboardShortcut("k")
                Divider()
                Button("Grabar cue") { controller.storeCue() }.keyboardShortcut("r")
                Button("Off lista seleccionada") { controller.perform(.off(list: nil)) }
                Divider()
                Button("Hoja de cues") { controller.showPane(.cues) }.keyboardShortcut("e", modifiers: [.command, .shift])
                Button("DJ Link") { controller.showPane(.djlink) }.keyboardShortcut("j", modifiers: [.command, .shift])
                Button("Tap tempo") { controller.perform(.tap) }.keyboardShortcut("t", modifiers: [.command, .option])
                Divider()
                Button(controller.remote.mapMode ? "Salir del modo mapeo MIDI" : "Modo mapeo MIDI") { controller.remote.mapMode.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
            CommandMenu("Luminarias") {
                Button("Patch") { controller.setStage(.patch) }.keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Añadir luminarias") { controller.toggleDrawer(.addFixtures) }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Salida DMX") { controller.toggleDrawer(.output) }
                Button("Control remoto") { controller.toggleDrawer(.remote) }
                Button("Color") { controller.showPane(.color) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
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
                Toggle("Highlight", isOn: Binding(get: { controller.highlight }, set: { controller.perform(.highlight($0)) }))
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Locate") { controller.locate() }.keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Seguir marcador activo") { controller.followSelected() }
                    .keyboardShortcut("t")
                Button("Dejar de seguir") { controller.stopFollowingSelected() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
                Button(controller.blackout ? "Quitar blackout" : "Blackout") { controller.perform(.blackout(nil)) }
                    .keyboardShortcut("b")
            }
        }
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
