import SwiftUI
import UIKit
import AVKit
import AVFoundation

@main
struct ThreeOneOSFiveApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var patchDraftCoordinator = PatchDraftCoordinator()
    @StateObject private var fileOperationCoordinator = FileOperationCoordinator()
    @StateObject private var patchStore = PatchProjectStore()
    @StateObject private var repositoryStore = PackageRepositoryStore()
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    @State private var showOnboarding = OnboardingStore.shouldShow()
    @State private var showAttribution = false
    @State private var showSplash = true
    @State private var updateOffer: AppUpdateChecker.Offer?
    @StateObject private var license = BaypassLicense.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var remote = RemoteControl.shared

    init() {
        setupLogCapture()
        Self.setupRoundedBarFonts()
        log("app: ESTRAL launching — iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) \(AppInfo.machineName)")
        SandboxAccess.prepare()
    }

    /// ESTRAL: UIKit bars (tab bar, navigation bar) do not inherit the
    /// SwiftUI rounded font, so set their title fonts explicitly.
    /// Falls back to a system font if a rounded PostScript name is absent.
    private static func setupRoundedBarFonts() {
        func rounded(_ name: String, weight: UIFont.Weight, size: CGFloat) -> UIFont {
            UIFont(name: name, size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        }

        let tabFont = rounded("SFProRounded-Semibold", weight: .semibold, size: 10.5)
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.stackedLayoutAppearance.normal.titleTextAttributes = [.font: tabFont]
        appearance.stackedLayoutAppearance.selected.titleTextAttributes = [.font: tabFont]
        appearance.inlineLayoutAppearance.normal.titleTextAttributes = [.font: tabFont]
        appearance.inlineLayoutAppearance.selected.titleTextAttributes = [.font: tabFont]
        appearance.sideBarLayoutAppearance.normal.titleTextAttributes = [.font: tabFont]
        appearance.sideBarLayoutAppearance.selected.titleTextAttributes = [.font: tabFont]
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance

        UINavigationBar.appearance().titleTextAttributes = [
            .font: rounded("SFProRounded-Semibold", weight: .semibold, size: 17)
        ]
        UINavigationBar.appearance().largeTitleTextAttributes = [
            .font: rounded("SFProRounded-Bold", weight: .bold, size: 34)
        ]
    }

    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .english
    }

    private var contentAllowed: Bool {
        !showOnboarding && license.isActivated && (!remote.tokenRequired || remote.tokenUnlocked)
    }

    private func checkForUpdate() {
        Task {
            guard let offer = await AppUpdateChecker.check() else { return }
            await MainActor.run { updateOffer = offer }
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                    .environmentObject(appState)
                    .environmentObject(patchDraftCoordinator)
                    .environmentObject(fileOperationCoordinator)
                    .environmentObject(patchStore)
                    .environmentObject(repositoryStore)
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .opacity(contentAllowed ? 1 : 0)
                    .allowsHitTesting(contentAllowed)

                if showOnboarding && license.isActivated {
                    OnboardingView {
                        OnboardingStore.markCompleted()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                            showOnboarding = false
                        }
                        appState.detectSupport()
                        checkForUpdate()
                    }
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.98))
                    )
                    .zIndex(1)
                }

                if !license.isActivated {
                    BaypassActivationView()
                        .zIndex(2)
                }

                if remote.tokenRequired && !remote.tokenUnlocked {
                    MatinoTokenGateView()
                        .environmentObject(remote)
                        .zIndex(5)
                }

                if showSplash {
                    SplashView()
                        .zIndex(3)
                        .allowsHitTesting(false)
                }

                if remote.alertMessage != nil || remote.lockedMessage != nil {
                    RemoteMessageCard(
                        title: remote.lockedMessage != nil ? "UPDATE REQUIRED" : "ESTRAL",
                        message: remote.lockedMessage ?? remote.alertMessage ?? "",
                        isLock: remote.lockedMessage != nil,
                        onDismiss: { remote.alertMessage = nil }
                    )
                    .zIndex(4)
                }



            }
            .preferredColorScheme(.dark)
            .displayIdentityAttribution(isPresented: $showAttribution, enabled: !showOnboarding && license.isActivated)
            .sheet(isPresented: $showAttribution) {
                DisplayAttributionSheet()
            }
            .alert(item: $updateOffer) { offer in
                Alert(
                    title: Text(language.text("update.title")),
                    message: Text(language.text("update.message", offer.version)),
                    primaryButton: .default(Text(language.text("update.agree"))) {
                        UIApplication.shared.open(offer.url)
                    },
                    secondaryButton: .cancel(Text(language.text("update.dismiss"))) {
                        AppUpdateChecker.dismiss(version: offer.version)
                    }
                )
            }
            .onAppear {
                license.checkLocalExpiry()
                license.revalidateStoredKey()
                remote.check()
                if !showOnboarding && license.isActivated {
                    appState.detectSupport()
                    checkForUpdate()
                }
            }
            .onChange(of: license.isActivated) { active in
                // After a kicked device re-enters its key, re-check the site
                // immediately so a key still listed for kicking is sent back
                // to this screen instead of staying in for a whole session.
                if active { remote.check() }
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active, !showOnboarding else { return }
                // A license that ran out while the app was open must send the
                // user back to the key screen on the next foreground event.
                license.checkLocalExpiry()
                guard license.isActivated else { return }
                appState.detectSupport()
                // A key moved to another device must be revoked when we return
                // to the foreground, not only once at launch.
                license.revalidateStoredKey()
                remote.check()
            }
            // Keep enforcing the license clock even when the app stays open.
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
                license.checkLocalExpiry()
            }
            .onOpenURL { url in
                patchDraftCoordinator.presentImport(url)
            }
        }
    }
}

