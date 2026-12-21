import Foundation

/// One encoding in flight and at most one pending snapshot. The UI never waits for encoding.
public final class ShowAutosave: @unchecked Sendable {
    private let queue = DispatchQueue(label: "foton.autosave", qos: .utility)
    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var pending: (show: Show, source: URL?, ticket: UInt64)?
    private var running = false
    private var blocked = false
    private var errorText: String?
    private let url: URL
    private let sourceKey: String
    private let onChange: @Sendable () -> Void

    public init(url: URL, sourceKey: String, onChange: @escaping @Sendable () -> Void = {}) {
        self.url = url
        self.sourceKey = sourceKey
        self.onChange = onChange
    }

    public var lastError: String? { lock.withLock { errorText } }

    public func schedule(_ show: Show, source: URL?) {
        let start = lock.withLock {
            guard !blocked else { return false }
            revision &+= 1
            pending = (show, source, revision)
            guard !running else { return false }
            running = true
            return true
        }
        if start { queue.async { [self] in drain() } }
    }

    private func drain() {
        while let snapshot = lock.withLock({
            defer { pending = nil }
            if pending == nil { running = false }
            return pending
        }) {
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: temporary) }
            do {
                try JSONEncoder().encode(snapshot.show).write(to: temporary)
                try lock.withLock {
                    guard revision == snapshot.ticket else { return }
                    guard rename(temporary.path, url.path) == 0 else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    UserDefaults.standard.set(snapshot.source?.path ?? "", forKey: sourceKey)
                    errorText = nil
                }
            } catch {
                lock.withLock {
                    if revision == snapshot.ticket { errorText = "Falló el autoguardado. " + error.localizedDescription }
                }
            }
            onChange()
        }
    }

    /// Called at launch before accepting edits. Protect the original even if the move fails.
    public func preserveUnreadable() -> URL {
        let backup = url.deletingLastPathComponent().appendingPathComponent("Recuperación-\(UUID().uuidString).foton.json")
        let location = lock.withLock {
            revision &+= 1
            pending = nil
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                UserDefaults.standard.removeObject(forKey: sourceKey)
                return backup
            } catch {
                blocked = true
                errorText = "Autoguardado suspendido para proteger la recuperación anterior. Guarda manualmente."
                return url
            }
        }
        onChange()
        return location
    }

    public func remove() {
        lock.withLock {
            guard !blocked else { return }
            revision &+= 1
            pending = nil
            do {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                UserDefaults.standard.removeObject(forKey: sourceKey)
                errorText = nil
            } catch {
                errorText = "No se pudo borrar el autoguardado anterior. " + error.localizedDescription
            }
        }
        onChange()
    }

    func waitForPendingWrites() { queue.sync {} }
}
