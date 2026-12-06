import Foundation
import Observation

/// Loads, caches and refreshes the plan catalogs: FEHB (from OPM files) and Virginia's
/// Insurance Marketplace (quoted for the household).
///
/// Files live in `~/Library/Application Support/OpenSeason/Catalog/<year>/`:
/// downloaded OPM files, `catalog.json` (the built FEHB catalog), and
/// `virginia-marketplace.json` (the last marketplace quote).
@MainActor
@Observable
final class CatalogStore {
    enum Status: Equatable {
        case idle
        case loading
        case refreshing
        case failed(String)
    }

    private(set) var catalog: PlanCatalog?
    private(set) var status: Status = .idle
    /// The household's plans from Virginia's Insurance Marketplace, from the last fetch.
    private(set) var marketplaceCatalog: PlanCatalog?
    private(set) var marketplaceStatus: Status = .idle
    /// What a marketplace fetch is doing now, e.g. "Getting plans…".
    private(set) var marketplaceProgress: String?
    var marketplaceClient = VirginiaMarketplaceClient()

    let directory: URL
    private let bundle: Bundle

    init(directory: URL = CatalogStore.defaultDirectory, bundle: Bundle = .main) {
        self.directory = directory
        self.bundle = bundle
    }

    nonisolated static var defaultDirectory: URL {
        AppStore.storeURL.deletingLastPathComponent()
            .appending(path: "Catalog", directoryHint: .isDirectory)
            .appending(path: String(OPMSource.planYear), directoryHint: .isDirectory)
    }

    var cacheURL: URL { directory.appending(path: "catalog.json") }
    var marketplaceCacheURL: URL { directory.appending(path: "virginia-marketplace.json") }

    var isBusy: Bool { status == .loading || status == .refreshing }

    func catalog(for market: Market) -> PlanCatalog? {
        switch market {
        case .fehb: catalog
        case .virginia: marketplaceCatalog
        }
    }

    func status(for market: Market) -> Status {
        switch market {
        case .fehb: status
        case .virginia: marketplaceStatus
        }
    }

    /// Fetches every plan for the household from the marketplace and saves it as the Virginia catalog.
    /// The previous catalog stays in place if anything fails.
    func fetchMarketplacePlans(_ request: MarketplaceRequest) async {
        guard marketplaceStatus != .refreshing else { return }
        marketplaceStatus = .refreshing
        defer { marketplaceProgress = nil }
        do {
            let quote = try await marketplaceClient.quote(request) { [weak self] step in
                await self?.setMarketplaceProgress(step)
            }
            let catalog = PlanCatalog(
                planYear: request.coverageYear,
                plans: quote.plans.sorted { $0.displayName < $1.displayName },
                source: CatalogSource(origin: .marketplace, fileNames: [], importedAt: .now),
                warnings: [],
                marketplace: MarketplaceCatalogInfo(request: request, savings: quote.savings)
            )
            try? Self.writeCache(catalog, to: marketplaceCacheURL)
            marketplaceCatalog = catalog
            marketplaceStatus = .idle
        } catch {
            marketplaceStatus = .failed("Couldn't get plans: \(error.localizedDescription)")
        }
    }

    private func setMarketplaceProgress(_ step: String) {
        marketplaceProgress = step
    }

    /// Loads the cached catalog. If there is no usable cache, builds one from
    /// downloaded files (if any), else from the files bundled with the app.
    func load() async {
        if marketplaceCatalog == nil, let cached = Self.readCache(at: marketplaceCacheURL), cached.marketplace != nil {
            marketplaceCatalog = cached
        }
        guard catalog == nil, !isBusy else { return }
        status = .loading
        do {
            if let cached = Self.readCache(at: cacheURL), cached.formatVersion == PlanCatalog.formatVersion {
                catalog = cached
            } else if let downloaded = try? OPMSource.fileSet(from: downloadedFiles()) {
                catalog = try await build(from: downloaded, origin: .downloaded)
            } else {
                catalog = try await build(from: OPMSource.bundledFiles(in: bundle), origin: .bundled)
            }
            status = .idle
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// Downloads the latest files from OPM and rebuilds the catalog.
    /// The current catalog stays in place if anything fails.
    func refreshFromOPM() async {
        guard !isBusy else { return }
        status = .refreshing
        do {
            let files = try await OPMSource.download(to: directory)
            catalog = try await build(from: files, origin: .downloaded)
            status = .idle
        } catch {
            status = .failed("Refresh failed: \(error.localizedDescription)")
        }
    }

    private func build(from files: OPMFileSet, origin: CatalogSource.Origin) async throws -> PlanCatalog {
        let catalog = try await Self.importCatalog(from: files, origin: origin)
        try? Self.writeCache(catalog, to: cacheURL)
        return catalog
    }

    private func downloadedFiles() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "xlsx" } ?? []
    }

    /// Reads the four workbooks and builds the catalog, off the main actor.
    nonisolated static func importCatalog(from files: OPMFileSet, origin: CatalogSource.Origin) async throws -> PlanCatalog {
        try await Task.detached(priority: .userInitiated) {
            let tables = PlanCatalogBuilder.Tables(
                planKey: try XLSXTableReader.readFirstSheet(at: files.url(.planKey)),
                rates: try XLSXTableReader.readFirstSheet(at: files.url(.rates)),
                benefits: try XLSXTableReader.readFirstSheet(at: files.url(.benefits)),
                serviceArea: try XLSXTableReader.readFirstSheet(at: files.url(.serviceArea))
            )
            let result = try PlanCatalogBuilder.build(tables)
            return PlanCatalog(
                planYear: OPMSource.planYear,
                plans: result.plans,
                source: CatalogSource(origin: origin, fileNames: files.fileNames, importedAt: .now),
                warnings: result.warnings
            )
        }.value
    }

    nonisolated static func readCache(at url: URL) -> PlanCatalog? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PlanCatalog.self, from: data)
    }

    nonisolated static func writeCache(_ catalog: PlanCatalog, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(catalog).write(to: url, options: .atomic)
    }
}
