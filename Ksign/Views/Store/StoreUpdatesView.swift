//
//  StoreUpdatesView.swift
//  Ofuq
//
//  The updates window: the apps Ofuq installed that have a newer version in the store (see OfuqUpdates).
//  It opens by itself once when Ofuq starts and there is something to update, and from the account menu.
//

import SwiftUI

struct StoreUpdatesSheet: View {
	@Environment(\.dismiss) private var _dismiss
	@ObservedObject private var _updates = OfuqUpdates.shared
	@ObservedObject private var _installer = StoreInstaller.shared
	@AppStorage(OfuqUpdates.showOnLaunchKey) private var _showOnLaunch = true
	@State private var _token = UUID()

	var body: some View {
		NavigationStack {
			List {
				if _updates.available.isEmpty {
					Section {
						StoreEmptyState(
							symbol: "checkmark.seal.fill",
							title: .localized("All Apps Are Up to Date"),
							message: .localized("Apps you install from Ofuq show here when a new version comes out.")
						)
					}
				} else {
					Section {
						ForEach(_updates.available) { update in
							StoreUpdateRow(update: update)
						}
					} footer: {
						Text(String.localized("An update keeps the app's data: it replaces the app on your iPhone instead of installing a second copy."))
					}
				}

				Section {
					Toggle(String.localized("Show Updates When Ofuq Opens"), isOn: $_showOnLaunch)
				}
			}
			.navigationTitle(String.localized("Updates"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Later")) {
						_dismiss()
					}
				}
				ToolbarItem(placement: .confirmationAction) {
					if _updates.available.count > 1 {
						Button(String.localized("Update All")) {
							_updates.updateAll()
						}
						.fontWeight(.semibold)
					}
				}
			}
		}
		// The install sheet of an update opens over this window (see StoreInstaller).
		.sheet(item: $_installer.windowInstallTarget) { app in
			InstallPreviewView(app: app.base)
				.presentationDetents([.height(200)])
				.presentationDragIndicator(.visible)
		}
		.onAppear { _installer.updatesWindowDidAppear(_token) }
		.onDisappear { _installer.updatesWindowDidDisappear(_token) }
	}
}

// MARK: - Row
struct StoreUpdateRow: View {
	let update: OfuqUpdate

	@ObservedObject private var _updates = OfuqUpdates.shared
	@ObservedObject private var _installer = StoreInstaller.shared
	@ObservedObject private var _downloads = DownloadManager.shared
	@State private var _isExpanded = false

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack(spacing: 12) {
				StoreAppIcon(app: update.item.app, source: update.item.source, isGame: update.item.isGame, size: 54)

				VStack(alignment: .leading, spacing: 3) {
					Text(update.record.name)
						.font(.body.weight(.semibold))
						.lineLimit(1)
					Text(_versionLine)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(1)
					if let size = update.item.app.currentSize {
						Text(size.formattedByteCount)
							.font(.caption)
							.foregroundStyle(.secondary)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)

				_button
			}

			if let notes = update.item.app.currentWhatsNew?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
				Text(notes)
					.font(.footnote)
					.foregroundStyle(.secondary)
					.lineLimit(_isExpanded ? nil : 3)
					.frame(maxWidth: .infinity, alignment: .leading)
					.contentShape(Rectangle())
					.onTapGesture {
						withAnimation(.easeInOut(duration: 0.2)) { _isExpanded.toggle() }
					}
			}
		}
		.padding(.vertical, 4)
		.swipeActions(edge: .trailing) {
			Button(role: .destructive) {
				_updates.markRemoved(update)
			} label: {
				Label(String.localized("I Deleted It"), systemImage: "trash")
			}
		}
		.contextMenu {
			Button {
				_updates.update(update)
			} label: {
				Label(String.localized("Update"), systemImage: "arrow.down.app")
			}
			Button(role: .destructive) {
				_updates.markRemoved(update)
			} label: {
				Label(String.localized("I Deleted It"), systemImage: "trash")
			}
		}
	}

	/// "Version 1.3 • You have 1.2"
	private var _versionLine: String {
		.localized("Version %@ • You have %@", arguments: update.newVersion, update.record.version)
	}

	@ViewBuilder
	private var _button: some View {
		let id = update.item.app.currentUniqueId
		if let download = _downloads.getDownload(by: id) {
			StoreDownloadControl(download: download)
		} else if _installer.phases[id] == .signing {
			ProgressView()
				.frame(width: 30, height: 30)
		} else if _updates.isQueued(update) {
			Image(systemName: "clock")
				.font(.system(size: 18, weight: .semibold))
				.foregroundStyle(.secondary)
				.frame(width: 30, height: 30)
				.accessibilityLabel(Text(String.localized("Waiting")))
		} else {
			Button {
				_updates.update(update)
			} label: {
				Text(String.localized("Update"))
					.font(.subheadline.weight(.bold))
					.lineLimit(1)
					.fixedSize()
					.padding(.horizontal, 16)
					.padding(.vertical, 6)
					.foregroundStyle(.tint)
					.background(Color(uiColor: .tertiarySystemFill), in: Capsule())
					.contentShape(Capsule())
			}
			.buttonStyle(.borderless)
		}
	}
}

// MARK: - Today card
/// "3 updates available", at the top of the Today tab while there are updates.
struct StoreUpdatesBanner: View {
	@ObservedObject private var _updates = OfuqUpdates.shared

	var body: some View {
		if !_updates.available.isEmpty {
			Button {
				_updates.isPresentingWindow = true
			} label: {
				HStack(spacing: 12) {
					ZStack {
						Circle()
							.fill(Color.accentColor.opacity(0.18))
						Image(systemName: "arrow.down.app.fill")
							.font(.system(size: 20, weight: .semibold))
							.foregroundStyle(.tint)
					}
					.frame(width: 44, height: 44)

					VStack(alignment: .leading, spacing: 2) {
						Text(_title)
							.font(.headline)
							.foregroundStyle(.primary)
						Text(_names)
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
					.frame(maxWidth: .infinity, alignment: .leading)

					Image(systemName: "chevron.forward")
						.font(.body.weight(.semibold))
						.foregroundStyle(.secondary)
				}
				.padding(16)
				.background(
					Color(uiColor: .secondarySystemBackground),
					in: RoundedRectangle(cornerRadius: 22, style: .continuous)
				)
			}
			.buttonStyle(StoreCardButtonStyle())
		}
	}

	private var _title: String {
		let count = _updates.available.count
		return count == 1
			? .localized("1 Update Available")
			: .localized("%@ Updates Available", arguments: String(count))
	}

	private var _names: String {
		_updates.available.prefix(3).map(\.record.name).joined(separator: "، ")
	}
}
