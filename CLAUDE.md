# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build Commands

```bash
# macOS (direct/Developer ID Version)
xcodebuild build -project Maktabah.xcodeproj -scheme Maktabah-Direct -configuration Debug

# Run Tests (MaktabahTests via Maktabah-Direct scheme)
xcodebuild test -project Maktabah.xcodeproj -scheme Maktabah-Direct -configuration Debug

# iOS Simulator (iPhone)
xcodebuild build -project Maktabah.xcodeproj -scheme Maktabah-iOS \
  -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.3.1" -configuration Debug

# iOS Simulator (iPad)
xcodebuild build -project Maktabah.xcodeproj -scheme Maktabah-iOS \
  -destination "platform=iOS Simulator,name=iPad Pro 11-inch (M3),OS=26.3.1" -configuration Debug
```

Run from Xcode by opening `Maktabah.xcodeproj`. Requires Xcode 26+ and macOS 15+.

Code style: use SwiftFormat with .swiftFormat configuration on Root Folder.

## Architecture

Maktabah is a dual-platform app (macOS + iOS) for browsing the Maktabah Syamilah Islamic text library. It uses SQLite databases (zstd-compressed) downloaded from GitHub Releases, with CloudKit sync for annotations, bookmarks, histories and favorites.

The codebase is organized into three primary layers under `Source/`:

### Project Structure & Layering

- **`Source/Core/`**: Platform-agnostic core business logic, database wrappers, sync, and text processing.
  - `Database/`: Low-level SQLite management and cache coordination (`SQLiteDatabase`, `DatabaseManager`, `BookConnection`, `BookCacheCoordinator`, `CoreDatabaseDownloader`, `ZstdDecompressor`, `FtsMigrationManager`).
  - `Domain/`: Unified book write orchestration and cross-store ID migration (`BookMutationEngine`, `UserDataMigratable`).
  - `Storage/`: Storage path configuration and low-level SQLite writers (`StorageConfiguration`, `ConfigurationProviding`, `ArchiveSQLiteEngine`, `CatalogSQLiteWriter`).
  - `CloudKit/`: Sync engine & handlers (`CloudKitCoreManager`, `CloudKitSyncManager`, `AnnotationSyncHandler`, `HistorySyncHandler`, `ResultSyncHandler`, `PendingSyncCoordinator`).
  - `SearchEngine/`: High-performance concurrent FTS5 search engine across archives (`SearchEngine`, `SearchWorker`, `SQLiteConnectionPool`, `FtsQueryParser`).
  - `Configuration/`: App configuration, typography, network monitoring, and updates (`AppConfig`, `AppUpdate`, `NetworkMonitor`, `ArabicFont`).
  - `TextProcessing/`: Arabic typography, Harakat handling, text layout, and reader tab state (`ArabicTextRenderer`, `TextViewState`, `ArabicRangeCalculator`, `ReaderStateManager`).
  - `AppCoordinator/`: App lifecycle, state coordination, and widgets (`AppMode`, `ScreenTimeManager`, `WidgetUpdateCoordinator`).
  - `Models/` & `ViewModels/`: Shared models (`BookLifecycleEvent`, `BookTableName`), notification tokens, and base view model protocols (`ViewModelBase`).

