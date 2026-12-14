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
                        infoRow(
                            language.text("settings.current_version"),
                            language.text(appState.isSupported ? "settings.supported" : "settings.unsupported"),
                            valueColor: appState.isSupported ? .green : .red
                        )
                        infoRow("iOS 17", ExploitSupportPolicy.verifiedIOS17Range)
                        infoRow("iOS 18", ExploitSupportPolicy.verifiedIOS18Range)
                        infoRow("iOS 26", ExploitSupportPolicy.verifiedIOS26BadQueryRange)
                        infoRow("iOS 26.7", ExploitSupportPolicy.verifiedIOS26WorseQueryRange)
                        infoRow("iOS 27", ExploitSupportPolicy.verifiedIOS27Range)
                        infoRow("iOS 27", ExploitSupportPolicy.verifiedIOS27Range)
                    }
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

                // ESTRAL: exit/deactivate button - removes the stored license key.
                Section {
                    Button(role: .destructive) {
                        license.deactivate()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                                .font(.system(size: 18, weight: .semibold, design: .rounded))
                            Text("EXIT")
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                            Spacer()
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollIndicators(.hidden)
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
            }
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
    }

    /// First two and last four characters of the key, bullets between.
    private var maskedLicenseKey: String {
        guard let key = license.storedKey, !key.isEmpty else { return "—" }
        guard key.count > 6 else { return "••••" }
        return "\(key.prefix(2))••••\(key.suffix(4))"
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
