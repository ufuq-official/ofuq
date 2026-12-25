//
//  SourceAppsTableView.swift
//  Feather
//
//  Created by samara on 3.05.2025.
//

import SwiftUI
import AltSourceKit

// MARK: - Representable
struct SourceAppsTableRepresentableView: UIViewRepresentable {
    var sources: [ASRepository]
    @Binding var searchText: String
    @Binding var sortOption: SourceAppsView.SortOption
    @Binding var sortAscending: Bool
    var onSelect: (SourceAppsView.SourceAppRoute) -> Void
    
    func makeUIView(context: Context) -> UITableView {
        let tableView = UITableView(frame: .zero, style: .plain)
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        // Ofuq: icons of the rows about to appear are made ready before they are on screen.
        tableView.prefetchDataSource = context.coordinator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AppCell")
        tableView.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: "SectionHeader")
        
        tableView.allowsSelection = true

        if
            let firstSource = sources.first,
            sources.count == 1,
            let news = firstSource.news,
            !news.isEmpty
        {
            let header = UIHostingController(rootView: SourceNewsView(news: news))
            header.view.translatesAutoresizingMaskIntoConstraints = true
            header.view.backgroundColor = .clear
            let fixedHeight: CGFloat = 161
            let width = tableView.bounds.width
            header.view.frame = CGRect(origin: .zero, size: CGSize(width: width, height: fixedHeight))

            DispatchQueue.main.async {
                tableView.tableHeaderView = header.view
            }
        }
        
        tableView.alpha = 0
        
        UIView.transition(with: tableView,  duration: 0.5, options: [.transitionCrossDissolve], animations: {
            tableView.alpha = 1
        }, completion: nil)
        
        return tableView
    }
    
    func updateUIView(_ tableView: UITableView, context: Context) {
        context.coordinator.uiTableView = tableView
        
        let sourcesChanged = context.coordinator.sources != sources
        let searchChanged = context.coordinator.searchText != searchText
        let sortOptionChanged = context.coordinator.sortOption != sortOption
        let sortDirectionChanged = context.coordinator.sortAscending != sortAscending
        
        if sourcesChanged { context.coordinator.sources = sources }
        context.coordinator.searchText = searchText
        context.coordinator.sortOption = sortOption
        context.coordinator.sortAscending = sortAscending
        
        if sourcesChanged || searchChanged || sortOptionChanged || sortDirectionChanged {
            context.coordinator.invalidateCache()
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(
            sources: sources,
            searchText: searchText,
            sortOption: sortOption,
            sortAscending: sortAscending,
            onSelect: onSelect
        )
    }
}

// MARK: - Representable Extension: Coordinator
extension SourceAppsTableRepresentableView { class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {
    var sources: [ASRepository] {
        didSet { _searchFields = nil }
    }
    /// Ofuq: what the search looks at in each app (see StoreSearch), made on the first search of a list.
    private var _searchFields: [StoreSearch.Fields]?
    var searchText: String
    var sortOption: SourceAppsView.SortOption
    var sortAscending: Bool
    let onSelect: (SourceAppsView.SourceAppRoute) -> Void
    
    private var _groupedAppsByNameFirstLetter: [String: [(source: ASRepository, app: ASRepository.App)]] = [:]
    private var _groupedAppsByDate: [String: [(source: ASRepository, app: ASRepository.App)]] = [:]
    private var _sortedSectionTitles: [String] = []
    
    /// Ofuq: nil until computed. An empty list (a search without results) used to count as "not computed",
    /// so the whole search ran again for every row and section the table asked about.
    private var _cachedSortedApps: [(source: ASRepository, app: ASRepository.App)]?
    weak var uiTableView: UITableView?

    private var _allAppsWithSource: [(source: ASRepository, app: ASRepository.App)] {
        sources.flatMap { source in source.apps.map { (source: source, app: $0) } }
    }

    private var _sortedApps: [(source: ASRepository, app: ASRepository.App)] {
        if let cached = _cachedSortedApps {
            return cached
        }
        let sorted = _calculateSortedApps()
        _cachedSortedApps = sorted
        return sorted
    }
    
    init(
        sources: [ASRepository],
        searchText: String,
        sortOption: SourceAppsView.SortOption,
        sortAscending: Bool,
        onSelect: @escaping (SourceAppsView.SourceAppRoute) -> Void
    ) {
        self.sources = sources
        self.searchText = searchText
        self.sortOption = sortOption
        self.sortAscending = sortAscending
        self.onSelect = onSelect
        super.init()
        
        if sortOption != .default {
            invalidateCache()
        }
    }
    
