//
//  StoreTodayView.swift
//  Ofuq
//
//  The Today tab: the date, a large title and tall image cards, with a few list cards in between.
//

import SwiftUI
import CoreData

struct StoreTodayView: View {
	@ObservedObject private var _catalog = StoreCatalog.shared
	/// Ofuq: large pictures between the apps, managed from GitHub (cards/ folder).
	@ObservedObject private var _cards = StoreBanners.cards
	/// Ofuq: what subscribers downloaded most this week (counted by ofuq-store.com).
	@ObservedObject private var _weekTop = StoreTopWeek.shared
	@State private var _destination: StoreDestination?

	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)]
	) private var _sources: FetchedResults<AltSource>

	private static let _dateFormatter: DateFormatter = {
		let formatter = DateFormatter()
		formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
		return formatter
	}()

	var body: some View {
		NavigationStack {
			ScrollView {
				LazyVStack(alignment: .leading, spacing: 26) {
					_header
					// Ofuq: apps with a newer version, hidden when everything is up to date.
					StoreUpdatesBanner()
					// Ofuq: unread messages from the owner, hidden when there are none.
					StoreMessagesBanner()
					// Ofuq: pictures managed from GitHub (banners/ folder), hidden when there are none.
					StoreBannerCarousel()
					_content
				}
				.padding(.horizontal, 20)
				.padding(.bottom, 32)
				.frame(maxWidth: 720)
				.frame(maxWidth: .infinity)
			}
			.refreshable {
				async let banners: Void = StoreBanners.shared.refresh(force: true)
				async let cards: Void = StoreBanners.cards.refresh(force: true)
				async let weekTop: Void = StoreTopWeek.shared.refresh(force: true)
				await _catalog.refresh(_sources)
				await banners
				await cards
				await weekTop
			}
			.task {
				async let banners: Void = StoreBanners.shared.refresh()
				async let weekTop: Void = StoreTopWeek.shared.refresh()
				await StoreBanners.cards.refresh()
				await banners
				await weekTop
			}
			.toolbar(.hidden, for: .navigationBar)
			.navigationDestination(for: StoreApp.self) { item in
				StoreAppDetailView(item: item)
			}
			.navigationDestination(for: StoreCollection.self) { collection in
				StoreCollectionView(collection: collection)
			}
		}
		.storeDestinationSheet($_destination)
	}

	// MARK: Header

	private var _header: some View {
		HStack(alignment: .center) {
			VStack(alignment: .leading, spacing: 2) {
				Text(Self._dateFormatter.string(from: Date()))
					.font(.footnote.weight(.semibold))
					.foregroundStyle(.secondary)
					.textCase(.uppercase)
				Text(String.localized("Today"))
					.font(.largeTitle.weight(.bold))
			}
			Spacer()
			StoreAccountButton(destination: $_destination)
		}
		.padding(.top, 14)
	}

	// MARK: Content

	@ViewBuilder
	private var _content: some View {
		let week = Calendar(identifier: .iso8601).component(.weekOfYear, from: Date())
		let candidates = _catalog.topGames.prefix(12)
		let game = candidates.isEmpty ? nil : candidates[(week - 1) % candidates.count]
		let stories = _catalog.todayStories.filter { $0.id != game?.id }
		let cards = _cards.items

		if let latest = _catalog.apps.first {
			NavigationLink(value: StoreCollection.newest) {
				HStack(spacing: 14) {
					StoreAppIcon(app: latest.app, source: latest.source, isGame: latest.isGame, size: 60)
					VStack(alignment: .leading, spacing: 4) {
						Text(String.localized("New in Ofuq")).font(.title2.bold())
						Text(latest.name).font(.subheadline).foregroundStyle(.secondary)
					}
					Spacer()
					Image(systemName: "chevron.forward")
				}
				.padding(18)
				.background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
			}
			.buttonStyle(.plain)
		}
		if let game {
			NavigationLink(value: game) {
				StoreFeatureCard(item: game, height: 310, editorialTitle: .localized("Game of the Week"))
			}
			.buttonStyle(StoreCardButtonStyle())
		}

		// Ofuq: real downloads of the last 7 days, shown once there are enough to rank.
		if _weekTop.items.count >= 3 {
			_listCard(
				caption: .localized("What Ofuq subscribers download"),
				title: StoreCollection.weekTop.title,
				collection: .weekTop,
				items: Array(_weekTop.items.prefix(5))
			)
		}

		if stories.isEmpty {
			ForEach(cards) { card in
				StorePictureCard(banner: card)
			}
			if _catalog.apps.isEmpty { _placeholder }
		} else {
			ForEach(Array(stories.enumerated()), id: \.element.id) { index, item in
				NavigationLink(value: item) {
					StoreFeatureCard(item: item)
				}
				.buttonStyle(StoreCardButtonStyle())

				// A picture after the 1st, 4th, 7th… app card.
				if index % 3 == 0, index / 3 < cards.count {
					StorePictureCard(banner: cards[index / 3])
				}

				if index == 1 {
					_listCard(
						caption: .localized("Fresh from your sources"),
						title: .localized("Latest Updates"),
						collection: .newest,
						items: Array(_catalog.apps.prefix(4))
					)
				}

				if index == 4, !_catalog.games.isEmpty {
					_listCard(
						caption: .localized("Emulators and games"),
						title: StoreCollection.topGames.title,
						collection: .topGames,
						items: Array(_catalog.items(for: .topGames).prefix(4))
					)
				}

				if index == 7, !_catalog.nonGames.isEmpty {
					_listCard(
						caption: .localized("Tools for work and study"),
						title: StoreCollection.topApps.title,
						collection: .topApps,
						items: Array(_catalog.items(for: .topApps).prefix(4))
					)
				}
			}

			// The pictures left after the last app card.
			ForEach(Array(cards.dropFirst((stories.count + 2) / 3))) { card in
				StorePictureCard(banner: card)
			}
		}
	}

	private func _listCard(
		caption: String,
		title: String,
		collection: StoreCollection,
		items: [StoreApp]
	) -> some View {
		VStack(alignment: .leading, spacing: 12) {
			NavigationLink(value: collection) {
				HStack(alignment: .center) {
					VStack(alignment: .leading, spacing: 2) {
						Text(caption)
							.font(.caption.weight(.bold))
							.foregroundStyle(.secondary)
							.textCase(.uppercase)
						Text(title)
							.font(.title2.weight(.bold))
							.foregroundStyle(.primary)
					}
					Spacer()
					Image(systemName: "chevron.forward")
						.font(.body.weight(.semibold))
						.foregroundStyle(.secondary)
				}
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)

			ForEach(items) { item in
				NavigationLink(value: item) {
					StoreAppRow(item: item, iconSize: 54)
				}
				.buttonStyle(.plain)

				if item.id != items.last?.id {
					Divider()
						.padding(.leading, 68)
				}
			}
		}
		.padding(18)
		.background(
			Color(uiColor: .secondarySystemBackground),
			in: RoundedRectangle(cornerRadius: 28, style: .continuous)
		)
	}

	@ViewBuilder
	private var _placeholder: some View {
		if _sources.isEmpty {
			VStack(spacing: 16) {
				StoreEmptyState(
					symbol: "globe.desk",
					title: .localized("No Sources"),
					message: .localized("Add a source to fill the store with apps.")
				)
				Button {
					_destination = .sources
				} label: {
					Text(String.localized("Add Source"))
						.font(.headline)
						.padding(.horizontal, 12)
				}
				.buttonStyle(.borderedProminent)
			}
			.frame(maxWidth: .infinity)
			.padding(.top, 60)
		} else {
			StoreLoadState { await _catalog.refresh(_sources) }
			.frame(maxWidth: .infinity)
			.padding(.top, 90)
		}
	}
}

// MARK: - Card press effect
struct StoreCardButtonStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.scaleEffect(configuration.isPressed ? 0.97 : 1)
			.animation(.easeOut(duration: 0.2), value: configuration.isPressed)
	}
}

// MARK: - Detail
struct StoreAppDetailView: View {
	let item: StoreApp

	@ObservedObject private var _favorites = OfuqFavorites.shared

	var body: some View {
		let isFavorite = _favorites.isFavorite(item.app)

		SourceAppsDetailView(source: item.source, app: item.app)
			.toolbar(.visible, for: .navigationBar)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button {
						UIImpactFeedbackGenerator(style: .light).impactOccurred()
						_favorites.toggle(item.app)
					} label: {
						Image(systemName: isFavorite ? "heart.fill" : "heart")
							.foregroundStyle(isFavorite ? Color.red : Color.accentColor)
					}
					.accessibilityLabel(Text(isFavorite ? String.localized("Remove from Favorites") : String.localized("Add to Favorites")))
				}
			}
			.onAppear {
				_favorites.markSeen(item.app)
			}
	}
}