- **`Source/Features/`**: Domain-driven feature modules containing MVVM components (ViewModel, Database, Models, Protocols, macOS & iOS views):
  - `Reader/`: Book reading experience (`IbarotTextVC`, `iOSReaderTabView`, `iOSReaderView`, `ReaderViewModel`, `BookPageCache`, `TOC`, `BackgroundColor`).
  - `Library/`: Catalog store, lifecycle bus, archive write coordination, search coordination, and download/update management (`LibraryCatalogStore`, `BookLifecycleBus`, `ArchiveConnectionPool`, `ArchiveWriteCoordinator`, `CoreBookOriginClassifier`, `LibrarySearchCoordinator`, `IntegrationCache`, `LibraryVC`, `iOSLibraryView`, `LibraryViewModel`, `BookDownloadManager`, `BookUpdateManager`, `Library.xcstrings`).
  - `Annotations/`: Highlight, note, and tag management (`AnnotationsVC`, `iOSAnnotationViewController`, `AnnotationStore`, `AnnotationRepository`, `AnnotationCoordinator`, `AnnotationViewModel`, `Annotation.xcstrings`).
  - `Bookmarks/`: Search results bookmarking and folder hierarchy (`SavedResults`, `iOSSavedResultsView`, `ResultsHandler`, `ResultsViewModel`).
  - `History/`: Reading history tracking (`HistoryDatabaseManager`, `HistoryViewModel`).
  - `Search/`: Multi-database FTS search UI and filtering (`SearchSidebarVC`, `SearchResultsListView`, `SearchViewModel`).
  - `Narrator/`: Hadith narrator / Rijāl analysis (`RowiDataManager`, `TarjamahDataManager`).
  - `Quran/`: Quran browser & Tafsir (`QuranDataManager`).
  - `Setting/`: Preferences, storage mode, CloudKit toggle, and update checks (`SettingsView`, `SettingsViewModel`, `Setting.xcstrings`).
  - `Widget/`: WidgetKit timeline providers and configurations (`Localizable.xcstrings`).

- **`Source/UI/`**: Platform-specific presentation shells, custom controls, and shared UI infrastructure:
  - `macOS/`: AppKit windows, split views, text views, and modals (`SplitVC`, `IbarotTextView`, `MainWindow`, `Toolbar`, XIBs).
  - `iOS/`: SwiftUI presentation entrypoint (`MaktabahApp`, `iOSMainView`, `iPadLayout`, `iPhoneLayout`), UI managers, UIKit bridges (`iOSIbarotTextView`, `BookListViewController`).

- **`Source/Extensions/`**: Cross-platform Foundation, AppKit, and UIKit extensions.

### Database, Storage & Mutation Layer

- **`SQLiteDatabase`**: Thread-safe SQLite wrapper (NSRecursiveLock) via `libsqlite3`. Exposes `fetch()` and `execute()`.
- **`DatabaseManager`**: Singleton managing `main.sqlite` (book catalog) and `special.sqlite` (authors, abbreviations), plus archive availability and short-title caches.
- **`StorageConfiguration` / `ConfigurationProviding`**: Abstracts database, archive, user-data, and integration-cache paths (`LiveConfigurationProvider` for production, `StaticConfigurationProvider` for isolated parallel tests).
- **`LibraryCatalogStore`**: Thread-safe (`Mutex`) in-memory catalog store (categories, books, authors, archives) with hierarchical filtering and `CoreBookOriginClassifier` for distinguishing core vs. imported/custom books.
- **`BookMutationEngine`**: Unified mutation entry point (`BookMutationExecuting`) for offline book imports, staged online updates, deletions, and reversible book ID changes across `CatalogSQLiteWriter`, `ArchiveSQLiteEngine`, and `UserDataMigratable` user stores (`AnnotationStore`, `ResultsHandler`, `HistoryDatabaseManager`).
- **`ArchiveWriteCoordinator` & `ArchiveConnectionPool`**: Actor-serialized FIFO write leases (`ArchiveWriteLease`) that suspend/resume `BookConnection` pooling per archive during SQLite mutations.
- **`BookLifecycleBus` & `BookCacheCoordinator`**: Two-phase `@MainActor` lifecycle event bus (`BookLifecycleEvent`) guaranteeing synchronous cache invalidation → `.domainState` → `.presentation` updates.
- **`BookConnection`**: Per-book connection to archive SQLite files. Content blobs are LZString-compressed and decompressed on read. Tracks `currentArchiveId` and provides idempotent `connect(archive:force:)`. Tables `b{id}` (content) and `t{id}` (TOC) per archive.
- **`BookDownloadManager`**: Per-book downloader. Metadata is stored in `index.json` hosted on GitHub Releases to locate download links.
- **`CoreDatabaseDownloader`**: Downloads + decompresses (zstd) core DBs from GitHub Releases on initial launch or update.
- **`SearchEngine` & `LibrarySearchCoordinator`**: `LibrarySearchCoordinator` orchestrates archive table resolution and FTS5 searches via `SearchEngine` / `SQLiteConnectionPool` on `1-20.sqlite` archives. `SearchWorker` caches Unified FTS schema per archive via Mutex.
- Archives live in `~/Library/Application Support/Maktabah/Caches/Archives/` (custom) or bundled.