    /// Ofuq: the apps that match the search, best first, as in the store (see StoreSearch): the name, then
    /// the developer and the subtitle. Only when that finds few apps are the descriptions searched too
    /// (they mention many other apps, and searching 17,000 of them on every letter was slow).
    private func _search(_ all: [(source: ASRepository, app: ASRepository.App)]) -> [(source: ASRepository, app: ASRepository.App)] {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let query = StoreSearch.Query(text) else { return all }

        let fields: [StoreSearch.Fields]
        if let cached = _searchFields, cached.count == all.count {
            fields = cached
        } else {
            fields = all.map { StoreSearch.Fields(app: $0.app, source: $0.source) }
            _searchFields = fields
        }

        var found = StoreSearch.rank(Array(all.indices), by: query) { fields[$0] }
        if found.count < 20, text.count >= 3 {
            let already = Set(found)
            for index in all.indices where !already.contains(index) {
                let app = all[index].app
                if
                    (app.localizedDescription?.localizedCaseInsensitiveContains(text) ?? false) ||
                    (app.description?.localizedCaseInsensitiveContains(text) ?? false)
                {
                    found.append(index)
                }
            }
        }
        return found.map { all[$0] }
    }

    private func _calculateSortedApps() -> [(source: ASRepository, app: ASRepository.App)] {
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let filtered = _search(_allAppsWithSource)

        switch sortOption {
        case .default:
            _groupedAppsByDate = [:]
            _groupedAppsByNameFirstLetter = [:]
            _sortedSectionTitles = []
            // While searching, the best matches stay first whatever the direction.
            return sortAscending || isSearching ? filtered : filtered.reversed()
        case .date:
            let sorted = filtered.sorted {
                let d1 = $0.app.currentDate?.date ?? .distantPast
                let d2 = $1.app.currentDate?.date ?? .distantPast
                return sortAscending ? (d1 < d2) : (d1 > d2)
            }
            
            let formatter = DateFormatter()
            formatter.dateFormat = "MMMM d, yyyy"
            
            let grouped = Dictionary(grouping: sorted) {
                $0.app.currentDate?.date.stripTime() ?? .distantPast
            }
            
            let sortedDates = grouped.keys.sorted(by: { sortAscending ? $0 > $1 : $0 < $1 })
            
            _groupedAppsByDate = grouped.reduce(into: [:]) { result, pair in
                let key = formatter.string(from: pair.key)
                result[key] = pair.value
            }
            
            _sortedSectionTitles = sortedDates.map { formatter.string(from: $0) }
            return sorted
        case .name:
            let sorted = filtered.sorted {
                let n1 = $0.app.name ?? ""
                let n2 = $1.app.name ?? ""
                let comparison = n1.localizedCaseInsensitiveCompare(n2) == .orderedAscending
                return sortAscending ? comparison : !comparison
            }
            _groupedAppsByNameFirstLetter = Dictionary(grouping: sorted) {
                let first = $0.app.name?.trimmingCharacters(in: .whitespacesAndNewlines).first?.uppercased() ?? "#"
                return first.range(of: "[A-Z]", options: .regularExpression) != nil ? first : "#"
            }
            _sortedSectionTitles = _groupedAppsByNameFirstLetter.keys.sorted(by: {
                if $0 == "#" { return false }
                if $1 == "#" { return true }
                return sortAscending ? $0 < $1 : $0 > $1
            })
            return sorted
        }
    }
    
    func invalidateCache() {
        _cachedSortedApps = _calculateSortedApps()
        if let tableView = uiTableView {
            UIView.transition(with: tableView, duration: 0.3, options: [.transitionCrossDissolve], animations: {
                tableView.reloadData()
            })
        }
    }
    
