//
//  StorageConfiguration.swift
//  Maktabah
//

import Foundation

private struct StoragePermissionChecker {
    let fileManager: FileManager
    private(set) var nonWritable: [String] = []
    private var checkedDirectories = Set<String>()

    init(fileManager: FileManager) {
        self.fileManager = fileManager
    }

    private func isWritable(_ path: String) -> Bool {
        fileManager.isWritableFile(atPath: path)
    }

    mutating func checkDirectory(_ path: String?) {
        guard let path, !path.isEmpty else { return }
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard checkedDirectories.insert(normalized).inserted else { return }

        if fileManager.fileExists(atPath: normalized) {
            if !isWritable(normalized) {
                let name = URL(fileURLWithPath: normalized).lastPathComponent
                nonWritable.append(name.isEmpty || name == "/" ? normalized : name + "/")
            }
            return
        }

        let parent = URL(fileURLWithPath: normalized).deletingLastPathComponent().path
        guard parent != normalized else { return }
        checkDirectory(parent)
    }

    mutating func checkDatabaseFile(name: String, path: String) {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard fileManager.fileExists(atPath: normalized) else { return }
        if !isWritable(normalized) {
            nonWritable.append(name)
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecarPath = normalized + suffix
            if fileManager.fileExists(atPath: sidecarPath), !isWritable(sidecarPath) {
                nonWritable.append(name + suffix)
            }
        }
    }
}

protocol ConfigurationProviding: Sendable {
    var current: StorageConfiguration { get }
    var isUsingBundleMode: Bool { get }
    var databaseFilesPath: String? { get }
    var archiveFilesPath: String? { get }
    var bookFilesPath: String? { get }
    var userDataFolderURL: URL? { get }
    var bookIndexURL: URL? { get }
}

extension ConfigurationProviding {
    var isUsingBundleMode: Bool { current.isUsingBundleMode }
    var databaseFilesPath: String? { current.databaseFilesPath }
    var archiveFilesPath: String? { current.archiveFilesPath }
    var userDataFolderURL: URL? { current.userDataFolderURL }
    var bookIndexURL: URL? { current.bookIndexURL }

    var bookFilesPath: String? {
        current.bookFilesPath ?? archiveFilesPath.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("Books", isDirectory: true).path
        }
    }

    var mainDatabasePath: String? {
        databaseFilesPath.map { URL(fileURLWithPath: $0).appendingPathComponent("main.sqlite").path }
    }

    var specialDatabasePath: String? {
        databaseFilesPath.map { URL(fileURLWithPath: $0).appendingPathComponent("special.sqlite").path }
    }

    var updatesWorkingDirectory: URL? {
        databaseFilesPath.map { URL(fileURLWithPath: $0).appendingPathComponent("Updates", isDirectory: true) }
    }

    var historyDatabaseURL: URL? {
        userDataFolderURL?.appendingPathComponent("History.sqlite")
    }

    var annotationsDatabaseURL: URL? {
        userDataFolderURL?.appendingPathComponent("Annotations.sqlite")
    }

    var resultsDatabaseURL: URL? {
        userDataFolderURL?.appendingPathComponent("SearchResults.sqlite")
    }

    var integrationCacheDirectory: URL? {
        archiveFilesPath.map {
            URL(fileURLWithPath: $0).appendingPathComponent("integration_cache_v2", isDirectory: true)
        }
    }

    var legacyIntegrationCacheDirectory: URL? {
        archiveFilesPath.map {
            URL(fileURLWithPath: $0).appendingPathComponent("integration_cache", isDirectory: true)
        }
    }

    func archiveDatabasePath(archiveId: Int) -> String? {
        guard archiveId > 0, let base = archiveFilesPath else { return nil }
        return URL(fileURLWithPath: base).appendingPathComponent("\(archiveId).sqlite").path
    }

    func archiveFtsDatabasePath(archiveId: Int) -> String? {
        guard archiveId > 0, let base = archiveFilesPath else { return nil }
        return URL(fileURLWithPath: base).appendingPathComponent("\(archiveId)_fts.sqlite").path
    }

    func nonWritableCoreDatabaseFiles(fileManager: FileManager = .default) -> [String] {
        // Application is using sandbox mode; no need to check writability in bundle mode.
        guard !isUsingBundleMode else { return [] }
        var checker = StoragePermissionChecker(fileManager: fileManager)

        // Core databases
        checker.checkDirectory(databaseFilesPath)
        if let databaseFilesPath, !databaseFilesPath.isEmpty {
            let baseURL = URL(fileURLWithPath: databaseFilesPath)
            for name in ["main.sqlite", "special.sqlite", "special_fts.sqlite"] {
                checker.checkDatabaseFile(
                    name: name,
                    path: baseURL.appendingPathComponent(name).path
                )
            }
        }

        // Archive databases (1-20.sqlite and 1-20_fts.sqlite)
        checker.checkDirectory(archiveFilesPath)
        if let archiveFilesPath, !archiveFilesPath.isEmpty {
            let baseURL = URL(fileURLWithPath: archiveFilesPath)
            for archiveId in 1 ... 20 {
                for name in ["\(archiveId).sqlite", "\(archiveId)_fts.sqlite"] {
                    checker.checkDatabaseFile(
                        name: name,
                        path: baseURL.appendingPathComponent(name).path
                    )
                }
            }
        }

        // Supporting folders
        checker.checkDirectory(bookFilesPath)
        checker.checkDirectory(updatesWorkingDirectory?.path)
        checker.checkDirectory(integrationCacheDirectory?.path)

        return checker.nonWritable
    }
}

