//
//  SourcesView.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import CoreData
import AltSourceKit
import SwiftUI
import NimbleViews

// MARK: - View
struct SourcesView: View {
	@StateObject var viewModel = SourcesViewModel.shared
	@State private var _isAddingPresenting = false
	@State private var _searchText = ""
	
	private var _filteredSources: [AltSource] {
		_personalSources.filter { _searchText.isEmpty || ($0.name?.localizedCaseInsensitiveContains(_searchText) ?? false) }
	}
	
	private var _personalSources: [AltSource] { _sources.filter { !$0.isBuiltIn } }

	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)],
		animation: .snappy
	) private var _sources: FetchedResults<AltSource>
	
	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("My Sources")) {
			NBListAdaptable {
				if !_personalSources.isEmpty {
					Section {
						NavigationLink {
							SourceAppsView(object: _personalSources, viewModel: viewModel)
						} label: {
							HStack(spacing: 9) {
								Image("Repositories").appIconStyle()
								NBTitleWithSubtitleView(
									title: .localized("All Repositories"),
									subtitle: .localized("See all apps from your sources")
								)
							}
						}
						.buttonStyle(.plain)
					}

					NBSection(
						.localized("Repositories"),
						secondary: _filteredSources.count.description
					) {
						ForEach(_filteredSources) { source in
							NavigationLink {
								SourceAppsView(object: [source], viewModel: viewModel)
							} label: {
								SourcesCellView(source: source)
							}
							.buttonStyle(.plain)
						}
					}
				}
			}
			.searchable(text: $_searchText, placement: .platform())
			.overlay {
				if _personalSources.isEmpty {
					VStack(spacing: 12) {
						Image(systemName: "globe").font(.largeTitle)
						Text(String.localized("Get started by adding your first repository."))
						Button(String.localized("Add Source")) { _isAddingPresenting = true }
							.buttonStyle(.borderedProminent)
					}
					.multilineTextAlignment(.center)
					.padding()
				}
			}
			.toolbar {
				NBToolbarButton(
					systemImage: "plus",
					style: .icon,
					placement: .topBarTrailing
				) {
					_isAddingPresenting = true
				}
			}
			.sheet(isPresented: $_isAddingPresenting) {
				SourcesAddView()
					.presentationDetents([.medium])
			}
			.refreshable {
				// Picks up sources added or removed on GitHub, too.
				RemoteSources.sync()
				await viewModel.fetchSources(_sources, refresh: true)
			}
		}
		.task(id: Array(_sources)) {
			await viewModel.fetchSources(_sources)
		}
	}
}
