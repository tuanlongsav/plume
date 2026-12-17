import AppKit
import PlumeCore
import PlumeUI
import Security
import UserNotifications

/// Self-update from ota.htl-8.com (htl-ota), without Sparkle.
///
/// Trust is the same as Sparkle's: the zip must carry an Ed25519 signature by
/// the key in `UpdateKeys`, and the unpacked app must be signed by Plume's
/// Developer ID team; the server is trusted for neither. The requests are one
/// small `latest.json` (it carries the signature and the minimum macOS, so a
/// release this Mac cannot run is never offered), plus the download when the
/// user says Update: no cookies and nothing but a User-Agent, once a day.
///
/// No timers: one delayed check after launch, then `checkIfDue` on app
/// activation, which is a date comparison until a day has passed (rule 7).
public final class Updater: NSObject, URLSessionDownloadDelegate {
    public static let shared = Updater()

    public typealias Eligibility = UpdateEligibility

    public static var bundleID: String { UpdateInstaller.bundleID }
    public static var requirementText: String { UpdateInstaller.requirementText }
    public static func makeRequirement() -> SecRequirement? { UpdateInstaller.makeRequirement() }
    public static func eligibility() -> Eligibility { UpdateInstaller.eligibility() }

    private static let launchDelay: TimeInterval = 20

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral   // no cookies, no cache
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 15 * 60
        // `<app>/<version> (<build>)`: the server logs it, which is how we
        // tell which Macs have moved off an old release.
        let current = AppVersion.current
        let version = current?.description ?? "dev"
        let build = current.map { String($0.build) } ?? "0"
        config.httpAdditionalHeaders = ["User-Agent": "\(UpdateFeed.app)/\(version) (\(build))"]
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// Set once the launch delay has passed; activation checks wait for it so
    /// the first launch does not hit the network while the page is loading.
    private var armed = false
    /// A check, offer modal, download or install is under way.
    private var busy = false
    /// True while the modal update offer alert is on screen.
    private var presentingOffer = false
    /// Check for Updates… was chosen during an automatic check, which then
    /// answers as a manual one would instead of ending in silence.
    private var manualAnswerWanted = false
    private var job: (candidate: UpdateCandidate, manifest: UpdateManifest)?
    private var downloadTask: URLSessionDownloadTask?
    private var downloadedZip: URL?
    private var progress: UpdateProgressWindow?
    /// No automatic check before this; set after a check that got no verdict.
    /// In memory only: a relaunch may try again at once.
    private var retryNotBefore: Date?

    // MARK: Entry points