class AppState: ObservableObject {
    @Published var exploitStatus: ExploitStatus = .notStarted
    @Published var unsupportedMessage: String?
    @Published var kernelExploitRunning = false

    private var autoRunAttempted = false

    var kernelExploitApplicable: Bool {
        KernelExploit.isApplicable(
            major: AppInfo.versionTuple.major,
            minor: AppInfo.versionTuple.minor,
            patch: AppInfo.versionTuple.patch,
            build: AppInfo.osBuild
        )
    }

    var isSupported: Bool { unsupportedMessage == nil }

    func detectSupport() {
        let v = AppInfo.versionTuple
        let supported = ExploitSupportPolicy.isSupported(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
#if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--simulate-access") {
            exploitStatus = .success(method: "Simulator preview")
        }
#endif

        unsupportedMessage = supported ? nil : "iOS \(AppInfo.osVersion) (\(AppInfo.osBuild))"
        if let unsupportedMessage {
            exploitStatus = .unsupported(unsupportedMessage)
            return
        }

        let applicable = KernelExploit.isApplicable(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
        guard applicable else { return }

        refreshKernelExploitStatus()
        maybeAutoRunKernelExploit()
    }

    private func maybeAutoRunKernelExploit() {
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed,
              !autoRunAttempted else { return }
        autoRunAttempted = true
        log("app: starting kernel exploit automatically")
        runKernelExploitIfNeeded()
    }

    private func refreshKernelExploitStatus() {
        guard !kernelExploitRunning else { return }

        // iOS < 26: kernel R/W success persists (no sandbox probe)
        // iOS >= 26: verify full sandbox escape is still active
        if KernelExploit.requiresSandboxEscape {
            if KernelExploit.hasSandboxAccess() {
                if !exploitStatus.isSuccess {
                    exploitStatus = .success(method: "kexploit")
                    log("app: existing sandbox access is still active; skipping kernel exploit")
                }
            } else if exploitStatus.isSuccess {
                exploitStatus = .notStarted
                log("app: sandbox access is no longer active")
            }
        }
    }

    func runKernelExploitIfNeeded() {
        refreshKernelExploitStatus()
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed else { return }
        kernelExploitRunning = true
        exploitStatus = .notStarted
        log("app: running kernel exploit on background...")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = KernelExploit.run()
            DispatchQueue.main.async {
                self.kernelExploitRunning = false
                if ok {
                    self.exploitStatus = .success(method: "kexploit")
                    if KernelExploit.requiresSandboxEscape {
                        log("app: kernel exploit success — sandbox access verified")
                    } else {
                        log("app: kernel exploit success — kernel access active")
                    }
                } else {
                    self.exploitStatus = .failed(method: "kexploit", code: -1)
                    log("app: kernel exploit failed — relaunch the app before retrying")
                }
            }
        }
    }
}

