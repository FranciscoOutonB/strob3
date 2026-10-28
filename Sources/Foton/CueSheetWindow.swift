import FotonCore
import SwiftUI

/// Table view of a cue list: numbers (decimals allowed), names and timing, all editable.
struct CueSheetWindow: View {
    @Environment(ShowController.self) private var controller
    @State private var selectedCue: Cue.ID?
    @State private var message: String?

    var body: some View {
        let lists = controller.show.cueLists
        let list = controller.selectedList
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Lista", selection: Binding(get: { list?.id }, set: { controller.selectedListID = $0 })) {
                    ForEach(Array(lists.enumerated()), id: \.element.id) { n, l in
                        Text("\(n + 1) \(l.name)").tag(Optional(l.id))
                    }
                }
                .fixedSize()
                Spacer()
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                Button("Grabar cue") { message = controller.storeCue() }
                    .help("Graba el programmer después de la cue actual")
                Button("Renumerar 1, 2, 3…") { if let list { controller.renumberList(list.id) } }
                Button("Borrar") {
                    if let list, let id = selectedCue { controller.deleteCue(list: list.id, cue: id) }
                }
                .disabled(selectedCue == nil)
            }
            .padding(10)
            Divider()
            if let list {
                CueTable(list: list, selection: $selectedCue, message: $message)
            }
        }
        .frame(minWidth: 820, minHeight: 360)
    }
}

private struct CueTable: View {
    @Environment(ShowController.self) private var controller
    let list: CueList
    @Binding var selection: Cue.ID?
    @Binding var message: String?

    var body: some View {
        let current = controller.cueIndex(of: list.id)
        Table(list.cues, selection: $selection) {
            TableColumn("") { (cue: Cue) in
                let index = list.cues.firstIndex { $0.id == cue.id }
                Button { if let index { controller.fire(list: list.id, index: index) } } label: {
                    Image(systemName: index == current ? "play.fill" : "play")
                        .foregroundStyle(index == current ? Color.green : .secondary)
                }
                .buttonStyle(.borderless)
                .help("Ir a esta cue")
            }
            .width(24)
            TableColumn("Nº") { (cue: Cue) in
                TextField("", value: Binding(get: { cue.number }, set: { n in
                    if !controller.setCueNumber(list: list.id, cue: cue.id, to: n) {
                        message = "El número \(Cue.format(n)) ya existe o no es válido"
                    }
                }), format: .number.precision(.fractionLength(0...3)))
            }
            .width(60)
            TableColumn("Nombre") { (cue: Cue) in
                TextField("", text: bind(cue, \.name))
            }
            TableColumn("Fade") { (cue: Cue) in seconds(cue, \.fade) }.width(60)
            TableColumn("Delay") { (cue: Cue) in seconds(cue, \.delay) }.width(60)
            TableColumn("Fan") { (cue: Cue) in seconds(cue, \.spread) }.width(60)
            TableColumn("Por feature") { (cue: Cue) in
                Text(cue.featureTiming.keys.sorted { $0.number < $1.number }.map(\.rawValue).joined(separator: ", "))
                    .foregroundStyle(.secondary)
            }
            .width(120)
            TableColumn("Fx") { (cue: Cue) in
                Text(cue.phasers.map { $0.isEmpty ? "parar" : "\($0.count)" } ?? "—").foregroundStyle(.secondary)
            }
            .width(50)
            TableColumn("Lum.") { (cue: Cue) in
                Text("\(cue.values.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(44)
        }
    }

    private func bind<T>(_ cue: Cue, _ key: WritableKeyPath<Cue, T>) -> Binding<T> {
        Binding(get: { cue[keyPath: key] }, set: { v in controller.updateCue(list: list.id, cue: cue.id) { $0[keyPath: key] = v } })
    }

    private func seconds(_ cue: Cue, _ key: WritableKeyPath<Cue, Double>) -> some View {
        TextField("", value: Binding(get: { cue[keyPath: key] }, set: { v in
            controller.updateCue(list: list.id, cue: cue.id) { $0[keyPath: key] = max(0, v) }
        }), format: .number.precision(.fractionLength(0...2)))
        .monospacedDigit()
    }
}

/// Opens a window by id from a menu or toolbar.
struct OpenWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    let title: String
    let id: String
    var key: KeyEquivalent?
    var modifiers: EventModifiers = [.command, .shift]

    var body: some View {
        if let key {
            Button(title) { openWindow(id: id) }.keyboardShortcut(key, modifiers: modifiers)
        } else {
            Button(title) { openWindow(id: id) }
        }
    }
}
