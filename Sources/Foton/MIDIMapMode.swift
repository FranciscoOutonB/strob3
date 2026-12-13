import FotonCore
import SwiftUI

extension MIDITrigger {
    /// Compact label for map-mode badges: "N60·1", "CC7·2".
    var short: String { (kind == .note ? "N" : "CC") + "\(number)·\(channel)" }
}

/// In map mode, covers a control with its MIDI assignment; clicking it waits for a control to learn.
struct MIDIMappable: ViewModifier {
    @Environment(ShowController.self) private var controller
    let target: MIDITarget

    func body(content: Content) -> some View {
        content.overlay {
            let remote = controller.remote
            if remote.mapMode {
                let learning = remote.learning == target
                let trigger = remote.trigger(for: target)
                let color: Color = learning ? .orange : (trigger == nil ? .blue : .green)
                RoundedRectangle(cornerRadius: 5)
                    .fill(color.opacity(learning ? 0.55 : 0.35))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(color, lineWidth: learning ? 2.5 : 1))
                    .overlay {
                        Text(learning ? "…" : (trigger?.short ?? ""))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .minimumScaleFactor(0.5)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { remote.learning = learning ? nil : target }
                    .contextMenu {
                        Button("Borrar asignación de «\(target.label)»") { remote.clearTrigger(target) }
                            .disabled(trigger == nil)
                    }
                    .help("\(target.label) — clic y mueve un control del controlador")
            }
        }
    }
}

extension View {
    func midiMappable(_ target: MIDITarget) -> some View {
        modifier(MIDIMappable(target: target))
    }
}

/// Strip shown on top while map mode is on.
struct MIDIMapBanner: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let remote = controller.remote
        HStack(spacing: 10) {
            Image(systemName: "pianokeys")
            if let target = remote.learning {
                Text("Mueve el control para «\(target.label)»…").bold()
                Button("Cancelar") { remote.learning = nil }
            } else {
                Text("Modo mapeo MIDI: haz clic en un control (azul = libre, verde = asignado) y muévelo en tu controlador. Clic derecho borra.")
                    .lineLimit(2)
            }
            Spacer()
            if let activity = remote.lastActivity {
                Text(activity).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            Button("Salir (⌘⇧M)") { remote.mapMode = false }
                .keyboardShortcut(.cancelAction)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.25))
    }
}