/// ESTRAL: launch splash - static black image in place of the old snow video.
/// The base stays clear so the app underneath remains visible.
struct SplashView: View {
    private static let blackImage: UIImage = {
        let size = CGSize(width: 1, height: 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }()

    var body: some View {
        ZStack {
            Color.clear.ignoresSafeArea()
            Image(uiImage: Self.blackImage)
                .resizable()
                .ignoresSafeArea()
                .blendMode(.screen)
                .opacity(0.6)
        }
    }
}

// ESTRAL: animated strip shown across all tabs (AIM/HOLOGRAM/SKIN/Settings).



// MARK: - Remote control from the secure console (build lock + owner message)

struct RemoteCommand: Codable {
    let activeBuildID: String?
    let targetBuildID: String?
    let message: String?
    let messageID: String?
    let sound: String?
    let disabled: Bool?
    let updateMessage: String?
    /// License keys to send back to the key-entry screen (remote kick).
    /// Only devices using one of these keys are affected.
    var kickKeys: [String]?
    /// Automatic mode: every device whose key is NOT in allowedKeys is sent
    /// back to the key-entry screen without any manual kick on the site.
    var autoKick: Bool?
    var allowedKeys: [String]?
    /// Optional gate token: everyone must enter it before using the app.
    var accessToken: String?
}

final class RemoteControl: ObservableObject {
    static let shared = RemoteControl()

    @Published var alertMessage: String?
    @Published var lockedMessage: String?
    @Published private(set) var tokenRequired = false
    @Published private(set) var tokenUnlocked = true

    private let controlURL = URL(string:
        "https://raw.githubusercontent.com/nari2122mh-design/matino-x/main/BundledFiles/app_control.json")!
    private let lastMessageKey = "matino.remote.lastMessageID"
    private let commandCacheKey = "matino.remote.command"

    /// Unique id of this IPA, written into the bundle by the build workflow.
    var buildID: String {
        let names = ["build_id", ".build_id"]
        for name in names {
            if let url = Bundle.main.url(forResource: name, withExtension: "txt"),
               let text = try? String(contentsOf: url).trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty { return text }
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }

    func check() {
        var request = URLRequest(url: controlURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self else { return }
            if let data,
               let command = try? JSONDecoder().decode(RemoteCommand.self, from: data) {
                // Cache the last command so deleting it from the site does
                // not hide it from the device.
                UserDefaults.standard.set(data, forKey: self.commandCacheKey)
                DispatchQueue.main.async { self.apply(command) }
            } else if let cached = UserDefaults.standard.data(forKey: self.commandCacheKey),
                      var command = try? JSONDecoder().decode(RemoteCommand.self, from: cached) {
                // Never replay a stale kick from the offline cache: if the
                // owner removes a key from the site, an offline device must
                // not be kicked again using last week's command.
                command.kickKeys = nil
                command.autoKick = nil
                DispatchQueue.main.async { self.apply(command) }
            }
        }.resume()
    }

    private func apply(_ command: RemoteCommand) {
        // Optional access token from the site. The app stays locked until the
        // same token is typed once; it is then remembered on this device.
        let required = command.accessToken?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if required.isEmpty {
            tokenRequired = false
            tokenUnlocked = true
        } else {
            tokenRequired = true
            UserDefaults.standard.set(required, forKey: "matino.required.token")
            let saved = UserDefaults.standard.string(forKey: "matino.access.token") ?? ""
            tokenUnlocked = saved == required
        }
        // Remote kick: only the device whose stored license key is listed on
        // the site is sent back to the key-entry screen. The owner's key is
        // not in the list, so their app keeps working normally. No popup and
        // no forced update banner — just the activation screen again.
        if let keys = command.kickKeys,
           let mine = BaypassLicense.shared.storedKey?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !mine.isEmpty,
           keys.contains(where: {
               $0.trimmingCharacters(in: .whitespacesAndNewlines)
                   .caseInsensitiveCompare(mine) == .orderedSame
           }) {
            BaypassLicense.shared.deactivate()
            return
        }
        // Automatic kick: only the owner's keys (listed on the site) are let
        // in. Any other device is sent back to the key screen by itself, on
        // launch and as soon as it tries a key. An empty allowlist disables
        // this mode, so a fresh install can never lock everybody out.
        if command.autoKick == true {
            let allowed = (command.allowedKeys ?? []).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            if !allowed.isEmpty,
               let mine = BaypassLicense.shared.storedKey?
                   .trimmingCharacters(in: .whitespacesAndNewlines),
               !mine.isEmpty,
               !allowed.contains(where: {
                   $0.caseInsensitiveCompare(mine) == .orderedSame
               }) {
                BaypassLicense.shared.deactivate()
                return
            }
        }
        if command.disabled == true {
            BaypassLicense.shared.deactivate()
            return
        }
        if let active = command.activeBuildID, !active.isEmpty, active != buildID {
            let custom = (command.updateMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            lockedMessage = custom.isEmpty
                ? "You must update ESTRAL to the latest version."
                : custom
            BaypassLicense.shared.deactivate()
            return
        }
        if let target = command.targetBuildID, !target.isEmpty, target != buildID { return }
        if command.message != nil, (command.targetBuildID ?? "").isEmpty { return }
        if let message = command.message, !message.isEmpty {
            let id = command.messageID ?? message
            if UserDefaults.standard.string(forKey: lastMessageKey) != id {
                UserDefaults.standard.set(id, forKey: lastMessageKey)
                alertMessage = message
                playSound(command.sound)
            }
        }
    }

    /// Compare a typed token with the one published on the site.
    func unlock(token: String) -> Bool {
        guard tokenRequired else { return true }
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return false }
        let required = UserDefaults.standard.string(forKey: "matino.required.token") ?? ""
        guard typed == required else { return false }
        UserDefaults.standard.set(typed, forKey: "matino.access.token")
        tokenUnlocked = true
        return true
    }

    var lockedBinding: Binding<Bool> {
        Binding(get: { self.lockedMessage != nil }, set: { if !$0 { self.lockedMessage = nil } })
    }

    var messageBinding: Binding<Bool> {
        Binding(get: { self.alertMessage != nil }, set: { if !$0 { self.alertMessage = nil } })
    }

    private func playSound(_ name: String?) {
        let parts: [String]?
        switch name {
        case "tap": parts = EmbeddedMedia.tap
        case "applied": parts = EmbeddedMedia.applied
        case "restored": parts = EmbeddedMedia.restored
        default: parts = nil
        }
        guard let parts, let url = EmbeddedMedia.url(parts, filename: (name ?? "tap") + ".m4a") else { return }
        let player = try? AVAudioPlayer(contentsOf: url)
        player?.prepareToPlay()
        player?.play()
    }
}



// MARK: - Remote message card (persistent, custom design)

struct RemoteMessageCard: View {
    @Environment(\.openURL) private var openURL
    let title: String
    let message: String
    let isLock: Bool
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.black)
                        .frame(width: 62, height: 62)
                    Image(systemName: isLock ? "arrow.up.circle.fill" : "bell.fill")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
                .padding(.top, 24)

