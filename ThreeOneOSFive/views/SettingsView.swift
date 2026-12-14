import SwiftUI

/// ESTRAL: switches that hide non-essential sections in Settings.
private enum SettingsLayout {
    static let showsFeatures = false
    static let showsWallpaperReset = false
    static let showsSocialMedia = false
    static let showsCredits = false
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var language
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var license = BaypassLicense.shared
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    @AppStorage(FeatureVisibility.cleanerStorageKey) private var cleanerEnabled = true
    @AppStorage(FeatureVisibility.developerModeStorageKey)
    private var developerModeEnabled = false
    // ESTRAL: tap the chevron on a card to show/hide its rows.
    @State private var deviceCardExpanded = true
    @State private var licenseCardExpanded = true
    @State private var iosVersionCardExpanded = true
    @State private var exitKeyCardExpanded = true

    var body: some View {
        NavigationStack {
            List {
                if SettingsLayout.showsFeatures {
                    Section {
                        Toggle(isOn: $cleanerEnabled) {
                            Label(language.text("tab.cleaner"), systemImage: "sparkles")
                        }
                        Toggle(isOn: $developerModeEnabled) {
                            Label(
                                language.text("settings.developer_mode"),
                                systemImage: "hammer.fill"
                            )
                        }
                    } header: {
                        Text(language.text("dashboard.features"))
                    } footer: {
                        Text(language.text("settings.developer_mode_footer"))
                    }
                }

                if SettingsLayout.showsWallpaperReset,
                   WallpaperFeatureSupportPolicy.isSupported(
                    major: AppInfo.versionTuple.major
                ) {
                    Section {
                        NavigationLink {
                            WallpaperResetSettingsView()
                        } label: {
                            Label(
                                language.text("wallpaper.reset"),
                                systemImage: "arrow.counterclockwise"
                            )
                        }
                    } header: {
                        Text(language.text("tab.wallpapers"))
                    } footer: {
                        Text(language.text("wallpaper.reset_settings_footer"))
                    }
                }

                Section {
                    deviceStatusCard
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                // ESTRAL: license remaining time card.
                Section {
                    licenseStatusCard
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("IOS VERSION")
                                .font(.system(.body, design: .rounded, weight: .semibold))
                                .tracking(0.5)
                            Spacer()
                            Text(appState.isSupported ? "SUPPORTED" : "UNSUPPORTED")
                                .font(.system(.body, design: .rounded, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(appState.isSupported ? Color.green : Color.red)
                            collapseChevron(isExpanded: iosVersionCardExpanded) {
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { iosVersionCardExpanded.toggle() }
                            }
                        }
                        if iosVersionCardExpanded {
                            VStack(alignment: .leading, spacing: 10) {
                                infoRow("IOS 17", "17.0 - 17.7.X")
                                infoRow("IOS 18", "18.0 - 18.7.1")
                                infoRow("IOS 26", "26.0 - 26.7.2")
                                infoRow("IOS 27", "27.0 - 27.2.1")
                            }
                            .transition(.opacity)
                        }
                    }
                    .animation(.spring(response: 0.38, dampingFraction: 0.86), value: iosVersionCardExpanded)
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(AppTheme.consoleBackground)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                if SettingsLayout.showsSocialMedia {
                    Section(language.text("settings.social_media")) {
                        creditsRow(
                            name: "GitHub",
                            role: language.text("social.github_role"),
                            url: "https://github.com/YangJiiii/3105"
                        )
                        creditsRow(
                            name: "Cộng Đồng IOSVN",
                            role: language.text("social.iosvn_role"),
                            url: "https://t.me/ioscrackvn"
                        )
                    }
                }

                if SettingsLayout.showsCredits {
                    Section(language.text("settings.credits")) {
                        creditsRow(
                            name: "YangJiii",
                            role: language.text("credit.yangjiii"),
                            url: "https://x.com/duongduong0908"
                        )
                        creditsRow(
                            name: "0xjohnnydev",
                            role: language.text("credit.filzaslop"),
                            url: "https://github.com/0xjohnnydev/FilzaSlop"
                        )
                        creditsRow(
                            name: "LeminLimez",
                            role: language.text("credit.pocket_poster"),
                            url: "https://github.com/leminlimez/Pocket-Poster"
                        )
                        creditsRow(
                            name: "CrazyMind90",
                            role: language.text("credit.sandbox_escape"),
                            url: "https://github.com/CrazyMind90"
                        )
                        creditsRow(
                            name: "forcequitOS",
                            role: language.text("credit.forcequit"),
                            url: "https://github.com/forcequitOS"
                        )
                    }
                }

                // ESTRAL: exit/deactivate card - removes the stored license key.
                Section {
                    exitKeyCard
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollIndicators(.hidden)
            // ESTRAL: smooth row-height animation when cards collapse/expand.
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: deviceCardExpanded)
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: licenseCardExpanded)
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: iosVersionCardExpanded)
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: exitKeyCardExpanded)
            .tint(AppTheme.accent)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Color.clear)
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "AppReleaseDisplayVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "1.0"
    }