    // MARK: TableView
    
    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        let entries = indexPaths.compactMap { _entry(at: $0) }
        IconPrefetcher.prepare(entries.prefix(6).map { IconInput($0.app, $0.source) })
    }
    
    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        IconPrefetcher.cancel()
    }

    /// The row at `indexPath`, or nil when there is none (the list changed meanwhile).
    private func _entry(at indexPath: IndexPath) -> (source: ASRepository, app: ASRepository.App)? {
        let rows: [(source: ASRepository, app: ASRepository.App)]?
        switch sortOption {
        case .default:
            rows = indexPath.section == 0 ? _sortedApps : nil
        case .name, .date:
            guard _sortedSectionTitles.indices.contains(indexPath.section) else { return nil }
            let title = _sortedSectionTitles[indexPath.section]
            rows = sortOption == .name ? _groupedAppsByNameFirstLetter[title] : _groupedAppsByDate[title]
        }
        guard let rows, rows.indices.contains(indexPath.row) else { return nil }
        return rows[indexPath.row]
    }
    
    func numberOfSections(in tableView: UITableView) -> Int {
        switch sortOption {
        case .default: 1
        case .name, .date: _sortedSectionTitles.count
        }
    }
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sortOption {
        case .default: _sortedApps.count
        case .name: _groupedAppsByNameFirstLetter[_sortedSectionTitles[section]]?.count ?? 0
        case .date: _groupedAppsByDate[_sortedSectionTitles[section]]?.count ?? 0
        }
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AppCell", for: indexPath)
        let entry: (source: ASRepository, app: ASRepository.App)
        switch sortOption {
        case .default: entry = _sortedApps[indexPath.row]
        case .name: entry = _groupedAppsByNameFirstLetter[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
        case .date: entry = _groupedAppsByDate[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
        }

        cell.contentConfiguration = UIHostingConfiguration {
            SourceAppsCellView(source: entry.source, app: entry.app)
        }
        return cell
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        let entry: (source: ASRepository, app: ASRepository.App)
        switch sortOption {
        case .default: entry = _sortedApps[indexPath.row]
        case .name: entry = _groupedAppsByNameFirstLetter[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
        case .date: entry = _groupedAppsByDate[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
        }

        onSelect(SourceAppsView.SourceAppRoute(source: entry.source, app: entry.app))
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let headerView = tableView.dequeueReusableHeaderFooterView(withIdentifier: "SectionHeader")
        let title: String
        
        switch sortOption {
        case .default: title = .localized("%lld Apps", arguments: _sortedApps.count)
        case .name, .date: title = _sortedSectionTitles[section]
        }
        
        headerView?.contentConfiguration = UIHostingConfiguration {
            HStack {
                Text(verbatim: title)
                Spacer()
            }
            .font(.headline)
            .padding(.vertical, 2)
        }
        
        return headerView
    }
    
    func sectionIndexTitles(for tableView: UITableView) -> [String]? {
        sortOption == .name ? _sortedSectionTitles : nil
    }
    
    func tableView(_ tableView: UITableView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
        _sortedSectionTitles.firstIndex(of: title) ?? 0
    }
    
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let entry: (source: ASRepository, app: ASRepository.App)
        switch sortOption {
        case .default: entry = _sortedApps[indexPath.row]
        case .name: entry = _groupedAppsByNameFirstLetter[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
        case .date: entry = _groupedAppsByDate[_sortedSectionTitles[indexPath.section]]?[indexPath.row] ?? _sortedApps[indexPath.row]
        }
        
        return UIContextMenuConfiguration(
            identifier: nil,
            previewProvider: nil
        ) { _ in
            let versionsMenu = UIMenu(
                title: .localized("Copy Download URLs"),
                image: UIImage(systemName: "list.bullet"),
                children: self._contextActions(for: entry.app, with: { version in
                    UIPasteboard.general.string = version?.absoluteString
                }, image: UIImage(systemName: "doc.on.clipboard"))
            )
            
            let downloadsMenu = UIMenu(
                title: .localized("Previous Versions"),
                image: UIImage(systemName: "square.and.arrow.down.on.square"),
                children: self._contextActions(for: entry.app, with: { version in
                    if let url = version {
                        _ = DownloadManager.shared.startDownload(
                            from: url,
                            id: entry.app.currentUniqueId
                        )
                    }
                }, image: UIImage(systemName: "arrow.down"))
            )
            
            // Ofuq: the download links of the sources Ofuq manages stay private.
            return UIMenu(children: entry.source.isManaged ? [downloadsMenu] : [downloadsMenu, versionsMenu])
        }
    }
    
    // MARK: Actions
    
    private func _contextActions(
        for app: ASRepository.App,
        with action: @escaping (URL?) -> Void,
        image: UIImage?
    ) -> [UIAction] {
        if let versions = app.versions, !versions.isEmpty {
            return versions.map { version in
                UIAction(
                    title: version.version,
                    image: image
                ) { _ in
                    action(version.downloadURL)
                }
            }
        } else {
            return [
                UIAction(
                    title: app.currentVersion ?? "",
                    image: image
                ) { _ in
                    action(app.currentDownloadUrl)
                }
            ]
        }
    }
}}
