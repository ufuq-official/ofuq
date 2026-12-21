//
//  OfuqMessagesView.swift
//  Ofuq
//
//  The messages from the owner (see OfuqMessages): the window that lists them, and the card on the Today tab
//  while one is new.
//

import SwiftUI

struct OfuqMessagesView: View {
	@ObservedObject private var _messages = OfuqMessages.shared
	@Environment(\.dismiss) private var _dismiss
	/// The marks of what was new when the window opened (cleared once it closes).
	@State private var _newIds: Set<Int> = []

	var body: some View {
		NavigationStack {
			Group {
				if _messages.items.isEmpty {
					StoreEmptyState(
						symbol: "envelope.open",
						title: .localized("No Messages"),
						message: .localized("Messages from Ofuq show here.")
					)
				} else {
					List(_messages.items) { message in
						_row(message)
					}
					.listStyle(.insetGrouped)
				}
			}
			.navigationTitle(String.localized("Messages"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button(String.localized("Close")) { _dismiss() }
				}
			}
		}
		.onAppear {
			_newIds = Set(_messages.unseen.map(\.id))
			_messages.markAllSeen()
		}
	}

	private func _row(_ message: OfuqMessages.Message) -> some View {
		VStack(alignment: .leading, spacing: 8) {
			HStack(alignment: .firstTextBaseline, spacing: 8) {
				if _newIds.contains(message.id) {
					Circle()
						.fill(Color.accentColor)
						.frame(width: 8, height: 8)
						.accessibilityLabel(Text(String.localized("New")))
				}
				Text(message.title)
					.font(.headline)
				Spacer(minLength: 8)
				Text(message.date, style: .date)
					.font(.caption)
					.foregroundStyle(.secondary)
			}
			if !message.body.isEmpty {
				Text(message.body)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.textSelection(.enabled)
			}
			if let url = message.url {
				Link(destination: url) {
					Label(String.localized("Open Link"), systemImage: "arrow.up.forward.square")
						.font(.subheadline.weight(.semibold))
				}
			}
		}
		.padding(.vertical, 4)
	}
}

// MARK: - Today card
/// The newest message nobody opened yet, at the top of the Today tab.
struct StoreMessagesBanner: View {
	@ObservedObject private var _messages = OfuqMessages.shared

	var body: some View {
		if let newest = _messages.unseen.first {
			let count = _messages.unseen.count
			Button {
				_messages.isPresentingInbox = true
			} label: {
				HStack(spacing: 12) {
					ZStack {
						Circle()
							.fill(Color.accentColor.opacity(0.18))
						Image(systemName: "envelope.badge.fill")
							.font(.system(size: 20, weight: .semibold))
							.foregroundStyle(.tint)
					}
					.frame(width: 44, height: 44)

					VStack(alignment: .leading, spacing: 2) {
						Text(count == 1
							 ? String.localized("New Message from Ofuq")
							 : String.localized("%@ New Messages from Ofuq", arguments: String(count)))
							.font(.caption.weight(.bold))
							.foregroundStyle(.secondary)
						Text(newest.title)
							.font(.headline)
							.foregroundStyle(.primary)
							.lineLimit(2)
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
}