                Text(title)
                    .font(.system(size: 21, weight: .heavy, design: .rounded))
                    .tracking(0.6)
                    .padding(.top, 18)

                Text(message)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
                    .padding(.bottom, 22)

                Divider()
                    .background(Color.white.opacity(0.12))

                if isLock {
                    Text("INSTALL THE LATEST IPA TO CONTINUE")
                        .font(.system(.caption2, design: .rounded, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.orange)
                        .padding(.vertical, 17)
                } else {
                    VStack(spacing: 10) {
                        Button {
                            if let link = URL(string: "https://t.me/DYNASTY_212") {
                                openURL(link)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "paperplane.fill")
                                Text("OWNER TELEGRAM  @DYNASTY_212")
                            }
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(white: 0.12))
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)

                        Button(action: { onDismiss?() }) {
                            Text("OK")
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
            .frame(maxWidth: 350)
            .background(AppTheme.consoleBackground)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.6), radius: 30, y: 10)
            .padding(.horizontal, 28)
        }
    }
}

/// Full-screen gate shown when the site publishes an access token.
struct MatinoTokenGateView: View {
    @EnvironmentObject private var remote: RemoteControl
    @State private var token = ""
    @State private var error = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 38, weight: .light, design: .rounded))
                    .foregroundStyle(.white)
                Text("ACCESS TOKEN")
                    .font(.system(size: 22, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("Enter the token to open ESTRAL.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                SecureField("TOKEN", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .padding(.horizontal, 24)
                if !error.isEmpty {
                    Text(error)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.red)
                }
                Button {
                    if remote.unlock(token: token) {
                        error = ""
                        token = ""
                    } else {
                        error = "Wrong token. Try again."
                    }
                } label: {
                    Text("UNLOCK")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .frame(maxWidth: 220, minHeight: 44)
                        .foregroundStyle(.black)
                        .background(Color.white, in: Capsule())
                }
            }
        }
    }
}
