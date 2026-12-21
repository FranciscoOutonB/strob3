import SwiftUI

/// Version, license, privacy and safety notes. App Review and the GPL both want these reachable in the app.
struct AboutView: View {
    /// Where the source code is published. Must be set before the App Store build (D6 in ALPHA_PLAN, docs/APP_STORE.md).
    static let sourceURL: URL? = nil

    private var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Versión", value: version)
                LabeledContent("Autor", value: "Francisco Outón")
            }
            Section {
                Text("STROB3 es software libre bajo la licencia GPL versión 3 o posterior. El código fuente está publicado y puedes estudiarlo, modificarlo y compartirlo en sus términos.")
                if let url = Self.sourceURL { Link("Código fuente", destination: url) }
            } header: {
                Text("Licencia")
            }
            Section {
                Text("STROB3 no recolecta ni comparte datos. No tiene cuentas, publicidad ni analítica. El audio del micrófono se analiza en el dispositivo y no se graba ni se envía. La app solo usa la red local para mandar DMX a tus nodos y hablar con STROB3 en tu Mac.")
            } header: {
                Text("Privacidad")
            }
            Section {
                Text("Las luces estroboscópicas y los destellos rápidos pueden provocar crisis en personas con epilepsia fotosensible. Avisa al público cuando el show los use.")
            } header: {
                Text("Aviso de fotosensibilidad")
            }
            Section {
                Text("Ableton Link es una marca de Ableton AG; STROB3 usa LinkKit bajo la licencia del SDK de Ableton Link. STROB3 no está afiliada a Ableton ni a los fabricantes de equipos que menciona.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Marcas")
            }
        }
        .navigationTitle("Acerca de")
    }
}
