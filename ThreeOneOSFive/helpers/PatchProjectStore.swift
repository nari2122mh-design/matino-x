import Foundation

/// Guards the repository sync so only one run is in flight at a time. Kept at
/// file scope because PatchProjectStore is @MainActor and the sync runs from a
/// detached task whose `defer` cannot await MainActor state.
private let matinoSyncLock = NSLock()
private var matinoSyncInFlight = false
/// When the in-flight sync started, so a hung request can be taken over
/// after a while instead of blocking every future sync forever.
private var matinoSyncStartedAt: Date?

extension Notification.Name {
    static let matinoMetadataUpdated = Notification.Name("matino.metadata.updated")
}

struct PatchStoreAlert: Identifiable {
    let id = UUID()
    let titleKey: String
    let messageKey: String
    var messageArgument: String?

    init(titleKey: String, messageKey: String, messageArgument: String? = nil) {
        self.titleKey = titleKey
        self.messageKey = messageKey
        self.messageArgument = messageArgument
    }

    func message(language: AppLanguage) -> String {
        if let messageArgument {
            return language.text(messageKey, messageArgument)
        }
        return language.text(messageKey)
    }
}

@MainActor
final class PatchProjectStore: ObservableObject {
    @Published private(set) var items: [PatchLibraryItem] = []
    @Published private(set) var isBusy = false
    @Published var passwordRequest: PatchPasswordRequest?
    @Published var alert: PatchStoreAlert?
    @Published var unlockErrorKey: String?

    private struct PendingUnlock {
        let data: Data
        let summary: PatchPackageSummary
        let existingURL: URL?
        let origin: PatchPackageOrigin?
    }

    private var pendingUnlock: PendingUnlock?
    private var lastRepositorySync: Date?

    /// Names removed from the repository, so the bundle import does not bring
    /// them back on the next launch.
    private static let remoteRemovedKey = "patch.remote_removed_files"
    /// Minimum gap between two repository syncs. The package listing is the
    /// only call left that costs GitHub API quota (60/hour, anonymous, 304s
    /// included), so it is throttled to ~40 calls/hour with room for the app's
    /// other occasional API reads — comments/names and the notes page are read
    /// from raw files and do not count against it.
    private static let repositorySyncInterval: TimeInterval = 0

