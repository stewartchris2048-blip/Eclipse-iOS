import Combine
import Foundation
import UIKit

enum CoverSelectionError: LocalizedError {
    case emptySelection

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "The selected image could not be loaded."
        }
    }
}

enum AutoJITLaunchTarget: String {
    case dashboard
    case game

    var displayName: String {
        switch self {
        case .dashboard:
            return "Dashboard"
        case .game:
            return "Game"
        }
    }
}

@MainActor
final class StikDebugAutoJITCoordinator: ObservableObject {
    @Published private(set) var status: String?

    private static let pendingTargetKey = "AutoJITPendingLaunchTarget"
    private static let requestOpenedKey = "AutoJITRequestOpened"
    private static let didLeaveForStikDebugKey = "AutoJITDidLeaveForStikDebug"
    private static let returnedFromStikDebugAtKey = "AutoJITReturnedFromStikDebugAt"
    private static let requestedAtKey = "AutoJITRequestedAt"
    private static let suppressAutomaticDashboardLaunchUntilKey = "AutoJITSuppressAutomaticDashboardLaunchUntil"

    private static let pendingRequestTimeout: TimeInterval = 120
    private static let returnSettleDelay: TimeInterval = 6
    private static let automaticDashboardLaunchCooldown: TimeInterval = 45

    var hasPendingLaunch: Bool {
        pendingTarget != nil
    }

    var shouldSuppressAutomaticDashboardLaunch: Bool {
        Date().timeIntervalSince1970 <
            UserDefaults.standard.double(forKey: Self.suppressAutomaticDashboardLaunchUntilKey)
    }

    var hasObservedStikDebugTrip: Bool {
        UserDefaults.standard.bool(forKey: Self.didLeaveForStikDebugKey)
    }

    init() {
        clearStalePendingRequestIfNeeded()
    }

    func requestJIT(
        for target: AutoJITLaunchTarget,
        scriptName: String?,
        onFailure: @escaping (UserMessage) -> Void
    ) {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            onFailure(UserMessage(title: "Auto JIT Failed", detail: "The app bundle identifier is unavailable."))
            return
        }

        guard let url = makeStikDebugURL(bundleID: bundleID, scriptName: scriptName) else {
            onFailure(UserMessage(title: "Auto JIT Failed", detail: "Unable to create the StikDebug launch URL."))
            return
        }