    private func versionLabel(
        _ version: (beta: Int, publicBeta: Int?, build: String)
    ) -> String {
        if let publicBeta = version.publicBeta {
            return language.text(
                "settings.developer_public_beta_build",
                Int64(version.beta),
                Int64(publicBeta),
                version.build
            )
        }
        return language.text(
            "settings.developer_beta_build",
            Int64(version.beta),
            version.build
        )
    }

    /// ESTRAL: Settings card row - wide SF Pro Rounded, semibold and
    /// slightly tracked so the text reads big and spaced.
    private func infoRow(_ label: String, _ value: String, valueColor: Color = .secondary) -> some View {
        HStack {
            Text(label)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .tracking(0.5)
            Spacer()
            Text(value)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(valueColor)
        }
    }

    /// ESTRAL: glass DEVICE STATUS card - iOS version, device model and
    /// support status with icons, values bold on the right.
    private var deviceStatusCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 6) {
                Image(systemName: "shield.fill")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("DEVICE STATUS")
                    .font(.system(.body, design: .rounded, weight: .heavy))
                    .tracking(0.8)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            if deviceCardExpanded {
                VStack(alignment: .leading, spacing: 16) {
                    statusRow(icon: "apple.logo", label: "iOS", value: AppInfo.osVersion)
                    statusRow(icon: "iphone", label: "Device", value: AppInfo.displayMachineName)
                    statusRow(
                        icon: "checkmark.seal.fill",
                        label: "Support",
                        value: appState.isSupported ? "SUPPORTED" : "UNSUPPORTED",
                        valueColor: appState.isSupported ? .white : .red,
                        iconColor: appState.isSupported ? .green : .red
                    )
                }
                .transition(.opacity)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
            collapseChevron(isExpanded: deviceCardExpanded) {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { deviceCardExpanded.toggle() }
            }
            .padding(.top, 8)
            .padding(.trailing, 8)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: deviceCardExpanded)
    }

    /// ESTRAL: EXIT KEY card - key icon, label and a red capsule button.
    private var exitKeyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("EXIT KEY")
                    .font(.system(.body, design: .rounded, weight: .heavy))
                    .tracking(0.8)
                    .foregroundStyle(.white)
                Spacer()
                collapseChevron(isExpanded: exitKeyCardExpanded) {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { exitKeyCardExpanded.toggle() }
                }
            }
            if exitKeyCardExpanded {
            Button {
                license.deactivate()
            } label: {
                Text("EXIT KEY")
                    .font(.system(.body, design: .rounded, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.red.opacity(0.14), in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(Color.red.opacity(0.22), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: exitKeyCardExpanded)
    }

    /// ESTRAL: transparent LICENSE STATUS card - time left, validity
    /// period and the masked license key.
    private var licenseStatusCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("LICENSE STATUS")
                    .font(.system(.body, design: .rounded, weight: .heavy))
                    .tracking(0.8)
                    .foregroundStyle(.white)
                Spacer()
                collapseChevron(isExpanded: licenseCardExpanded) {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { licenseCardExpanded.toggle() }
                }
            }
            if licenseCardExpanded {
                VStack(alignment: .leading, spacing: 16) {
                    statusRow(
                        icon: "clock.arrow.circlepath",
                        label: "Time left",
                        value: license.remainingTimeText == "Lifetime" ? "UNLIMITED" : license.remainingTimeText
                    )
                    if let duration = license.licenseDuration {
                        statusRow(icon: "calendar.badge.checkmark", label: "Valid for", value: duration)
                    }
                    statusRow(icon: "number", label: "Key", value: maskedLicenseKey)
                }
                .transition(.opacity)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: licenseCardExpanded)
    }

    /// First two and last four characters of the key, bullets between.
    private var maskedLicenseKey: String {
        guard let key = license.storedKey, !key.isEmpty else { return "—" }
        guard key.count > 6 else { return "••••" }
        return "\(key.prefix(2))••••\(key.suffix(4))"
    }

    /// ESTRAL: small chevron (^ expanded / v collapsed) to show or hide
    /// a card's rows.
    private func collapseChevron(isExpanded: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chevron.up")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.85))
                .rotationEffect(.degrees(isExpanded ? 0 : 180))
                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: isExpanded)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Hide card" : "Show card")
    }

    private func statusRow(
        icon: String,
        label: String,
        value: String,
        valueColor: Color = .white,
        iconColor: Color = .white
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(iconColor)
                .frame(width: 28, alignment: .center)
            Text(label)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(.body, design: .rounded, weight: .bold))
                .foregroundStyle(valueColor)
        }
    }

    @ViewBuilder
    private func creditsRow(name: String, role: String, url: String) -> some View {
        if let destination = URL(string: url) {
            Link(destination: destination) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name)
                            .font(.system(.headline, design: .rounded))
                            .foregroundStyle(.primary)
                        Text(role)
                            .font(.system(.caption, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 28, height: 28)
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel(language.text("accessibility.open_profile", name))
        }
    }
}