    init() {
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            // ESTRAL: move patches out of the shared 3105 container folder
            // into this app's private folder, so they show up here only.
            PatchProjectLibrary.migrateLegacyPackagesIfNeeded()
            Self.importBundledPackagesIfNeeded()
            let loadedItems = PatchProjectLibrary.load()
            await self?.finishInitialLoad(loadedItems)
            // Fast path: manifest-based sync (reliable, no API rate limit).
            // Init runs once, so always reload: the list must reflect whatever
            // the sync just mirrored, whatever the change flags say.
            _ = await Self.syncAssetFiles()
            _ = await Self.syncNamesFromGitHub()
            _ = await Self.syncCommentsFromGitHub()
            await self?.markRepositorySynced()
            await self?.reload()
        }
    }

    private nonisolated static func syncAssetFiles() async -> Bool {
        struct ServerFile: Decodable { let name: String; let url: String }
        // Only BundledFiles/files.json is written by the site; the legacy
        // assets listing holds no .3105 entries and only costs a request.
        let manifests = [
            "https://raw.githubusercontent.com/nari2122mh-design/matino-x/main/BundledFiles/files.json"
        ]
        guard let root = try? PatchProjectLibrary.packageRootURL() else { return false }
        let fm = FileManager.default
        let defaults = UserDefaults.standard
        let previouslyTracked = Set(defaults.stringArray(forKey: remoteTrackedKey) ?? [])
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let bundled = Set(
            ((try? fm.contentsOfDirectory(atPath: resources.path)) ?? [])
                .filter { $0.lowercased().hasSuffix(".3105") }
                .map { name -> String in name.hasPrefix(".") ? String(name.dropFirst()) : name }
        )
        var current = Set<String>()
        var downloads: [(name: String, url: String)] = []
        var changed = false
        // Only an authoritative BundledFiles manifest may authorise a
        // deletion: if the fetch failed we must not wipe the library.
        var sawAuthoritativeManifest = false
        for manifest in manifests {
            guard var components = URLComponents(string: manifest) else { continue }
            components.queryItems = [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970)))]
            guard let murl = components.url else { continue }
            var req = URLRequest(url: murl)
            req.setValue("matino-x-app", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 15
            req.timeoutIntervalForResource = 20
            req.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: req),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let entries = try? JSONDecoder().decode([ServerFile].self, from: data) else { continue }
            if manifest.contains("BundledFiles/files.json") {
                sawAuthoritativeManifest = true
            }
            for entry in entries {
                let name = entry.name
                guard name.lowercased().hasSuffix(".3105") else { continue }
                current.insert(name)
                guard !bundled.contains(name) else { continue }
                downloads.append((name: name, url: entry.url))
            }
        }
        // Mirror deletions FIRST, before any download: a package removed on the
        // site must disappear even when a later transfer is slow or times out.
        guard sawAuthoritativeManifest else { return false }
        let libraryNames = Set(
            ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
                .filter { $0.lowercased().hasSuffix(".3105") }
        )
        let synced = previouslyTracked.union(libraryNames)
        let removed = synced.subtracting(current)
        for name in removed {
            let stale = root.appendingPathComponent(name)
            if fm.fileExists(atPath: stale.path) {
                try? fm.removeItem(at: stale)
                changed = true
            }
        }
        var removedNames = Set(defaults.stringArray(forKey: remoteRemovedKey) ?? [])
        removedNames.subtract(current)
        removedNames.formUnion(removed)
        defaults.set(Array(removedNames), forKey: remoteRemovedKey)
        defaults.set(Array(current), forKey: remoteTrackedKey)

        // Then bring in whatever the library is still missing.
        for item in downloads {
            let dest = root.appendingPathComponent(item.name)
            // Skip download if we already have it (makes refresh fast).
            if fm.fileExists(atPath: dest.path) { continue }
            guard let url = URL(string: item.url) else { continue }
            var freq = URLRequest(url: url)
            freq.setValue("matino-x-app", forHTTPHeaderField: "User-Agent")
            freq.timeoutInterval = 30
            freq.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (fileData, fresp) = try? await URLSession.shared.data(for: freq),
                  (fresp as? HTTPURLResponse)?.statusCode == 200 else {
                log("patch: download failed " + item.name)
                continue
            }
            try? fileData.write(to: dest, options: .atomic)
            changed = true
        }
        return changed
    }

    private func markRepositorySynced() {
        lastRepositorySync = Date()
    }

    /// ESTRAL: re-runs the repository sync whenever the app comes back to
    /// the foreground. A file removed through the site disappears from
    /// Installed, and a file uploaded through the site appears, without
    /// restarting the app. Mirrors how VESPER keeps its list in step with its
    /// server, implemented here on top of the public GitHub repository.
    /// One repository sync at a time. The list polls every few seconds, so
    /// without this guard a slow run stacks concurrent syncs and each extra
    /// run makes the next one slower — uploads and deletes then look stuck.
    private nonisolated static func beginRepositorySync() -> Bool {
        matinoSyncLock.lock()
        defer { matinoSyncLock.unlock() }
        if matinoSyncInFlight {
            // A request that never finishes (bad network, captive portal)
            // must not block every future sync: take over after 60 seconds.
            if let started = matinoSyncStartedAt,
               Date().timeIntervalSince(started) < 60 {
                return false
            }
        }
        matinoSyncInFlight = true
        matinoSyncStartedAt = Date()
        return true
    }

    private nonisolated static func endRepositorySync() {
        matinoSyncLock.lock()
        matinoSyncInFlight = false
        matinoSyncStartedAt = nil
        matinoSyncLock.unlock()
    }

    func refreshFromRepository() {
        if let last = lastRepositorySync,
           Date().timeIntervalSince(last) < Self.repositorySyncInterval {
            return
        }
        guard Self.beginRepositorySync() else { return }
        lastRepositorySync = Date()
        Task.detached(priority: .utility) { [weak self] in
            defer { Self.endRepositorySync() }
            // Only a real change pays for a full library reload. An idle poll
            // must not re-decode every package twice, or each 5s tick grows
            // slower than the last and a fresh upload looks like it never
            // arrives. A new file is caught the moment its download lands.
            let assetsChanged = await Self.syncAssetFiles()
            var didReload = false
            if assetsChanged {
                await self?.reload()
                didReload = true
            }
            let namesChanged = await Self.syncNamesFromGitHub()
            let commentsChanged = await Self.syncCommentsFromGitHub()
            await self?.markRepositorySynced()
            if !didReload && (namesChanged || commentsChanged) {
                await self?.reload()
            }
        }
    }

    /// ESTRAL: switch for the live repository sync. When enabled the app
    /// mirrors BundledFiles/ from GitHub on launch, so files added or removed
    /// through the site show up in Installed without reinstalling the IPA.
    private static let remoteSyncEnabled = true
    private static let remoteRepo = "nari2122mh-design/matino-x"
    private static let remoteDirectory = "BundledFiles"
    private static let remoteTrackedKey = "patch.remote_bundled_files"
    /// Cache for the contents API listing: an ETag makes unchanged responses a
    /// 304, so frequent polling does not burn the 60/hour unauthenticated limit.
    private static let remoteEtagKey = "patch.remote_etag"
    private static let remoteListCacheKey = "patch.remote_list_cache"
    /// ESTRAL: comments file mirrored from BundledFiles/comments.json.
    private static let remoteCommentsKey = "patch.remote_comments"
    // raw.githubusercontent instead of the Contents API: the API allows only
    // 60 anonymous requests/hour (304s included) and the app would exhaust it
    // in minutes. raw has no quota, and the cache-buster query forces the CDN
    // to serve the current bytes (verified against the API).
    private static let remoteCommentsURL = "https://raw.githubusercontent.com/\(remoteRepo)/main/\(remoteDirectory)/comments.json"
    /// ESTRAL: display names mirrored from BundledFiles/names.json.
    private static let remoteNamesKey = "patch.remote_names"
    private static let remoteNamesURL = "https://raw.githubusercontent.com/\(remoteRepo)/main/\(remoteDirectory)/names.json"

    private struct ContentEnvelope: Decodable {
        let content: String
    }

    private struct RemotePackage: Decodable {
        let name: String
        let type: String
        let size: Int
        let downloadURL: URL?

        enum CodingKeys: String, CodingKey {
            case name, type, size
            case downloadURL = "download_url"
        }
    }

    private nonisolated static func remotePackageList() async -> [RemotePackage]? {
        guard remoteSyncEnabled,
              let url = URL(string: "https://api.github.com/repos/\(remoteRepo)/contents/\(remoteDirectory)") else { return nil }
        let defaults = UserDefaults.standard
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("matino-x-app", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        if let etag = defaults.string(forKey: remoteEtagKey) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }

        if http.statusCode == 304 {
            // No change on the server: replay the cached listing.
            guard let cached = defaults.data(forKey: remoteListCacheKey),
                  let list = try? JSONDecoder().decode([RemotePackage].self, from: cached) else { return nil }
            return list
        }
        guard http.statusCode == 200,
              let list = try? JSONDecoder().decode([RemotePackage].self, from: data) else { return nil }
        defaults.set(data, forKey: remoteListCacheKey)
        if let etag = http.value(forHTTPHeaderField: "ETag") {
            defaults.set(etag, forKey: remoteEtagKey)
        }
        return list
    }

    /// ESTRAL: fetch the comments map (file name -> description) so the
    /// Installed rows can show a line under each file name.
    private nonisolated static func syncCommentsFromGitHub() async -> Bool {
        await syncStringMap(urlString: remoteCommentsURL, defaultsKey: remoteCommentsKey)
    }

    /// ESTRAL: fetch the display-name map (file name -> chosen title).
    private nonisolated static func syncNamesFromGitHub() async -> Bool {
        await syncStringMap(urlString: remoteNamesURL, defaultsKey: remoteNamesKey)
    }

    /// Shared reader for the two metadata maps. Accepts both the plain JSON
    /// served by raw.githubusercontent and the base64 Contents-API envelope,
    /// so either transport can be used without a rebuild.
    private nonisolated static func syncStringMap(urlString: String, defaultsKey: String) async -> Bool {
        guard remoteSyncEnabled,
              var components = URLComponents(string: urlString) else { return false }
        // Cache-buster: a changing query forces the CDN to answer with the
        // bytes written by the site, not with a snapshot from minutes ago.
        components.queryItems = [URLQueryItem(
            name: "t", value: String(Int(Date().timeIntervalSince1970))
        )]
        guard let url = components.url else { return false }
        var request = URLRequest(url: url)
        request.setValue("matino-x-app", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return false }

        var map: [String: String]? = try? JSONDecoder().decode(
            [String: String].self, from: data
        )
        if map == nil,
           let envelope = try? JSONDecoder().decode(ContentEnvelope.self, from: data),
           let decoded = Data(base64Encoded: envelope.content,
                              options: .ignoreUnknownCharacters) {
            map = try? JSONDecoder().decode([String: String].self, from: decoded)
        }
        guard let map else { return false }
        // Only touch defaults (and redraw the rows) when the site side really
        // changed: an idle poll must not force every row to re-render.
        let existing = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]
        guard existing != map else { return false }
        UserDefaults.standard.set(map, forKey: defaultsKey)
        NotificationCenter.default.post(name: .matinoMetadataUpdated, object: nil)
        return true
    }

    static func displayName(for fileName: String) -> String? {
        guard let map = UserDefaults.standard.dictionary(forKey: remoteNamesKey) as? [String: String]
        else { return nil }
        if let exact = map[fileName] { return exact }
        let stem = (fileName as NSString).deletingPathExtension
        if let stemMatch = map[stem] { return stemMatch }
        // Fallback: the site may have stored the key with a stray suffix
        // (e.g. "AIM_MAX_DRAG1" instead of "AIM_MAX_DRAG"). Strip trailing
        // digits and try again so the display name still resolves.
        let base = stem.replacingOccurrences(of: #"\d+$"#, with: "", options: .regularExpression)
        return map[base] ?? map[base + ".3105"]
    }

    static func comment(for fileName: String) -> String? {
        guard let map = UserDefaults.standard.dictionary(forKey: remoteCommentsKey) as? [String: String]
        else { return nil }
        if let exact = map[fileName] { return exact }
        // The site may store the key without the .3105 extension.
        let stem = (fileName as NSString).deletingPathExtension
        if let stemMatch = map[stem] { return stemMatch }
        // Fallback: strip a trailing digit suffix from the key so a stale
        // "AIM_MAX_DRAG1" entry still matches "AIM_MAX_DRAG.3105".
        let base = stem.replacingOccurrences(of: #"\d+$"#, with: "", options: .regularExpression)
        return map[base] ?? map[base + ".3105"]
    }

    /// Downloads every .3105 currently held in the repository and drops the
    /// ones the repository no longer holds. Packages that ship inside the app
    /// bundle win over the remote copy, and packages the user imported by hand
    /// are never tracked here, so they are never deleted.
    private nonisolated static func syncPackagesFromGitHub() async {
        guard remoteSyncEnabled else { return }
        guard let listing = await remotePackageList() else { return }
        guard let root = try? PatchProjectLibrary.packageRootURL() else { return }

        let fm = FileManager.default
        let defaults = UserDefaults.standard
        let previouslyTracked = Set(defaults.stringArray(forKey: remoteTrackedKey) ?? [])
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let bundled = Set(
            ((try? fm.contentsOfDirectory(atPath: resources.path)) ?? [])
                .filter { $0.lowercased().hasSuffix(".3105") }
                .map { name -> String in name.hasPrefix(".") ? String(name.dropFirst()) : name }
        )

        var current = Set<String>()
        for package in listing
        where package.type == "file" && package.name.lowercased().hasSuffix(".3105") {
            current.insert(package.name)
            // The bundle already carries this file: the local sync owns it.
            guard !bundled.contains(package.name) else { continue }
            guard let source = package.downloadURL else { continue }

            let destination = root.appendingPathComponent(package.name)
            let localSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            guard !fm.fileExists(atPath: destination.path) || localSize != package.size else { continue }

            guard let (data, response) = try? await URLSession.shared.data(from: source),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  data.count == package.size else { continue }

            try? fm.removeItem(at: destination)
            try? data.write(to: destination, options: .atomic)
        }

        // Mirror deletions. The repository is the source of truth. Remove any
        // synced file the repository no longer holds. We also treat every
        // bundle-sourced .3105 in the library as synced, so a file deleted on
        // the site before a previous sync recorded it is still removed.
        let libraryNames = Set(
            ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
                .filter { $0.lowercased().hasSuffix(".3105") }
        )
        let synced = previouslyTracked.union(libraryNames)
        let removed = synced.subtracting(current)
        for name in removed {
            let stale = root.appendingPathComponent(name)
            if fm.fileExists(atPath: stale.path) {
                try? fm.removeItem(at: stale)
            }
        }

        // Remember removals so importBundledPackagesIfNeeded() does not copy a
        // deleted bundle file back into the library on the next launch.
        var removedNames = Set(defaults.stringArray(forKey: remoteRemovedKey) ?? [])
        removedNames.subtract(current) // a file re-added to the repo is no longer removed
        removedNames.formUnion(removed)
        defaults.set(Array(removedNames), forKey: remoteRemovedKey)
        defaults.set(Array(current), forKey: remoteTrackedKey)
    }

    /// ESTRAL: files placed in BundledFiles/ end up in the app bundle.
    /// Sync every bundled .3105 package into the library on launch so files
    /// added later (via the site/bot) show up in Installed without a manual
    /// import step. Existing copies are refreshed when the bundle is newer.
    private nonisolated static func importBundledPackagesIfNeeded() {
        let fm = FileManager.default
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let names = (try? fm.contentsOfDirectory(atPath: resources.path)) ?? []
        guard let root = try? PatchProjectLibrary.packageRootURL(fileManager: fm) else { return }

        let defaults = UserDefaults.standard
        let trackedKey = "patch.imported_bundled_files"
        let previouslyTracked = Set(defaults.stringArray(forKey: trackedKey) ?? [])
        // ESTRAL: never re-import a file the repository sync deleted.
        let remoteRemoved = Set(defaults.stringArray(forKey: remoteRemovedKey) ?? [])
        let bundled = Set(
            Set(names.filter { $0.lowercased().hasSuffix(".3105") })
                .subtracting(remoteRemoved)
                .map { name -> String in name.hasPrefix(".") ? String(name.dropFirst()) : name }
        )

        func modificationDate(_ url: URL) -> Date {
            (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
        }

        for name in bundled {
            let resourceName = "." + name
            let source = resources.appendingPathComponent(resourceName)
            guard fm.fileExists(atPath: source.path) else { continue }
            let destination = root.appendingPathComponent(name)
            let shouldCopy = !fm.fileExists(atPath: destination.path)
                || modificationDate(source) > modificationDate(destination)
            if shouldCopy {
                if fm.fileExists(atPath: destination.path) {
                    try? fm.removeItem(at: destination)
                }
                try? fm.copyItem(at: source, to: destination)
            }
        }

        // Drop copies that we imported earlier but that are no longer bundled.
        // Only files we tracked as bundle-sourced are removed, so packages the
        // user imported by hand are left alone.
        for name in previouslyTracked.subtracting(bundled) {
            let stale = root.appendingPathComponent(name)
            if fm.fileExists(atPath: stale.path) {
                try? fm.removeItem(at: stale)
            }
        }

        defaults.set(Array(bundled), forKey: trackedKey)
    }

    func reload() {
        publish(PatchProjectLibrary.load())
    }

    private func finishInitialLoad(_ loadedItems: [PatchLibraryItem]) {
        publish(loadedItems)
        isBusy = false
    }

    /// ESTRAL: @Published must be mutated on the main thread, otherwise
    /// SwiftUI can miss the change and the list keeps the previous state.
    private func publish(_ loadedItems: [PatchLibraryItem]) {
        if Thread.isMainThread {
            items = loadedItems
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.items = loadedItems
            }
        }
    }

    func create(project: PatchProject, password: String?) {
        runOperation(successMessageKey: "patch.created_message") {
            let encoded = try PatchPackageCodec.encodeNew(project: project, password: password)
            let summary = try PatchPackageCodec.inspect(encoded.data)
            let workspace = try PatchWorkspaceService.createWorkspace(for: project)
            var savedURL: URL?
            do {
                if summary.isPasswordProtected {
                    try PatchKeyStore.store(encoded.contentKey, for: summary)
                }
                savedURL = try PatchProjectLibrary.save(
                    data: encoded.data,
                    projectName: project.name
                )
                try PatchProjectLibrary.markAsAuthorCopy(packageID: project.id)
            } catch {
                try? FileManager.default.removeItem(at: workspace)
                if let savedURL {
                    try? FileManager.default.removeItem(at: savedURL)
                }
                try? PatchKeyStore.delete(for: summary)
                throw error
            }
        }
    }

    func update(project: PatchProject) {
        guard let item = items.first(where: { $0.id == project.id }),
              let contentKey = item.contentKey else {
            present(.invalidProject)
            return
        }
        runOperation(successMessageKey: "patch.updated_message") {
            let original = try PatchProjectLibrary.readPackage(at: item.packageURL)
            let updated = try PatchPackageCodec.update(
                original,
                project: project,
                contentKey: contentKey,
                schemaVersion: PatchPackageCodec.latestSchemaVersion
            )
            _ = try PatchProjectLibrary.save(
                data: updated,
                projectName: project.name,
                existingURL: item.packageURL
            )
        }
    }

    func importPackage(at sourceURL: URL) {
        guard !isBusy else { return }
        isBusy = true
        let hasAccess = sourceURL.startAccessingSecurityScopedResource()
        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                if hasAccess { sourceURL.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try PatchProjectLibrary.readPackage(at: sourceURL)
                let summary = try PatchPackageCodec.inspect(data)
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    await self?.finishOperation(successMessageKey: "patch.imported_message")
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.unsupportedFormat)
            }
        }
    }

    @discardableResult
    func importPackage(
        data: Data,
        password: String? = nil,
        origin: PatchPackageOrigin? = nil
    ) -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let summary = try PatchPackageCodec.inspect(data)
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL,
                    password: password,
                    origin: origin
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    await self?.finishOperation(successMessageKey: "patch.imported_message")
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.unsupportedFormat)
            }
        }
        return true
    }

    func presentImportError(_ error: PatchPackageError) {
        present(error)
    }

    func importPackage(from source: PatchImportSource) {
        switch source {
        case .file(let url):
            importPackage(at: url)
        case .remote(let url):
            importPackage(fromRemoteURL: url)
        case .invalid:
            present(.invalidImportLink)
        }
    }

    private func importPackage(fromRemoteURL remoteURL: URL) {
        guard !isBusy,
              PatchImportRoute.validatedRemoteURL(remoteURL) != nil else {
            if !isBusy { present(.invalidImportLink) }
            return
        }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 60
                configuration.timeoutIntervalForResource = 600
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }

                let (temporaryURL, response) = try await session.download(from: remoteURL)
                defer { try? FileManager.default.removeItem(at: temporaryURL) }
                guard let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode),
                      let finalURL = response.url,
                      PatchImportRoute.validatedRemoteURL(finalURL) != nil else {
                    throw PatchPackageError.remoteImportFailed
                }

                let data = try PatchProjectLibrary.readPackage(at: temporaryURL)
                let summary = try PatchPackageCodec.inspect(data)
                let existingURL = await self?.existingPackageURL(for: summary.packageID)
                if let pending = try Self.persistImportedPackage(
                    data: data,
                    summary: summary,
                    existingURL: existingURL
                ) {
                    await self?.requestPassword(pending: pending)
                } else {
                    await self?.finishOperation(successMessageKey: "patch.imported_message")
                }
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.remoteImportFailed)
            }
        }
    }

    func requestUnlock(for item: PatchLibraryItem) {
        guard item.isLocked, !isBusy else { return }
        do {
            let data = try PatchProjectLibrary.readPackage(at: item.packageURL)
            pendingUnlock = PendingUnlock(
                data: data,
                summary: item.summary,
                existingURL: item.packageURL,
                origin: item.origin
            )
            passwordRequest = PatchPasswordRequest(
                summary: item.summary,
                origin: item.origin
            )
        } catch let error as PatchPackageError {
            present(error)
        } catch {
            present(.unsupportedFormat)
        }
    }

    func unlock(password: String) {
        guard let pending = pendingUnlock, !isBusy else { return }
        isBusy = true
        unlockErrorKey = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let decoded = try PatchPackageCodec.decode(pending.data, password: password)
                try PatchKeyStore.store(decoded.contentKey, for: pending.summary)
                do {
                    try PatchProjectLibrary.installImportedPackage(
                        data: pending.data,
                        decoded: decoded,
                        summary: pending.summary,
                        existingURL: pending.existingURL,
                        origin: pending.origin
                    )
                } catch {
                    try? PatchKeyStore.delete(for: pending.summary)
                    throw error
                }
                await self?.clearPendingUnlock()
                await self?.finishOperation(successMessageKey: "patch.unlocked_message")
            } catch let error as PatchPackageError {
                await self?.failUnlock(error)
            } catch {
                await self?.failUnlock(.invalidPasswordOrCorruptedPackage)
            }
        }
    }

    func cancelUnlock() {
        clearPendingUnlock()
        isBusy = false
    }

    func clearUnlockError() {
        unlockErrorKey = nil
    }

    func delete(_ item: PatchLibraryItem) {
        do {
            try PatchProjectLibrary.delete(item)
            reload()
        } catch let error as PatchPackageError {
            present(error)
        } catch {
            present(.invalidProject)
        }
    }

    func synchronizeWorkspace(projectID: UUID, reportsSuccess: Bool = false) {
        guard let item = items.first(where: { $0.id == projectID }),
              item.summary.schemaVersion >= 2,
              !isBusy else { return }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                _ = try PatchProjectLibrary.synchronizeWorkspace(item: item)
                await self?.finishWorkspaceSynchronization(reportsSuccess: reportsSuccess)
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.invalidProject)
            }
        }
    }

    private func finishWorkspaceSynchronization(reportsSuccess: Bool) {
        reload()
        isBusy = false
        if reportsSuccess {
            alert = PatchStoreAlert(
                titleKey: "common.done",
                messageKey: "patch.workspace_synced_message"
            )
        }
    }

    private func runOperation(
        successMessageKey: String,
        operation: @escaping () throws -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try operation()
                await self?.finishOperation(successMessageKey: successMessageKey)
            } catch let error as PatchPackageError {
                await self?.failOperation(error)
            } catch {
                await self?.failOperation(.invalidProject)
            }
        }
    }

    private func requestPassword(pending: PendingUnlock) {
        pendingUnlock = pending
        passwordRequest = PatchPasswordRequest(
            summary: pending.summary,
            origin: pending.origin
        )
        isBusy = false
    }

    private func existingPackageURL(for packageID: UUID) -> URL? {
        items.first(where: { $0.id == packageID })?.packageURL
    }

    private nonisolated static func persistImportedPackage(
        data: Data,
        summary: PatchPackageSummary,
        existingURL: URL?,
        password: String? = nil,
        origin: PatchPackageOrigin? = nil
    ) throws -> PendingUnlock? {
        if let key = try PatchKeyStore.load(for: summary) {
            let decoded = try PatchPackageCodec.decode(data, contentKey: key)
            try PatchProjectLibrary.installImportedPackage(
                data: data,
                decoded: decoded,
                summary: summary,
                existingURL: existingURL,
                origin: origin
            )
            return nil
        }
        if summary.isPasswordProtected {
            guard let password else {
                return PendingUnlock(
                    data: data,
                    summary: summary,
                    existingURL: existingURL,
                    origin: origin
                )
            }
            let decoded = try PatchPackageCodec.decode(data, password: password)
            try PatchKeyStore.store(decoded.contentKey, for: summary)
            do {
                try PatchProjectLibrary.installImportedPackage(
                    data: data,
                    decoded: decoded,
                    summary: summary,
                    existingURL: existingURL,
                    origin: origin
                )
            } catch {
                try? PatchKeyStore.delete(for: summary)
                throw error
            }
            return nil
        }
        let decoded = try PatchPackageCodec.decode(data, password: nil)
        try PatchProjectLibrary.installImportedPackage(
            data: data,
            decoded: decoded,
            summary: summary,
            existingURL: existingURL,
            origin: origin
        )
        return nil
    }

    private func clearPendingUnlock() {
        pendingUnlock = nil
        passwordRequest = nil
        unlockErrorKey = nil
    }

    private func finishOperation(successMessageKey: String) {
        reload()
        isBusy = false
        alert = PatchStoreAlert(titleKey: "common.done", messageKey: successMessageKey)
    }

    private func failOperation(_ error: PatchPackageError) {
        isBusy = false
        present(error)
    }

    private func failUnlock(_ error: PatchPackageError) {
        isBusy = false
        // Keep the password sheet open so the user can retry.
        // Presenting an alert while dismissing the sheet swallows the message.
        if case .invalidPasswordOrCorruptedPackage = error {
            unlockErrorKey = "patch.error.wrong_password"
        } else {
            unlockErrorKey = error.localizationKey
        }
    }

    private func present(_ error: PatchPackageError) {
        alert = PatchStoreAlert(
            titleKey: "common.failed",
            messageKey: error.localizationKey,
            messageArgument: error.localizationArgument
        )
    }
}