        pendingTarget = target
        UserDefaults.standard.set(false, forKey: Self.requestOpenedKey)
        UserDefaults.standard.set(false, forKey: Self.didLeaveForStikDebugKey)
        UserDefaults.standard.removeObject(forKey: Self.returnedFromStikDebugAtKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.requestedAtKey)
        status = "Opening StikDebug for \(target.displayName)"

        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            Task { @MainActor in
                guard let self else {
                    return
                }

                if success {
                    UserDefaults.standard.set(true, forKey: Self.requestOpenedKey)
                    self.status = "Waiting for StikDebug to return"
                } else {
                    self.clearPending()
                    onFailure(UserMessage(
                        title: "StikDebug Not Opened",
                        detail: "iOS could not open the stikjit://enable-jit URL. Confirm StikDebug is installed and closed before testing."
                    ))
                }
            }
        }
    }

    func markAppLeftForStikDebugIfPending() {
        guard hasPendingLaunch,
              UserDefaults.standard.bool(forKey: Self.requestOpenedKey) else {
            return
        }
        UserDefaults.standard.set(true, forKey: Self.didLeaveForStikDebugKey)
        status = "StikDebug is enabling JIT"
    }

    func markAppReturnedFromStikDebugIfPending() {
        guard hasPendingLaunch,
              UserDefaults.standard.bool(forKey: Self.requestOpenedKey),
              UserDefaults.standard.bool(forKey: Self.didLeaveForStikDebugKey) else {
            return
        }
        guard UserDefaults.standard.double(forKey: Self.returnedFromStikDebugAtKey) == 0 else {
            return
        }

        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: Self.returnedFromStikDebugAtKey)
        status = "Waiting for StikDebug to settle"
    }

    func noteAutomaticDashboardLaunchAttempt() {
        UserDefaults.standard.set(Date().timeIntervalSince1970 + Self.automaticDashboardLaunchCooldown,
                                  forKey: Self.suppressAutomaticDashboardLaunchUntilKey)
    }

    func clearPendingForFreshAutomaticLaunch() {
        clearPending()
        status = nil
    }

    func consumePendingLaunchIfReady() -> AutoJITLaunchTarget? {
        guard let target = pendingTarget else {
            return nil
        }
        guard UserDefaults.standard.bool(forKey: Self.requestOpenedKey) else {
            return nil
        }
        guard UserDefaults.standard.bool(forKey: Self.didLeaveForStikDebugKey) else {
            return nil
        }

        let returnedAt = UserDefaults.standard.double(forKey: Self.returnedFromStikDebugAtKey)
        guard returnedAt > 0,
              Date().timeIntervalSince1970 - returnedAt > Self.returnSettleDelay else {
            return nil
        }

        clearPending()
        status = "Launching \(target.displayName) after JIT"
        return target
    }

    func forcePendingLaunchReady() {
        guard hasPendingLaunch else {
            return
        }
        UserDefaults.standard.set(true, forKey: Self.requestOpenedKey)
        UserDefaults.standard.set(true, forKey: Self.didLeaveForStikDebugKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970 - Self.returnSettleDelay - 1,
                                  forKey: Self.returnedFromStikDebugAtKey)
        status = "Launching after StikDebug timeout"
    }

    private var pendingTarget: AutoJITLaunchTarget? {
        get {
            guard let rawValue = UserDefaults.standard.string(forKey: Self.pendingTargetKey) else {
                return nil
            }
            return AutoJITLaunchTarget(rawValue: rawValue)
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.rawValue, forKey: Self.pendingTargetKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.pendingTargetKey)
            }
        }
    }

    private func clearPending() {
        pendingTarget = nil
        UserDefaults.standard.removeObject(forKey: Self.requestOpenedKey)
        UserDefaults.standard.removeObject(forKey: Self.didLeaveForStikDebugKey)
        UserDefaults.standard.removeObject(forKey: Self.returnedFromStikDebugAtKey)
        UserDefaults.standard.removeObject(forKey: Self.requestedAtKey)
    }

    private func clearStalePendingRequestIfNeeded() {
        guard pendingTarget != nil else {
            return
        }

        let requestedAt = UserDefaults.standard.double(forKey: Self.requestedAtKey)
        guard requestedAt == 0 ||
              Date().timeIntervalSince1970 - requestedAt > Self.pendingRequestTimeout else {
            return
        }

        clearPending()
    }

    private func makeStikDebugURL(bundleID: String, scriptName: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "stikjit"
        components.host = "enable-jit"
        var queryItems = [
            URLQueryItem(name: "bundle-id", value: bundleID)
        ]
        if let scriptName {
            queryItems.append(URLQueryItem(name: "script-name", value: scriptName))
        }
        components.queryItems = queryItems
        return components.url
    }
}

@MainActor
final class EclipseJIT: ObservableObject {
    static let shared = EclipseJIT()
    static var supported: Bool {
        if #available(iOS 17.4, *) { return getenv("LC_HOME_PATH") == nil }
        return false
    }
    @Published var enabled = UserDefaults.standard.bool(forKey: "EclipseBuiltIn") {
        didSet { UserDefaults.standard.set(enabled, forKey: "EclipseBuiltIn") }
    }
    @Published private(set) var busy = false
    @Published var status = "Import a pairing file once to start JIT at app launch."
    private var token = UUID()
    private var pending: (() -> Void)?
    private var awaitingAttach = false
    private var attached = false
    private var finished = false
    private var primed = false
    private var attemptedStartup = false
    private var errorHandler: ((String) -> Void)?

