import AppKit
import DiptychCore

/// Diptych ▸ Check for Updates…: asks GitHub for the latest release and says whether it's newer than this
/// copy. Only when the user chooses the menu item: never automatically, and nothing is downloaded or installed.
/// A newer release is offered as a link to its page, where people download and install it themselves.
@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    private var checking = false

    /// This copy's version, from the tag it was built from ("0.1.0" for an untagged build).
    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func check() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            do {
                let release = try await Self.fetchLatestRelease(userAgent: "Diptych/\(currentVersion)")
                show(UpdateCheck.outcome(currentVersion: currentVersion, latest: release))
            } catch {
                showFailure(error)
            }
        }
    }

    private nonisolated static func fetchLatestRelease(userAgent: String) async throws -> UpdateCheck.Release {
        var request = URLRequest(url: UpdateCheck.latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")   // GitHub's API requires one
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw CheckError.status(http.statusCode)
        }
        return try UpdateCheck.parseLatestRelease(data)
    }

    private enum CheckError: LocalizedError {
        case status(Int)
        var errorDescription: String? {
            switch self {
            case .status(403), .status(429): "GitHub is limiting requests right now. Try again in a while."
            case .status(let code): "GitHub replied with an error (HTTP \(code))."
            }
        }
    }

    // MARK: Alerts

    private func show(_ outcome: UpdateCheck.Outcome) {
        let alert = NSAlert()
        switch outcome {
        case .upToDate:
            alert.messageText = "Diptych is up to date"
            alert.informativeText = "You have Diptych \(currentVersion), the latest version."
            alert.addButton(withTitle: "OK")
            run(alert)
        case .newerThanLatest(let release):
            alert.messageText = "Diptych is up to date"
            alert.informativeText = "You have Diptych \(currentVersion), which is newer than the latest release "
                + "(\(release.version))."
            alert.addButton(withTitle: "OK")
            run(alert)
        case .updateAvailable(let release):
            alert.messageText = "Diptych \(release.version) is available"
            alert.informativeText = "You have Diptych \(currentVersion). The release page has what's new and the "
                + "download, with steps for installing it."
            alert.addButton(withTitle: "Open Release Page")
            alert.addButton(withTitle: "Later")
            if run(alert) == .alertFirstButtonReturn { NSWorkspace.shared.open(release.pageURL) }
        }
    }

    private func showFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't check for updates"
        let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.informativeText = reason + " You can look at the releases page on GitHub instead."
        alert.addButton(withTitle: "Open Releases Page")
        alert.addButton(withTitle: "OK")
        if run(alert) == .alertFirstButtonReturn { NSWorkspace.shared.open(UpdateCheck.releasesPageURL) }
    }

    @discardableResult
    private func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }
}
