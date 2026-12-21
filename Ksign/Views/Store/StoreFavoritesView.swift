//
//  StoreFavoritesView.swift
//  Ofuq
//
//  Favorites, from the account menu: the apps with a heart, the ones with a new version first.
//

import SwiftUI

struct StoreFavoritesView: View {
	@Environment(\.dismiss) private var _dismiss
	@ObservedObject private var _favorites = OfuqFavorites.shared

	var body: some View {
		NavigationStack {
			List {
				if _favorites.items.isEmpty {
					StoreEmptyState(
						symbol: "heart",
						title: .localized("No Favorites Yet"),
						message: .localized("Tap the heart on an app's page. Ofuq tells you when a favorite gets a new version.")
					)
					.listRowBackground(Color.clear)
				} else {
					ForEach(_sorted) { item in
						NavigationLink(value: item) {
							HStack(spacing: 0) {
								StoreAppRow(item: item, iconSize: 54)
								if _favorites.isNew(item.app) {
									Text(String.localized("New"))
										.font(.caption2.weight(.bold))
										.foregroundStyle(.white)
										.padding(.horizontal, 7)
										.padding(.vertical, 3)
										.background(Color.red, in: Capsule())
										.padding(.leading, 6)
								}
							}
						}
						.swipeActions(edge: .trailing) {
							Button(role: .destructive) {
								_favorites.toggle(item.app)
							} label: {
								Label(String.localized("Remove"), systemImage: "heart.slash")
							}
						}
					}
				}
			}
			.navigationTitle(String.localized("Favorites"))
			.navigationBarTitleDisplayMode(.inline)
			.navigationDestination(for: StoreApp.self) { item in
				StoreAppDetailView(item: item)
			}
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button(String.localized("Done")) { _dismiss() }
				}
			}
		}
	}

	/// New versions first, then the newest.
	private var _sorted: [StoreApp] {
		let items = _favorites.items
		return items.filter { _favorites.isNew($0.app) } + items.filter { !_favorites.isNew($0.app) }
	}
}
