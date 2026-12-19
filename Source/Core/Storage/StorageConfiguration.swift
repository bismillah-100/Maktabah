//
//  StorageConfiguration.swift
//  Maktabah
//

import Foundation

protocol ConfigurationProviding: Sendable {
    var current: StorageConfiguration { get }
    var isUsingBundleMode: Bool { get }
    var databaseFilesPath: String? { get }
    var archiveFilesPath: String? { get }
    var userDataFolderURL: URL? { get }
    var bookIndexURL: URL? { get }
}

extension ConfigurationProviding {
    var isUsingBundleMode: Bool { current.isUsingBundleMode }
    var databaseFilesPath: String? { current.databaseFilesPath }
    var archiveFilesPath: String? { current.archiveFilesPath }
    var userDataFolderURL: URL? { current.userDataFolderURL }
    var bookIndexURL: URL? { current.bookIndexURL }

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

    var bookFilesPath: String? {
        archiveFilesPath.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("Books", isDirectory: true).path
        }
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
        guard !isUsingBundleMode else { return [] }
        let candidates: [(name: String, path: String?)] = [
            ("main.sqlite", mainDatabasePath),
            ("special.sqlite", specialDatabasePath),
        ]
        return candidates.compactMap { name, path in
            guard let path,
                  fileManager.fileExists(atPath: path),
                  !fileManager.isWritableFile(atPath: path)
            else { return nil }
            return name
        }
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
