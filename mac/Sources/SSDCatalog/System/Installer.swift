import AppKit
import CatalogCore

/// Replaces the running app with a downloaded version and reopens it.
/// No password and no "Open Anyway": the app lives in a folder the person can
/// write to, and the new copy never gets the quarantine flag.
enum Installer {
    enum Failure: LocalizedError {
        case damaged, notOurApp, notNewer, unzip(String), replace(String)

        var errorDescription: String? {
            switch self {
            case .damaged: return "The download was damaged. Try again."
            case .notOurApp: return "The download isn’t SSD Pety, so it wasn’t installed."
            case .notNewer: return "The download isn’t newer than this version."
            case .unzip(let m): return "Couldn’t open the download. \(m)"
            case .replace(let m): return "Couldn’t replace the app. \(m)"
            }
        }
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0" }
    static var build: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }

    /// Checks the zip, unpacks it next to the app and swaps the two.
    /// Runs off the main thread; returns where the app now is.
    static func install(zip: URL, release: ReleaseInfo) throws -> URL {
        let fm = FileManager.default
        guard (try? ReleaseInfo.sha256(of: zip)) == release.sha256.lowercased() else { throw Failure.damaged }

        let target = Bundle.main.bundleURL
        // A scratch folder on the same disk as the app, so the swap is one step.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: work) }
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path], failure: Failure.unzip)

        guard let app = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
            throw Failure.unzip("No app inside.")
        }
        guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { throw Failure.notOurApp }
        guard let b = Int(info["CFBundleVersion"] as? String ?? ""), b > build else { throw Failure.notNewer }
        // Ad hoc signed: this checks the app is complete and unchanged since it was built.
        try run("/usr/bin/codesign", ["--verify", "--deep", app.path], failure: { _ in Failure.damaged })
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path], failure: Failure.replace)

        do {
            _ = try fm.replaceItemAt(target, withItemAt: app, backupItemName: nil, options: [])
        } catch {
            throw Failure.replace(error.localizedDescription)
        }
        return target
    }

    /// Quits and opens `app` again once this process has gone.
    @MainActor static func relaunch(_ app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // A test copy keeps its own data folder after reopening.
        let env = LocalStore.dataDirOverride.map { _ in " --env SSD_PETY_DATA_DIR=\"$1\"" } ?? ""
        p.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open -n\(env) \"$0\"", app.path, LocalStore.dataDirOverride ?? ""]
        try? p.run()
        NSApp.terminate(nil)
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String], failure: (String) -> Error) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { throw failure(error.localizedDescription) }
        p.waitUntilExit()
        let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if p.terminationStatus != 0 { throw failure(msg) }
        return msg
    }
}
