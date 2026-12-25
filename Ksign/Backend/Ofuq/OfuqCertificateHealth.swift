//
//  OfuqCertificateHealth.swift
//  Ofuq
//
//  The state of the imported certificates, so a subscriber learns that a certificate ends or was revoked
//  before an install fails: days left, revoked by Apple (asked to Apple's OCSP server once a day, the same
//  check as the refresh button of Certificates), and reminders 7 days and 1 day before the selected
//  certificate ends.
//

import Foundation
import CoreData
import Combine

final class OfuqCertificateHealth: ObservableObject {
	static let shared = OfuqCertificateHealth()

	struct Item: Identifiable, Equatable {
		enum Status: Equatable {
			case good
			/// Ends in 7 days or less.
			case endsSoon
			case expired
			case revoked
		}

		let id: String
		let name: String
		let teamName: String?
		let expiration: Date?
		let isSelected: Bool
		let status: Status

		/// Whole days left (0 on the last day), nil without a known end.
		var daysLeft: Int? {
			guard let expiration else { return nil }
			let seconds = expiration.timeIntervalSinceNow
			return seconds <= 0 ? 0 : Int((seconds / 86_400).rounded(.up))
		}
	}

	@Published private(set) var items: [Item] = []
	@Published private(set) var lastChecked: Date?
	@Published private(set) var isChecking = false

	/// The selected certificate (the one installs use) is revoked, expired or ends within 7 days.
	var needsAttention: Bool {
		guard let selected = items.first(where: \.isSelected) else { return false }
		return selected.status != .good
	}

	private static let _lastCheckKey = "ofuq.certificateHealth.lastCheck"
	private static let _reminderIDs = ["ofuq.certificate.7d", "ofuq.certificate.1d"]
	private static let _soon: TimeInterval = 7 * 86_400
	private var _cancellables = Set<AnyCancellable>()

	private init() {
		let last = UserDefaults.standard.double(forKey: Self._lastCheckKey)
		lastChecked = last > 0 ? Date(timeIntervalSince1970: last) : nil

		// A certificate added, removed, selected or found revoked.
		NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange, object: Storage.shared.context)
			.merge(with: NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification))
			.debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
			.sink { [weak self] _ in self?.refresh() }
			.store(in: &_cancellables)

		DispatchQueue.main.async { self.refresh() }
	}

	// MARK: State

	/// Reads the certificates again (no network). Main queue.
	func refresh() {
		let request = NSFetchRequest<CertificatePair>(entityName: "CertificatePair")
		request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
		let certificates = (try? Storage.shared.context.fetch(request)) ?? []
		let selectedIndex = UserDefaults.standard.integer(forKey: "feather.selectedCert")

		let fresh: [Item] = certificates.enumerated().compactMap { index, certificate in
			guard let uuid = certificate.uuid else { return nil }
			let status: Item.Status
			if certificate.revoked {
				status = .revoked
			} else if let expiration = certificate.expiration, expiration < Date() {
				status = .expired
			} else if let expiration = certificate.expiration, expiration.timeIntervalSinceNow < Self._soon {
				status = .endsSoon
			} else {
				status = .good
			}
			let decoded = Storage.shared.getProvisionFileDecoded(for: certificate)
			return Item(
				id: uuid,
				name: certificate.nickname ?? decoded?.Name ?? .localized("Certificate"),
				teamName: decoded?.TeamName,
				expiration: certificate.expiration,
				isSelected: index == selectedIndex,
				status: status
			)
		}

		if fresh != items {
			items = fresh
			_scheduleReminders()
		}
	}

	// MARK: Revocation

	/// Asks Apple whether the certificates were revoked: once a day, or now with `force` (pull to refresh).
	func checkRevocation(force: Bool = false) {
		DispatchQueue.main.async {
			guard !self.isChecking else { return }
			if !force, let last = self.lastChecked, Date().timeIntervalSince(last) < 86_400 { return }

			let request = NSFetchRequest<CertificatePair>(entityName: "CertificatePair")
			let certificates = ((try? Storage.shared.context.fetch(request)) ?? []).filter { !$0.revoked }
			self.lastChecked = Date()
			UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self._lastCheckKey)
			guard !certificates.isEmpty else { return }

			self.isChecking = true
			for certificate in certificates {
				// Marks the certificate revoked when Apple says so (Core Data change → refresh()).
				Storage.shared.revokagedCertificate(for: certificate)
			}
			// The checks answer within a few seconds; the spinner is only a hint.
			DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
				self.isChecking = false
				self.refresh()
			}
		}
	}

	// MARK: Reminders

	private func _scheduleReminders() {
		OfuqNotifications.cancel(Self._reminderIDs)
		guard
			let selected = items.first(where: \.isSelected),
			selected.status != .revoked,
			let expiration = selected.expiration,
			expiration > Date()
		else {
			return
		}

		OfuqNotifications.post(
			id: Self._reminderIDs[0],
			title: .localized("Certificate Ends Soon"),
			body: .localized("Your certificate %@ ends in 7 days. Renew it so you can keep installing apps.", arguments: selected.name),
			at: expiration.addingTimeInterval(-7 * 86_400),
			action: .account
		)
		OfuqNotifications.post(
			id: Self._reminderIDs[1],
			title: .localized("Certificate Ends Tomorrow"),
			body: .localized("Your certificate %@ ends tomorrow. Apps signed with it stop opening when it ends.", arguments: selected.name),
			at: expiration.addingTimeInterval(-86_400),
			action: .account
		)
	}
}
