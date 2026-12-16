//
//  FileManager+Size.swift
//  Maktabah
//

import Foundation

extension FileManager {
    func isNonEmptyFile(atPath path: String) -> Bool {
        guard fileExists(atPath: path) else { return false }
        let size = (try? attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        return size > 0
    }

    func isNonEmptyFile(at url: URL) -> Bool {
        isNonEmptyFile(atPath: url.path)
    }

    func removeDatabaseAndSidecars(at url: URL) {
        removeDatabaseAndSidecars(atPath: url.path)
    }

    func removeDatabaseAndSidecars(atPath path: String) {
        try? removeItem(atPath: path)
        removeDatabaseSidecars(atPath: path)
    }

    func removeDatabaseSidecars(at url: URL) {
        removeDatabaseSidecars(atPath: url.path)
    }

    func removeDatabaseSidecars(atPath path: String) {
        try? removeItem(atPath: path + "-wal")
        try? removeItem(atPath: path + "-shm")
        try? removeItem(atPath: path + "-journal")
    }

    func cleanupDirectory(at url: URL) {
        guard let items = try? contentsOfDirectory(
            at: url, includingPropertiesForKeys: nil
        ) else { return }

        for item in items {
            removeDatabaseAndSidecars(at: item)
        }
    }

    /// Creates `directory` when missing and returns the database file URL inside it,
    /// together with whether that file did not exist yet.
    func ensuredDatabase(named fileName: String, in directory: URL) throws -> (url: URL, isNew: Bool) {
        if !fileExists(atPath: directory.path) {
            try createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let url = directory.appendingPathComponent(fileName)
        return (url, !fileExists(atPath: url.path))
    }
}