### Reader Architecture

`IbarotTextVC` (macOS) / `iOSReaderView` (iOS) via `ReaderViewModel` are the central reader controllers. They receive content via `BookConnection.getContent()` → `BookPageCache` → `ArabicTextRenderer` → text view (`IbarotTextView` / `iOSIbarotTextView`). `ArabicRangeCalculator` maps between source text (with diacritics) and displayed text (diacritics stripped/replaced) ranges — critical for annotation positioning.

### Annotations & Bookmarks

- **Annotations**: Stored in a separate SQLite DB at `~/Library/Application Support/Maktabah/annotations_FolderPath/`. `AnnotationStore.shared` and `AnnotationRepository.shared` manage persistence, while `AnnotationCoordinator` handles range conversion (source ↔ display).
- **Bookmarks (Saved Results)**: Managed via `ResultsHandler.shared` in the same directory.
- Both domains are synced to CloudKit custom zones via `CloudKitSyncManager.shared` and their respective sync handlers (`AnnotationSyncHandler`, `ResultSyncHandler`).

### Modular String Catalogs (.xcstrings)

- Localization is partitioned into domain-specific String Catalogs to prevent merge conflicts:
  - `Source/Features/Setting/Setting.xcstrings` — App preferences, sync settings, storage modes (`.Setting.*`)
  - `Source/Features/Library/Models/Library.xcstrings` — Catalog, book downloads, imports, error prompts (`.Library.*`)
  - `Source/Features/Annotations/Models/Annotation.xcstrings` — Annotations, tags, notes, and context menus (`.Annotation.*`)
  - `Source/Features/Widget/Localizable.xcstrings` — Widget timeline localization
  - `Source/Localizable.xcstrings` — Global UI and shared strings

### Key Singletons

- `DatabaseManager.shared` — core/special SQLite connections and runtime caches
- `LibraryCatalogStore.shared` — thread-safe in-memory catalog store (categories, books, authors, archives)
- `BookMutationEngine.shared` — unified book import, update, delete, and ID migration coordinator
- `BookLifecycleBus.shared` — two-phase `@MainActor` lifecycle event bus
- `ArchiveConnectionPool.shared` / `ArchiveWriteCoordinator.shared` — pooled `BookConnection` management and serialized archive write leases
- `BookCacheCoordinator.shared` — precision runtime cache invalidation
- `ArchiveSQLiteEngine.shared` / `CatalogSQLiteWriter.shared` — low-level archive and catalog SQLite writers
- `LibrarySearchCoordinator.shared` — FTS search orchestration and single-page content lookup
- `IntegrationCache.shared` — per-archive JSON cache (`integration_cache_v2`) for O(1) integration checks
- `CoreBookOriginClassifier.shared` — core vs. custom/imported book & author classification
- `AnnotationStore.shared` / `AnnotationRepository.shared` — annotations data access & caching
- `ResultsHandler.shared` — bookmarks / saved search results data access
- `BookPageCache.shared` — LRU cache for `BookContent`
- `CloudKitSyncManager.shared` — CloudKit sync coordination
- `AppConfig` — path resolution, UserDefaults keys, release URLs
- `TextViewState.shared` — reader font/size/color/harakat settings
- `HistoryViewModel.shared` / `HistoryDatabaseManager.shared` — reading history
- `ScreenTimeManager.shared` / `WidgetUpdateCoordinator.shared` — app lifecycle, screen time metrics, and WidgetKit updates

### Dependencies (Local Packages)

- `Packages/SQLite.swift` — SQLite wrapper
- `Packages/zstd` — Zstandard decompression (core DBs)
- `Packages/Sparkle` — macOS auto-updates (On Maktabah-Direct Scheme Only)