    public func scheduleLaunchCheck() {
        let staging = UpdateInstaller.stagingURL
        DispatchQueue.global(qos: .utility).async {
            UpdateInstaller.removeLeftoverStaging(at: staging)
        }
        showPostUpdateNoticeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.launchDelay) { [weak self] in
            self?.armed = true
            self?.checkIfDue()
        }
    }

    /// Automatic check: silent unless there is something to offer.
    public func checkIfDue() {
        guard armed, !busy, Preferences.autoUpdateCheck,
              UpdateSchedule.isDue(last: Preferences.lastUpdateCheck),
              retryNotBefore.map({ Date() >= $0 }) ?? true
        else { return }
        beginCheck(manual: false)
    }

    /// Plume ▸ Check for Updates…: always answers, ignores "Skip This Version".
    @objc public func checkNow(_ sender: Any?) {
        if busy {
            // A download or install has its window; a check has nothing on
            // screen yet. Do not queue a manual answer while the offer modal is
            // already visible.
            if let progress {
                progress.bringToFront()
            } else if !presentingOffer {
                manualAnswerWanted = true
            }
            return
        }
        beginCheck(manual: true)
    }

    // MARK: Check

    /// Hop onto the main run loop without executing modal `NSAlert.runModal()`
    /// inside a `DispatchQueue.main` block (which would stall every other
    /// `DispatchQueue.main.async` in the app while the modal is open), while
    /// still waking an idle main run loop reliably from background queues.
    private static func onRunLoop(_ work: @escaping () -> Void) {
        DispatchQueue.main.async {
            RunLoop.main.perform(work)
        }
    }

    /// Evaluate code signature and disk writability off the main thread so
    /// activation / launch checks never stall the UI.
    private func beginCheck(manual: Bool) {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let eligibility = Self.eligibility()
            Self.onRunLoop { [weak self] in
                guard let self else { return }
                guard eligibility == .ok else {
                    let answer = self.claimManualAnswer(manual)
                    self.busy = false
                    if answer { UpdateAlerts.presentIneligible(eligibility) }
                    return
                }
                self.startFeedCheck(manual: manual)
            }
        }
    }

    private func startFeedCheck(manual: Bool) {
        guard let current = AppVersion.current else {
            _ = claimManualAnswer(manual)
            busy = false
            return
        }
        let request = URLRequest(url: UpdateFeed.feedURL)
        session.dataTask(with: request) { [weak self] data, response, error in
            Self.onRunLoop { [weak self] in
                self?.handleCheck(data: data, response: response, error: error,
                                  current: current, manual: manual)
            }
        }.resume()
    }

    private func handleCheck(data: Data?, response: URLResponse?, error: Error?,
                             current: AppVersion, manual: Bool) {
        let manual = claimManualAnswer(manual)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        // Only a verdict starts the daily interval (`markChecked`); anything
        // else retries later the same day instead of waiting until tomorrow.
        if error == nil, status == 200 || status == 404 {
            retryNotBefore = nil
        } else {
            retryNotBefore = Date().addingTimeInterval(UpdateSchedule.retryDelay(
                retryAfter: http?.value(forHTTPHeaderField: "Retry-After"),
                rateLimitReset: http?.value(forHTTPHeaderField: "X-RateLimit-Reset")))
        }
        // 404: nothing published on this channel yet.
        if status == 404 {
            markChecked()
            busy = false
            if manual { UpdateAlerts.presentUpToDate(current) }
            return
        }
        if status == 403 || status == 429 {
            busy = false
            if manual { UpdateAlerts.presentFailure(.rateLimited) }
            return
        }
        guard error == nil, status == 200, let data else {
            busy = false
            if manual { UpdateAlerts.presentFailure(.checkFailed) }
            return
        }
        let skipped = Preferences.skippedVersion.flatMap(AppVersion.init)
        let decision = UpdateFeed.decide(
            data: data, current: current, skipped: skipped, honourSkip: !manual,
            running: ProcessInfo.processInfo.operatingSystemVersion)
        // Every case below is a verdict: the server answered.
        markChecked()
        switch decision {
        case .upToDate:
            busy = false
            if manual { UpdateAlerts.presentUpToDate(current) }
        case .skipped:
            busy = false
        case .malformed:
            busy = false
            PlumeTrace.log("update: latest.json not understood")
            if manual { UpdateAlerts.presentFailure(.checkFailed) }
        case .invalid(let version):
            busy = false
            PlumeTrace.log("update: manifest rejected for \(version)")
            if manual { UpdateAlerts.presentFailure(.invalidPackage) }
        case .unsupported(let version, let minimum):
            busy = false
            // Nothing to offer this Mac; an automatic check stays quiet.
            if manual {
                UpdateAlerts.presentLatestNeedsNewerSystem(current, newer: version, needs: minimum)
            }
        case .available(let candidate, let manifest):
            // Keep `busy = true` while the modal offer is open; `offer` clears
            // it if the user declines, or hands off to `startDownload`.
            offer(candidate, manifest: manifest, current: current, manual: manual)
        }
    }

    /// Folds a Check for Updates… chosen while this check was in flight into it.
    private func claimManualAnswer(_ manual: Bool) -> Bool {
        defer { manualAnswerWanted = false }
        return manual || manualAnswerWanted
    }

    /// A check reached a verdict: the next automatic one is due in a day.
    private func markChecked() {
        Preferences.lastUpdateCheck = Date()
        retryNotBefore = nil
    }

    private func offer(_ candidate: UpdateCandidate, manifest: UpdateManifest,
                       current: AppVersion, manual: Bool) {
        presentingOffer = true
        let choice = UpdateAlerts.presentOffer(candidate, current: current, manual: manual)
        presentingOffer = false
        switch choice {
        case .update:
            Preferences.skippedVersion = nil
            startDownload(candidate, manifest: manifest)
        case .skip:
            Preferences.skippedVersion = candidate.version.description
            busy = false
        case .later:
            busy = false
        }
    }

    // MARK: Download

    private func startDownload(_ candidate: UpdateCandidate, manifest: UpdateManifest) {
        job = (candidate, manifest)
        downloadedZip = nil
        let task = session.downloadTask(with: candidate.zipURL)
        downloadTask = task
        progress = UpdateProgressWindow(version: candidate.version) { [weak self] in
            self?.downloadTask?.cancel()
        }
        progress?.show()
        task.resume()
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                           totalBytesExpectedToWrite: Int64) {
        guard downloadTask === self.downloadTask, let job else { return }
        let total = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite : Int64(job.manifest.length)
        progress?.setFraction(Double(totalBytesWritten) / Double(max(total, 1)))
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didFinishDownloadingTo location: URL) {
        guard downloadTask === self.downloadTask,
              (downloadTask.response as? HTTPURLResponse)?.statusCode == 200
        else { return }
        // `location` is deleted as soon as this returns: move it out now.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plume-update-\(UUID().uuidString)", isDirectory: true)
        let zip = dir.appendingPathComponent("Plume.zip")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: zip)
            downloadedZip = zip
        } catch {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === downloadTask, let job else { return }
        downloadTask = nil
        if let error = error as NSError?, error.code == NSURLErrorCancelled {
            finishQuietly()
            return
        }
        guard error == nil, let zip = downloadedZip else {
            Self.onRunLoop { [weak self] in
                self?.finishWithFailure(.downloadFailed, page: job.candidate.pageURL)
            }
            return
        }
        downloadedZip = nil
        install(zip: zip, candidate: job.candidate, manifest: job.manifest)
    }

    // MARK: Install

    private func install(zip: URL, candidate: UpdateCandidate, manifest: UpdateManifest) {
        progress?.showInstalling()
        let installed = Bundle.main.bundleURL
        let staging = UpdateInstaller.stagingURL
        // Hashing, unzipping, signature verification and swapping (whose
        // fallback may remove an old `.app`) stay off the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let failure: UpdateFailure?
            do {
                guard let key = UpdateKeys.publicKey else { throw UpdateFailure.invalidPackage }
                let data = try Data(contentsOf: zip, options: .mappedIfSafe)
                try UpdateVerifier.verifyArchive(data, manifest: manifest, publicKey: key)
                let app = try UpdateInstaller.unpack(zip, into: staging)
                try UpdateInstaller.verifyBundle(app, expected: candidate.version)
                do {
                    try UpdateInstaller.swap(app, into: installed)
                } catch {
                    PlumeTrace.log("update: swap failed: \(error)")
                    throw UpdateFailure.installFailed
                }
                failure = nil
            } catch {
                PlumeTrace.log("update: install rejected: \(error)")
                UpdateInstaller.removeLeftoverStaging(at: staging)
                failure = error as? UpdateFailure ?? .invalidPackage
            }
            try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
            Self.onRunLoop { [weak self] in
                guard let self else { return }
                if let failure {
                    self.finishWithFailure(failure, page: candidate.pageURL)
                } else {
                    self.relaunch(installed: installed, staging: staging,
                                  version: candidate.version)
                }
            }
        }
    }

    /// Quit and let a detached shell delete `staging` (now holding the old app)
    /// and reopen `installed`. The running binary keeps working after its
    /// bundle moves.
    private func relaunch(installed: URL, staging: URL, version: AppVersion) {
        Preferences.pendingUpdateNotice = version.description
        do {
            try UpdateInstaller.launchRelaunchHelper(staging: staging, installed: installed)
        } catch {
            // Installed, but the relaunch helper could not be spawned to clean
            // `staging`; delete the replaced copy off the main thread before
            // finishing and prompting the user to reopen manually.
            DispatchQueue.global(qos: .utility).async {
                UpdateInstaller.removeLeftoverStaging(at: staging)
            }
            finishQuietly()
            UpdateAlerts.presentInstalledNeedsManualRelaunch(version)
            return
        }
        busy = false
        job = nil
        progress?.close()
        progress = nil
        NSApp.terminate(nil)
    }

    // MARK: Housekeeping

    private func showPostUpdateNoticeIfNeeded() {
        guard let pending = Preferences.pendingUpdateNotice else { return }
        Preferences.pendingUpdateNotice = nil
        guard let current = AppVersion.current, AppVersion(pending) == current else { return }
        let content = UNMutableNotificationContent()
        content.title = L.t("Đã cập nhật lên Plume \(current)", "Updated to Plume \(current)")
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "plume.updated", content: content, trigger: nil))
    }

    private func finishQuietly() {
        busy = false
        job = nil
        downloadTask = nil
        if let zipDir = downloadedZip?.deletingLastPathComponent() {
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: zipDir)
            }
        }
        downloadedZip = nil
        progress?.close()
        progress = nil
    }

    private func finishWithFailure(_ failure: UpdateFailure, page: URL?) {
        finishQuietly()
        UpdateAlerts.presentFailure(failure, page: page)
    }
}
