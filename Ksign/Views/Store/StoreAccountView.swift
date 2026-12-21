//
//  StoreAccountView.swift
//  Ofuq
//
//  "My Subscription", from the account menu: the subscription of the receipt (name, end, days left, renew),
//  the health of the certificates (see OfuqCertificateHealth), and this device's code for the admin.
//

import SwiftUI

struct StoreAccountView: View {
	@Environment(\.dismiss) private var _dismiss
	@ObservedObject private var _license = OfuqLicense.shared
	@ObservedObject private var _health = OfuqCertificateHealth.shared
	@State private var _copied = false

	private static let _dateFormatter: DateFormatter = {
		let formatter = DateFormatter()
		formatter.dateStyle = .long
		formatter.timeStyle = .none
		return formatter
	}()

	var body: some View {
		NavigationStack {
			List {
				Section {
					_subscriptionCard
						.listRowInsets(EdgeInsets())
						.listRowBackground(Color.clear)
				}

				Section {
					if _health.items.isEmpty {
						Text(String.localized("No certificate imported yet. Add one in Certificates to install apps."))
							.foregroundStyle(.secondary)
					} else {
						ForEach(_health.items) { item in
							_certificateRow(item)
						}
					}
				} header: {
					HStack {
						Text(String.localized("Certificates"))
						Spacer()
						if _health.isChecking {
							ProgressView()
						}
					}
				} footer: {
					if let checked = _health.lastChecked {
						Text(String.localized("Checked with Apple %@.", arguments: checked.formatted(.relative(presentation: .named))))
					}
				}

				Section {
					HStack {
						VStack(alignment: .leading, spacing: 3) {
							Text(String.localized("Device Code"))
								.font(.subheadline)
								.foregroundStyle(.secondary)
							Text(_shortDeviceCode)
								.font(.body.monospaced().weight(.semibold))
						}
						Spacer()
						Button {
							UIPasteboard.general.string = _license.installId
							_copied = true
							UINotificationFeedbackGenerator().notificationOccurred(.success)
						} label: {
							Label(
								_copied ? String.localized("Copied") : String.localized("Copy"),
								systemImage: _copied ? "checkmark" : "doc.on.doc"
							)
						}
						.buttonStyle(.bordered)
					}
				} footer: {
					Text(String.localized("Send this code to the admin when you ask for help with your subscription."))
				}
			}
			.navigationTitle(String.localized("My Subscription"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button(String.localized("Done")) { _dismiss() }
				}
			}
			.refreshable {
				_license.check(force: true)
				_health.checkRevocation(force: true)
				try? await Task.sleep(nanoseconds: 1_500_000_000)
			}
			.onAppear {
				_health.refresh()
				_health.checkRevocation()
			}
		}
	}

	// MARK: Subscription

	private var _subscriptionCard: some View {
		let days = _license.daysLeft
		let ended = (days ?? 1) <= 0
		let soon = !ended && _license.endsSoon
		let tint: Color = ended ? .red : (soon ? .orange : .accentColor)

		return VStack(alignment: .leading, spacing: 14) {
			HStack(alignment: .top) {
				VStack(alignment: .leading, spacing: 4) {
					Text(String.localized("Ofuq Subscription"))
						.font(.subheadline.weight(.semibold))
						.foregroundStyle(.white.opacity(0.8))
					Text(_license.customerName.isEmpty ? String.localized("Subscriber") : _license.customerName)
						.font(.title2.weight(.bold))
						.foregroundStyle(.white)
						.lineLimit(1)
				}
				Spacer()
				Text(ended ? String.localized("Ended") : (soon ? String.localized("Ends Soon") : String.localized("Active")))
					.font(.caption.weight(.bold))
					.foregroundStyle(.white)
					.padding(.horizontal, 10)
					.padding(.vertical, 5)
					.background(.white.opacity(0.22), in: Capsule())
			}

			if let days, !ended {
				HStack(alignment: .firstTextBaseline, spacing: 6) {
					Text("\(days)")
						.font(.system(size: 44, weight: .bold, design: .rounded))
						.foregroundStyle(.white)
					Text(days == 1 ? String.localized("day left") : String.localized("days left"))
						.font(.headline)
						.foregroundStyle(.white.opacity(0.85))
				}
			}

			if let expires = _license.expires {
				Label(
					String.localized("Ends on %@", arguments: Self._dateFormatter.string(from: expires)),
					systemImage: "calendar"
				)
				.font(.subheadline)
				.foregroundStyle(.white.opacity(0.9))
			}

			if ended || soon, let url = URL(string: _license.contact) {
				Link(destination: url) {
					Text(String.localized("Renew Subscription"))
						.font(.headline)
						.frame(maxWidth: .infinity)
						.padding(.vertical, 11)
						.foregroundStyle(tint)
						.background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
				}
			}
		}
		.padding(20)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			LinearGradient(colors: [tint, tint.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing),
			in: RoundedRectangle(cornerRadius: 24, style: .continuous)
		)
	}

	// MARK: Certificates

	private func _certificateRow(_ item: OfuqCertificateHealth.Item) -> some View {
		HStack(spacing: 12) {
			Image(systemName: _symbol(item.status))
				.font(.title2)
				.foregroundStyle(_color(item.status))
				.frame(width: 30)

			VStack(alignment: .leading, spacing: 3) {
				HStack(spacing: 6) {
					Text(item.name)
						.font(.body.weight(.semibold))
						.lineLimit(1)
					if item.isSelected {
						Text(String.localized("In Use"))
							.font(.caption2.weight(.bold))
							.padding(.horizontal, 6)
							.padding(.vertical, 2)
							.background(Color.accentColor.opacity(0.2), in: Capsule())
					}
				}
				if let team = item.teamName, !team.isEmpty {
					Text(team)
						.font(.caption)
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
				Text(_statusText(item))
					.font(.subheadline)
					.foregroundStyle(_color(item.status))
			}
		}
		.padding(.vertical, 2)
	}

	private func _statusText(_ item: OfuqCertificateHealth.Item) -> String {
		switch item.status {
		case .revoked:
			return .localized("Revoked by Apple: apps signed with it stop opening.")
		case .expired:
			return .localized("Ended")
		case .endsSoon, .good:
			guard let days = item.daysLeft else { return .localized("Valid") }
			return days == 1
				? .localized("Valid, ends tomorrow")
				: .localized("Valid, %@ days left", arguments: String(days))
		}
	}

	private func _symbol(_ status: OfuqCertificateHealth.Item.Status) -> String {
		switch status {
		case .good:     return "checkmark.seal.fill"
		case .endsSoon: return "exclamationmark.triangle.fill"
		case .expired:  return "xmark.seal.fill"
		case .revoked:  return "xmark.octagon.fill"
		}
	}

	private func _color(_ status: OfuqCertificateHealth.Item.Status) -> Color {
		switch status {
		case .good:     return .green
		case .endsSoon: return .orange
		case .expired, .revoked: return .red
		}
	}

	/// The first part of the install id, enough for the admin to find the device.
	private var _shortDeviceCode: String {
		String(_license.installId.prefix(8)).uppercased()
	}
}