struct StorageConfiguration: ConfigurationProviding, Equatable {
    let databaseFilesPath: String?
    let archiveFilesPath: String?
    let bookFilesPath: String?
    let userDataFolderURL: URL?
    let isUsingBundleMode: Bool
    let bookIndexURL: URL?

    var current: StorageConfiguration { self }

    func bookFileURL(bookId: Int) -> URL? {
        guard bookId > 0, let base = bookFilesPath else { return nil }
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("\(bookId).sqlite")
    }
}

/// Bridges production lookups to `AppConfig` without altering UserDefaults storage keys
/// or resolving security-scoped bookmarks when only `isUsingBundleMode` is needed.
struct LiveConfigurationProvider: ConfigurationProviding {
    var isUsingBundleMode: Bool { AppConfig.isUsingBundleMode }
    var databaseFilesPath: String? { AppConfig.databaseFilesPath }
    var archiveFilesPath: String? { AppConfig.archiveFilesPath }
    var bookFilesPath: String? {
        archiveFilesPath.map {
            URL(fileURLWithPath: $0, isDirectory: true)
                .appendingPathComponent(AppConfig.booksDirectoryName, isDirectory: true)
                .path
        }
    }
    var userDataFolderURL: URL? { AppConfig.folder(for: AppConfig.annotationsAndResultsFolder) }
    var bookIndexURL: URL? { AppConfig.bookIndexURL }

    var current: StorageConfiguration {
        let archiveBase = archiveFilesPath
        let booksBase = archiveBase.map {
            URL(fileURLWithPath: $0, isDirectory: true)
                .appendingPathComponent(AppConfig.booksDirectoryName, isDirectory: true)
                .path
        }

        return StorageConfiguration(
            databaseFilesPath: databaseFilesPath,
            archiveFilesPath: archiveBase,
            bookFilesPath: booksBase,
            userDataFolderURL: userDataFolderURL,
            isUsingBundleMode: isUsingBundleMode,
            bookIndexURL: bookIndexURL
        )
    }
}

/// Isolated static configuration provider for parallel unit tests (no UserDefaults access).
struct StaticConfigurationProvider: ConfigurationProviding {
    let current: StorageConfiguration
}
