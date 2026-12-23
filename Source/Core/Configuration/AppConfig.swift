//
//  AppConfig.swift
//  Maktabah
//
//  Created by MacBook on 25/12/25.
//

import Foundation
import OSLog
import Synchronization
#if canImport(AppKit)
import AppKit
#elseif canImport(iOS)
import UIKit
#endif

enum AppConfig {
    static let storageKey = "selected_shamela_bookmark" // Ubah key agar fresh
    static let annotationsAndResultsFolder = "annotations_FolderPath"
    static let bundleModeKey = "use_bundle_database_mode"
    static let customDatabaseFolderKey = "custom_database_folder_bookmark"
    static let bookDownloadBaseURLKey = "book_download_base_url"
    static let bookReleaseBaseURLKey = "book_release_base_url"
    static let bookIndexURLKey = "book_index_url"
    static let appcastURLKey = "appcast_url"
    static var fm: FileManager { .default }
    private struct CachedBookmark: Sendable {
        let data: Data
        let url: URL
        let didStartAccess: Bool
    }

    private struct ResolvedPathState: Sendable {
        var cache: [String: CachedBookmark] = [:]
        var retiredURLs: [URL] = []

        mutating func retireCachedEntry(for key: String, unlessSameAs currentURL: URL? = nil) {
            guard let previous = cache.removeValue(forKey: key),
                  previous.didStartAccess
            else { return }
            if let currentURL, (previous.url as NSURL) === (currentURL as NSURL) {
                return
            }
            retiredURLs.append(previous.url)
        }
    }

    private static let resolvedPathState = Mutex(ResolvedPathState())
    private static let bookmarkResolveLock = NSLock()

    /// Target FTS index version
    static let currentFtsVersion: Int = 5

    // MARK: - Archive Cache Path (untuk Bundle Mode)

