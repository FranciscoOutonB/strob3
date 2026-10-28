import FotonCore
import Observation
import SwiftUI

/// The Open Fixture Library catalogue, read from its GitHub repository and cached on disk.
@MainActor @Observable
final class OFLCatalog {
    struct Entry: Identifiable, Hashable {
        var manufacturerKey: String
        var key: String
        var manufacturer: String
        var id: String { "\(manufacturerKey)/\(key)" }
        var name: String { LibraryImporter.prettify(key) }
    }

    static let shared = OFLCatalog()

    private(set) var entries: [Entry] = []
    private(set) var loading = false
    private(set) var error: String?
    private(set) var updated: Date?
    /// Fixtures being downloaded.
    private(set) var downloading: Set<String> = []

    private static let repo = "OpenLightingProject/open-fixture-library"
    private static let raw = "https://raw.githubusercontent.com/\(repo)/master/fixtures/"

    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Foton", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ofl-index.json")
    }

    private struct Cache: Codable {
        var date: Date
        var fixtures: [String]
        var manufacturers: [String: String]
    }

    /// Loads the cached index, or downloads it when missing or `refresh` is set.
    func load(refresh: Bool = false) async {
        if !refresh, entries.isEmpty, let data = try? Data(contentsOf: cacheURL),
           let cache = try? JSONDecoder().decode(Cache.self, from: data) {
            apply(cache)
            return
        }
        guard refresh || entries.isEmpty, !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let treeURL = URL(string: "https://api.github.com/repos/\(Self.repo)/git/trees/master?recursive=1")!
            let (treeData, _) = try await URLSession.shared.data(from: treeURL)
            guard let tree = (try JSONSerialization.jsonObject(with: treeData) as? [String: Any])?["tree"] as? [[String: Any]] else {
                throw URLError(.cannotParseResponse)
            }
            let fixtures = tree.compactMap { $0["path"] as? String }
                .filter { $0.hasPrefix("fixtures/") && $0.hasSuffix(".json") && $0.split(separator: "/").count == 3 }
                .map { String($0.dropFirst("fixtures/".count).dropLast(".json".count)) }
            let (manData, _) = try await URLSession.shared.data(from: URL(string: Self.raw + "manufacturers.json")!)
            let manJSON = (try JSONSerialization.jsonObject(with: manData) as? [String: Any]) ?? [:]
            var manufacturers: [String: String] = [:]
            for (key, value) in manJSON {
                if let name = (value as? [String: Any])?["name"] as? String { manufacturers[key] = name }
            }
            let cache = Cache(date: Date(), fixtures: fixtures, manufacturers: manufacturers)
            try? JSONEncoder().encode(cache).write(to: cacheURL)
            apply(cache)
        } catch {
            self.error = "No se pudo descargar el catálogo: \(error.localizedDescription)"
        }
    }

    private func apply(_ cache: Cache) {
        updated = cache.date
        entries = cache.fixtures.compactMap { path in
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 2 else { return nil }
            return Entry(manufacturerKey: parts[0], key: parts[1],
                         manufacturer: cache.manufacturers[parts[0]] ?? LibraryImporter.prettify(parts[0]))
        }
        .sorted { ($0.manufacturer, $0.name) < ($1.manufacturer, $1.name) }
    }

    /// Downloads one fixture and converts it.
    func download(_ entry: Entry) async throws -> FixtureProfile {
        downloading.insert(entry.id)
        defer { downloading.remove(entry.id) }
        let url = URL(string: Self.raw + entry.manufacturerKey + "/" + entry.key + ".json")!
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        return try OFLImporter.parse(data: data, manufacturerHint: entry.manufacturer)
    }
}

/// Search open-fixture-library.org and add fixtures to the show's library with one click.
struct OFLBrowser: View {
    @Environment(ShowController.self) private var controller
    @State private var catalog = OFLCatalog.shared
    @State private var search = ""
    @State private var message: (text: String, isError: Bool)?

    private var results: [OFLCatalog.Entry] {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return Array(catalog.entries.prefix(200)) }
        return Array(catalog.entries.filter { e in
            let text = "\(e.manufacturer) \(e.name) \(e.key)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }.prefix(300))
    }

    var body: some View {
        let inLibrary = Set(controller.show.library.map(\.id))
        VStack(spacing: 0) {
            HStack {
                TextField("Buscar marca o modelo (p. ej. «chauvet rogue»)", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button { Task { await catalog.load(refresh: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Actualizar el catálogo")
                    .disabled(catalog.loading)
            }
            .padding(10)
            if catalog.loading {
                ProgressView("Descargando catálogo…").padding()
            }
            if let error = catalog.error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 10)
            }
            List(results) { entry in
                let profileID = "\(entry.manufacturer)/\(entry.name)"
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.name)
                        Text(entry.manufacturer).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if catalog.downloading.contains(entry.id) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(inLibrary.contains(profileID) ? "Actualizar" : "Añadir") { add(entry) }
                            .controlSize(.small)
                    }
                }
            }
            if let message {
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(message.isError ? .red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            HStack {
                Text("\(catalog.entries.count) perfiles" + (catalog.updated.map { " · catálogo del \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Añadir luminarias") { controller.sideDrawer = .addFixtures }
                    .controlSize(.small)
            }
            .padding(10)
        }
        .task { await catalog.load() }
    }

    private func add(_ entry: OFLCatalog.Entry) {
        Task {
            do {
                let profile = try await catalog.download(entry)
                controller.addToLibrary(profile)
                message = ("\(profile.manufacturer) \(profile.name) añadido (\(profile.modes.count) modos)", false)
            } catch {
                message = ("\(entry.name): \(error.localizedDescription)", true)
            }
        }
    }
}