    private var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StikJIT/pairingFile.plist")
    }
    var paired: Bool { FileManager.default.fileExists(atPath: file.path) }

    func importFile(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 1048576 else { throw CocoaError(.fileReadCorruptFile) }
        let data = try Data(contentsOf: url)
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              values["HostID"] != nil, values["HostPrivateKey"] != nil else {
            throw NSError(domain: "Eclipse", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Choose the pairing plist for this iPhone."])
        }
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        enabled = true
        status = "Pairing file saved on this device."
    }

    func startup(_ runtime: EmulatorCoreRuntime) {
        guard enabled, paired, !attemptedStartup, !busy, runtime.state.canLaunch else { return }
        attemptedStartup = true
        begin(runtime)
    }

    func launch(_ runtime: EmulatorCoreRuntime, failure: @escaping (String) -> Void,
                ready: @escaping () -> Void) {
        guard pending == nil else { failure("A game is already waiting for JIT."); return }
        if (finished && !UniversalJITSupport.requiresUniversalJS) || (attached && EclipseAttached()) { ready(); return }
        if busy && attached { failure("The helper disconnected. Cancel and retry in Settings."); return }
        guard !busy || awaitingAttach else { failure("Wait for helper preparation to finish."); return }
        pending = ready
        errorHandler = failure
        if !busy { begin(runtime) }
    }

    private func fail(_ message: String) {
        status = message
        awaitingAttach = false
        attached = false
        busy = false
        pending = nil
        let report = errorHandler
        errorHandler = nil
        report?(message)
    }

    private func releaseLaunch() {
        let ready = pending
        pending = nil
        errorHandler = nil
        ready?()
    }

    func begin(_ runtime: EmulatorCoreRuntime, operation: String = "enable") {
        guard !busy, runtime.state.canLaunch else { return }
        guard Self.supported else { fail("Requires iOS 17.4+ and a standalone installation."); return }
        guard EclipseCanDebug() else { fail("Sign Eclipse with get-task-allow enabled."); return }
        guard !EclipseAttached() else { fail("Another debugger is already attached."); return }
        let data: Data
        do {
            if operation == "reset" { data = Data() } else { data = try Data(contentsOf: file) }
            if operation == "enable" && !primed {
                try runtime.prepareBeforeAutoJIT()
                primed = true
            }
        } catch { fail(error.localizedDescription); return }

        attached = false
        finished = false
        busy = true
        awaitingAttach = operation == "enable"
        status = operation == "reset" ? "Clearing cached developer image…" : "Preparing StikJIT…"
        let id = UUID()
        token = id
        EclipseRunHelper(data, operation) { [weak self] message in
            Task { @MainActor in
                guard let self, self.token == id else { return }
                self.busy = false
                self.awaitingAttach = false
                if let message { self.fail(message); return }
                if operation != "enable" {
                    self.status = operation == "reset" ? "Image cache cleared." : "Device prepared."
                    return
                }
                if UniversalJITSupport.requiresUniversalJS && self.pending != nil && !self.attached {
                    self.fail("Universal.js exited before the core requested JIT. Retry from Settings.")
                    return
                }
                self.finished = true
                self.status = "StikJIT completed."
                self.releaseLaunch()
            }
        }
        // Universal.js returns only after the core requests its executable region.
        // Let the core perform that handshake while the helper is still running.
        Task { @MainActor in
            for _ in 0..<1200 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard token == id, busy else { return }
                if awaitingAttach && EclipseAttached() {
                    attached = true
                    status = "Debugger attached. Waiting for the core’s JIT request."
                    releaseLaunch()
                    return
                }
            }
            cancel()
            status = "StikJIT timed out. Check LocalDevVPN and pairing."
        }
    }

    func cancel() {
        token = UUID()
        EclipseCancelHelper()
        fail("JIT request cancelled.")
    }
}