    /// Path untuk archive files saat menggunakan Bundle Mode
    /// Located at: ~/Library/Application Support/Maktabah/Caches/
    static var archiveCachePath: String? {
        guard let appSupport = appSupportDir else { return nil }
        let cachePath = appSupport.appendingPathComponent("Caches", isDirectory: true)

        do {
            if !fm.fileExists(atPath: cachePath.path) {
                try fm.createDirectory(at: cachePath, withIntermediateDirectories: true)
            }
            return cachePath.path
        } catch {
            Logger.app.error("Error creating archive cache directory: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Custom Database Path

    /// Path ke custom folder yang dipilih user
    /// Ketika user memilih folder, SEMUA files (main, special, archives) di sini
    static var customDatabasePath: String? {
        guard let folderUrl = resolvedPath(for: customDatabaseFolderKey) else { return nil }
        return folderUrl.path
    }

    // MARK: - Bundle Mode Flag

    /// True jika aplikasi sedang menggunakan Bundle Mode (database dari bundle)
    static var isUsingBundleMode: Bool {
        get {
            UserDefaults.standard.bool(forKey: bundleModeKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: bundleModeKey)
        }
    }

    // MARK: - Helper: Get appropriate path untuk database files (main.sqlite, special.sqlite)

    /// Return path untuk main.sqlite dan special.sqlite
    /// - Bundle Mode: ~/Library/Application Support/Maktabah/Caches/
    ///   (diunduh saat first launch, bukan di-bundle ke .app)
    /// - Custom Mode: {custom_folder}/Files/
    static var databaseFilesPath: String? {
        // 1. Jika custom folder ada, gunakan itu
        if let customPath = customDatabasePath {
            return "\(customPath)/Files"
        }

        // 2. Bundle Mode → Caches/ (downloaded)
        if isUsingBundleMode {
            return coreDatabasePath
        }

        // 3. Fallback tidak ada
        return nil
    }

    // MARK: - Core Release Config

    static let coreReleaseTagKey = "core_release_tag"
    static let coreReleaseBaseURLKey = "core_release_base_url"

    /// Tag release GitHub untuk core database (main.sqlite + special.sqlite).
    /// Default: "v0-core". Override via UserDefaults key: core_release_tag
    static var coreReleaseTag: String? {
        if let raw = UserDefaults.standard.string(forKey: coreReleaseTagKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
        {
            return raw
        }
        return "v1.0-core"
    }

    /// Base URL GitHub Releases untuk core database.
    /// Default: https://github.com/bismillah-100/Kitab/releases/download
    /// Override via UserDefaults key: core_release_base_url
    static var coreReleaseBaseURL: URL? {
        if let raw = UserDefaults.standard.string(forKey: coreReleaseBaseURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty, let url = URL(string: raw)
        {
            return url
        }
        return URL(string: "https://github.com/bismillah-100/Kitab/releases/download")
    }

    // MARK: - Core Database Path (Caches/)

    /// Folder untuk menyimpan main.sqlite + special.sqlite yang diunduh.
    /// Hanya relevan untuk Bundle Mode.
    /// Path: ~/Library/Application Support/Maktabah/Caches/
    static var coreDatabasePath: String? {
        guard !hasCustomDatabaseFolder() else { return nil }
        return archiveCachePath
    }

    // MARK: - Helper: Database File Paths

    static var mainDatabasePath: String? {
        guard let base = databaseFilesPath else { return nil }
        return "\(base)/main.sqlite"
    }

    static var specialDatabasePath: String? {
        guard let base = databaseFilesPath else { return nil }
        return "\(base)/special.sqlite"
    }

    static func nonWritableCoreDatabaseFiles(fileManager: FileManager = .default) -> [String] {
        LiveConfigurationProvider().nonWritableCoreDatabaseFiles(fileManager: fileManager)
    }

    static func formattedNonWritableLocations(_ locations: [String], limit: Int = 5) -> String {
        let effectiveLimit = max(1, limit)
        guard locations.count > effectiveLimit else {
            return locations.joined(separator: ", ")
        }
        let shown = locations.prefix(effectiveLimit).joined(separator: ", ")
        return "\(shown) … (+\(locations.count - effectiveLimit))"
    }

    // MARK: - Helper: Get appropriate path untuk archive files (1-20.sqlite)

    /// Return path untuk archive files
    /// - Bundle Mode: ~/Library/Application Support/Maktabah/Caches/
    /// - Custom Mode: {custom_folder}/
    static var archiveFilesPath: String? {
        // 1. Jika custom folder ada, gunakan itu (archives di root folder custom)
        if let customPath = customDatabasePath {
            return customPath
        }

        // 2. Jika Bundle Mode, gunakan cache path
        if isUsingBundleMode, let cachePath = archiveCachePath {
            return cachePath
        }

        // 3. Fallback tidak ada
        return nil
    }

    static func archiveDatabasePath(archiveId: Int) -> String? {
        guard let base = archiveFilesPath else { return nil }
        return "\(base)/\(archiveId).sqlite"
    }

    static func archiveFtsDatabasePath(archiveId: Int) -> String? {
        guard let base = archiveFilesPath else { return nil }
        return "\(base)/\(archiveId)_fts.sqlite"
    }

    // MARK: - Helper: Get appropriate path untuk buku hasil split (per-kitab)

    static let booksDirectoryName = "Books"

    /// Return path untuk file kitab tunggal (bkid.sqlite)
    /// - Bundle Mode: ~/Library/Application Support/Maktabah/Caches/Books/
    /// - Custom Mode: {custom_folder}/Books/
    static var bookFilesPath: String? {
        bookFilesPath(createIfMissing: true)
    }

    static func bookFilesPath(createIfMissing: Bool) -> String? {
        let base: String? = if let customPath = customDatabasePath {
            customPath
        } else if isUsingBundleMode {
            createIfMissing
                ? archiveCachePath
                : appSupportDir?.appendingPathComponent("Caches", isDirectory: true).path
        } else {
            nil
        }

        guard let base else { return nil }
        let path = URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent(booksDirectoryName, isDirectory: true)
            .path
        return createIfMissing ? ensureDirectoryExists(at: path) : (fm.fileExists(atPath: path) ? path : nil)
    }

    // MARK: - Download Base URL (per-kitab)

    /// Legacy fallback base URL (direct file hosting).
    /// Jika tidak diset, fallback ini tidak digunakan.
    /// Override via UserDefaults key: book_download_base_url
    static var bookDownloadBaseURL: URL? {
        if let raw = UserDefaults.standard.string(forKey: bookDownloadBaseURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let url = URL(string: raw)
        {
            return url
        }
        return nil
    }

    static var hasCustomBookDownloadBaseURL: Bool {
        if let raw = UserDefaults.standard.string(forKey: bookDownloadBaseURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        {
            return !raw.isEmpty
        }
        return false
    }

    // MARK: - GitHub Releases (per-kitab)

    /// Base URL untuk download asset GitHub Releases.
    /// Default: https://github.com/bismillah-100/Kitab/releases/download
    /// Override via UserDefaults key: book_release_base_url
    static var bookReleaseBaseURL: URL? {
        if let raw = UserDefaults.standard.string(forKey: bookReleaseBaseURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let url = URL(string: raw)
        {
            return url
        }
        return URL(string: "https://github.com/bismillah-100/Kitab/releases/download")
    }

    /// URL index.json (mapping bkid -> release tag + filename).
    /// Default: https://raw.githubusercontent.com/bismillah-100/Kitab/main/index.json
    /// Override via UserDefaults key: book_index_url
    static var bookIndexURL: URL? {
        if let raw = UserDefaults.standard.string(forKey: bookIndexURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let url = URL(string: raw)
        {
            return url
        }
        return URL(string: "https://raw.githubusercontent.com/bismillah-100/Kitab/main/index.json")
    }

    // MARK: - Core Database Update Check (version.txt based, cached 6 months)

    static let coreVersionURLKey = "core_version_url"
    static let lastCoreVersionCheckKey = "last_core_version_check"
    static let cachedCoreVersionKey = "cached_core_version"

    /// URL untuk version.txt di GitHub
    /// Default: https://raw.githubusercontent.com/bismillah-100/Kitab/main/version.txt
    static var coreVersionURL: URL? {
        if let raw = UserDefaults.standard.string(forKey: coreVersionURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let url = URL(string: raw)
        {
            return url
        }
        return URL(string: "https://raw.githubusercontent.com/bismillah-100/Kitab/main/version.txt")
    }

    /// Interval cache: 6 bulan dalam detik
    private static let coreVersionCacheInterval: TimeInterval = 180 * 24 * 60 * 60 // ~6 bulan

    /// Cek apakah perlu check versi terbaru (throttle 6 bulan, dinonaktifkan jika auto-check off)
    static var shouldCheckCoreVersion: Bool {
        if !UserDefaults.standard.enableAutoCoreVersionCheck {
            return false
        }

        guard let lastCheck = UserDefaults.standard.object(forKey: lastCoreVersionCheckKey) as? Date else {
            return true
        }
        return Date().timeIntervalSince(lastCheck) >= coreVersionCacheInterval
    }

    /// Versi core yang di-cache (tag)
    static var cachedCoreVersion: String? {
        get { UserDefaults.standard.string(forKey: cachedCoreVersionKey) }
        set { UserDefaults.standard.set(newValue, forKey: cachedCoreVersionKey) }
    }

    /// Versi core dalam bentuk Double (e.g., 1.1) untuk kemudahan komparasi angka
    static var cachedCoreVersionDouble: Double? {
        // 1. Pastikan string versi tidak nil
        guard let versionString = cachedCoreVersion else { return nil }

        // 2. Ambil hanya pola angka dan titik (misal: "1.1" dari "v1.1-core")
        let regex = /[0-9]+\.[0-9]+/
        if let match = versionString.firstMatch(of: regex) {
            return Double(match.output)
        }

        // Jika format string tidak sesuai pola angka desimal
        return nil
    }

    /// Tandai telah selesai check versi
    static func markCoreVersionCheckDone(newVersion: String?) {
        if let v = newVersion {
            UserDefaults.standard.set(Date(), forKey: lastCoreVersionCheckKey)
            UserDefaults.standard.set(v, forKey: cachedCoreVersionKey)
        }
    }

    /// Force refresh: hapus cache dan check ulang
    static func forceRefreshCoreVersion() {
        UserDefaults.standard.removeObject(forKey: lastCoreVersionCheckKey)
        UserDefaults.standard.removeObject(forKey: cachedCoreVersionKey)
    }

    // MARK: - App Updates

    static var appcastURL: URL? {
        if let raw = UserDefaults.standard.string(forKey: appcastURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let url = URL(string: raw)
        {
            return url
        }

        return URL(
            string: "https://bismillah-100.github.io/Maktabah/appcast.xml"
        )
    }

    static var appSupportDir: URL? {
        do {
            let appSupport = try fm.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )

            let folderName: String = {
                #if DEBUG
                return "Maktabah-Debug"
                #else
                return "Maktabah"
                #endif
            }()

            let maktabahDir = appSupport.appendingPathComponent(folderName, isDirectory: true)

            // Buat folder Maktabah kalau belum ada
            if !fm.fileExists(atPath: maktabahDir.path) {
                try fm.createDirectory(
                    at: maktabahDir,
                    withIntermediateDirectories: true
                )
            }

            return maktabahDir
        } catch {
            Logger.app.error("Failed to create Maktabah folder: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func resolvedPath(for key: String) -> URL? {
        if let data = UserDefaults.standard.data(forKey: key),
           !data.isEmpty,
           let cached = resolvedPathState.withLock({ $0.cache[key] }),
           cached.data == data
        {
            return cached.url
        }

        return bookmarkResolveLock.withLock {
            guard let latestData = UserDefaults.standard.data(forKey: key), !latestData.isEmpty else {
                resolvedPathState.withLock { $0.retireCachedEntry(for: key) }
                return nil
            }

            if let cached = resolvedPathState.withLock({ $0.cache[key] }), cached.data == latestData {
                return cached.url
            }

            var isStale = false
            do {
                #if os(macOS)
                let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
                #else
                let options: URL.BookmarkResolutionOptions = []
                #endif

                let url = try URL(
                    resolvingBookmarkData: latestData,
                    options: options,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )

                let didStartAccess = url.startAccessingSecurityScopedResource()
                var storedData = latestData
                if isStale, let refreshed = writeBookmarkData(url: url, key: key) {
                    storedData = refreshed
                }
                resolvedPathState.withLock { state in
                    state.retireCachedEntry(for: key, unlessSameAs: url)
                    state.cache[key] = CachedBookmark(data: storedData, url: url, didStartAccess: didStartAccess)
                }
                return url
            } catch {
                Logger.app.error("Bookmark resolve error: \(error.localizedDescription, privacy: .public)")
            }
            return nil
        }
    }

    static func saveBookmark(url: URL, key: String) {
        bookmarkResolveLock.withLock {
            guard writeBookmarkData(url: url, key: key) != nil else { return }
            resolvedPathState.withLock { state in
                state.retireCachedEntry(for: key)
            }
        }
    }

    static func releaseRetiredScopedResources() {
        let urls = resolvedPathState.withLock { state -> [URL] in
            let drained = state.retiredURLs
            state.retiredURLs.removeAll()
            return drained
        }
        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
    }

    @discardableResult
    private static func writeBookmarkData(url: URL, key: String) -> Data? {
        do {
            #if os(macOS)
            let options: URL.BookmarkCreationOptions = .withSecurityScope
            #else
            let options: URL.BookmarkCreationOptions = []
            #endif
            let bookmarkData = try url.bookmarkData(options: options,
                                                    includingResourceValuesForKeys: nil,
                                                    relativeTo: nil)
            UserDefaults.standard.set(bookmarkData, forKey: key)
            return bookmarkData
        } catch {
            Logger.app.error("Gagal membuat bookmark: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static let useICloudKey = "use_icloud_for_annotations"
    static let useCrossPlatformSyncKey = "use_cross_platform_sync"

    // MARK: - iCloud Support

    static var useICloud: Bool {
        get { UserDefaults.standard.bool(forKey: useICloudKey) }
        set { UserDefaults.standard.set(newValue, forKey: useICloudKey) }
    }

    static var useCrossPlatformSync: Bool {
        get { UserDefaults.standard.bool(forKey: useCrossPlatformSyncKey) }
        set { UserDefaults.standard.set(newValue, forKey: useCrossPlatformSyncKey) }
    }

    static var customWorkerURL: String {
        get { UserDefaults.standard.string(forKey: "custom_worker_url") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "custom_worker_url") }
    }

    static var iCloudFolderURL: URL? {
        guard let url = FileManager.default.url(forUbiquityContainerIdentifier: nil)?
            .appendingPathComponent("Documents", isDirectory: true)
        else {
            return nil
        }

        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }

        return url
    }

    static func folder(for key: String) -> URL? {
        if let custom = resolvedPath(for: key) {
            return custom
        }

        return appSupportDir
    }

    private static func ensureDirectoryExists(at path: String) -> String? {
        do {
            if !fm.fileExists(atPath: path) {
                try fm.createDirectory(
                    atPath: path,
                    withIntermediateDirectories: true
                )
            }
            return path
        } catch {
            Logger.app.error("Error creating directory: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Database Initialization with Dual-Mode Support

    /// Hanya menetapkan mode (custom/bundle), tanpa menyentuh DatabaseManager.
    /// Dipanggil dari AppDelegate.init() sebelum CoreDatabaseBootstrap berjalan.
    static func initializeMode() {
        if hasCustomDatabaseFolder() {
            // Custom mode sudah set, tidak perlu perubahan
        } else if isUsingBundleMode {
            // Bundle mode sudah aktif
        } else {
            // First launch: aktifkan bundle mode
            migrateToBundleMode()
        }
    }

    // MARK: - Bundle Initialization & Migration Methods

    /// Setup Bundle Mode: Initialize untuk menggunakan database dari Bundle
    /// Untuk Bundle Mode:
    /// - main.sqlite, special.sqlite berada di: .app/Contents/Resources/Files/
    /// - Archive files akan berada di: ~/Library/Application Support/Maktabah/Caches/
    static func setupBundleMode() -> Bool {
        // Ensure archive cache folder exists
        guard let cachePath = archiveCachePath else {
            Logger.app.error("Archive cache path tidak tersedia")
            return false
        }

        do {
            // Create cache folder jika belum ada (untuk future archive downloads)
            if !fm.fileExists(atPath: cachePath) {
                try fm.createDirectory(
                    atPath: cachePath,
                    withIntermediateDirectories: true
                )
                Logger.app.debug("Created archive cache directory")
            }

            // Set Bundle Mode flag
            isUsingBundleMode = true
            Logger.app.debug("Bundle Mode setup selesai")
            Logger.app.debug("Archive cache: \(cachePath, privacy: .public)")
            return true
        } catch {
            Logger.app.error("Error setup Bundle Mode: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Migrate ke Bundle Mode pada first launch
    static func migrateToBundleMode() {
        // Clear custom folder setting jika ada
        resetCustomModeKey()

        // Setup bundle mode
        _ = setupBundleMode()
    }

    /// Reset semua key custom database di UserDefaults
    static func resetCustomModeKey() {
        isUsingBundleMode = true
        UserDefaults.standard.removeObject(forKey: AppConfig.customDatabaseFolderKey)
        UserDefaults.standard.removeObject(forKey: AppConfig.storageKey)
    }

    /// Migrate ke Custom Mode: Switch dari Bundle ke user-selected folder
    /// - Parameter folderUrl: URL folder yang dipilih user
    /// - Returns: True jika migration berhasil
    static func migrateToCustomMode(folderUrl: URL) -> Bool {
        guard ensureHasArchiveFiles(folderUrl: folderUrl) else {
            Logger.app.error("Custom folder does not contain 1-20.sqlite: \(folderUrl.path, privacy: .public)")
            return false
        }

        do {
            // 1. Save custom folder bookmark
            saveBookmark(url: folderUrl, key: customDatabaseFolderKey)

            // 2. Create Files subdirectory structure di custom folder
            let filesDir = folderUrl.appendingPathComponent("Files", isDirectory: true)

            if !fm.fileExists(atPath: filesDir.path) {
                try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
            }

            // 3. Copy bundle databases ke custom folder jika belum ada
            if let bundlePath = archiveCachePath {
                let mainSqFile = "main.sqlite"
                let specialSqFile = "special.sqlite"
                let specialFtsSqFile = "special_fts.sqlite"

                for fileName in [mainSqFile, specialSqFile, specialFtsSqFile] {
                    let sourcePath = "\(bundlePath)/\(fileName)"
                    let destPath = filesDir.appendingPathComponent(fileName).path

                    // Copy hanya jika destination belum ada (respect existing user files)
                    if !fm.fileExists(atPath: destPath), fm.fileExists(atPath: sourcePath) {
                        try fm.copyItem(atPath: sourcePath, toPath: destPath)
                        Logger.app.debug("Copied \(fileName, privacy: .public) ke custom folder")
                    }
                }
            }

            // 4. Disable Bundle Mode
            isUsingBundleMode = false
            Logger.app.debug("Migrated to Custom Mode: \(folderUrl.path, privacy: .public)")
            return true
        } catch {
            Logger.app.error("Error migrating to Custom Mode: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    static func ensureHasArchiveFiles(folderUrl: URL) -> Bool {
        (1 ... 20).allSatisfy { id in
            let fileURL = folderUrl.appendingPathComponent("\(id).sqlite")
            return fm.fileExists(atPath: fileURL.path)
        }
    }

    /// Check jika user sudah setup custom database folder
    static func hasCustomDatabaseFolder() -> Bool {
        guard let path = customDatabasePath, fm.fileExists(atPath: path) else {
            return false
        }
        return true
    }

    static func setupAnnotationsAndResults() {
        let activeFolder = AppConfig.folder(for: AppConfig.annotationsAndResultsFolder)

        // Migrasi dari iCloud Drive ke folder aktif jika aktif
        if useICloud, let iCloud = iCloudFolderURL, let dest = activeFolder,
           iCloud.standardized != dest.standardized
        {
            AnnotationStore.shared.disconnect()
            ResultsHandler.shared.disconnect()
            migrateFiles(from: iCloud, to: dest)
        }

        do {
            if let annotationsFolder = activeFolder {
                try AnnotationStore.shared.setup(at: annotationsFolder)
            }
        } catch {
            ReusableFunc.showAlert(
                title: String(localized: "errorFolderAnnotations"),
                message: error.localizedDescription
            )
        }

        do {
            if let resultsFolder = activeFolder {
                try ResultsHandler.shared.setupResultDatabase(at: resultsFolder)
            }
        } catch {
            ReusableFunc.showAlert(
                title: String(localized: "errorFolderSearchResults"),
                message: error.localizedDescription
            )
        }
    }

    private static func migrateFiles(from sourceURL: URL, to destURL: URL) {
        let files = ["Annotations.sqlite", "SearchResults.sqlite", "History.sqlite"]
        let exts = ["", "-wal", "-shm"]

        for file in files {
            let sourceMain = sourceURL.appendingPathComponent(file)
            let destMain = destURL.appendingPathComponent(file)
            guard fm.fileExists(atPath: sourceMain.path),
                  !fm.fileExists(atPath: destMain.path)
            else { continue }

            for ext in exts {
                let source = sourceURL.appendingPathComponent(file + ext)
                let destination = destURL.appendingPathComponent(file + ext)
                guard fm.fileExists(atPath: source.path) else { continue }
                do {
                    try fm.moveItem(at: source, to: destination)
                } catch {
                    Logger.app.error("migrateFiles \(file + ext, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    enum MigrationResolution {
        case ask
        case keepDestination
        case overwriteDestination
    }

    /// Toggle iCloud support for annotations dan migrate files.
    /// Dipanggil dari Settings toggle (main thread). Operasi file dijalankan di background.
    /// - Parameters:
    ///   - use: true = aktifkan iCloud, false = nonaktifkan
    ///   - resolution: resolusi konflik file jika ada di tujuan
    ///   - completion: dipanggil di main thread setelah selesai, berisi error jika gagal
    static func setUseICloud(
        _ use: Bool,
        resolution: MigrationResolution = .ask,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        let oldFolder = AppConfig.folder(for: annotationsAndResultsFolder)
        let destFolder = appSupportDir
        useICloud = use

        if use {
            Task.detached(priority: .userInitiated) {
                // 1. Disconnect active connections before moving files
                AnnotationStore.shared.disconnect()
                ResultsHandler.shared.disconnect()
                HistoryDatabaseManager.shared.disconnect()

                // 2. Move files from CURRENT folder (could be custom or old iCloud Drive) to appSupportDir
                if let source = oldFolder, let dest = destFolder, source.standardized != dest.standardized {
                    migrateFiles(from: source, to: dest)
                }

                // 3. Reset bookmark to default local storage to avoid iCloud Drive conflicts
                UserDefaults.standard.removeObject(forKey: annotationsAndResultsFolder)

                // 4. Re-initialize databases at the default location
                setupAnnotationsAndResults()
                HistoryDatabaseManager.shared.setupDatabase()
                releaseRetiredScopedResources()

                CloudKitSyncManager.shared.setupAndInitialSync()
                await MainActor.run { completion(nil) }
            }
        } else {
            // Reset flag agar saat re-enable, uploadAllLocalData jalan kembali
            // sehingga data yang dibuat saat CloudKit off tidak terlewat
            UserDefaults.standard.removeObject(forKey: "CloudKitSyncManager_InitialUploadDone")
            Task { @MainActor in completion(nil) }
        }
    }
}

extension Notification.Name {
    static let requireCoreDownload = Notification.Name("requireCoreDownload")
}
