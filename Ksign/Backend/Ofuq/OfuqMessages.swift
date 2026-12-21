//
//  OfuqMessages.swift
//  Ofuq
//
//  Messages from the owner (Wasl > الطلبات والرسائل): to every subscriber, to one receipt, or "the app you
//  asked for is in Ofuq now". They come inside the signed check answer (see OfuqSignature), so nobody between
//  the app and the site can fake one. Kept on the device; a message the owner deletes goes at the next check.
//  New ones show as a card on the Today tab and a number on the account button, and as a notification when
//  the background refresh finds them while Ofuq is closed.
//

import Foundation
import UIKit

final class OfuqMessages: ObservableObject {
	static let shared = OfuqMessages()

	struct Message: Codable, Identifiable, Equatable {
		let id: Int
		let title: String
		let body: String
		let link: String
		/// When the owner sent it (milliseconds since 1970).
		let at: Double

		var date: Date { Date(timeIntervalSince1970: at / 1000) }

		/// Only https links open (the site refuses others too).
		var url: URL? {
			guard let url = URL(string: link), url.scheme?.lowercased() == "https" else { return nil }
			return url
		}
	}

	/// Newest first.
	@Published private(set) var items: [Message] = []
	@Published private(set) var seenIds: Set<Int> = []
	/// The messages window (opened from the Today card, the account menu or a notification).
	@Published var isPresentingInbox = false

	private static let _itemsKey = "ofuq.messages.items"
	private static let _seenKey = "ofuq.messages.seen"
	private static let _notifiedKey = "ofuq.messages.notified"

	private init() {
		let defaults = UserDefaults.standard
		if let data = defaults.data(forKey: Self._itemsKey),
		   let saved = try? JSONDecoder().decode([Message].self, from: data) {
			items = saved
		}
		seenIds = Set(defaults.array(forKey: Self._seenKey) as? [Int] ?? [])
	}

	var unseen: [Message] { items.filter { !seenIds.contains($0.id) } }

	/// The `messages` of a signed check answer. Main queue.
	func update(_ raw: Any?) {
		guard let list = raw as? [[String: Any]] else { return }
		let fresh: [Message] = list.compactMap { entry in
			guard
				let id = (entry["id"] as? NSNumber)?.intValue,
				let title = entry["title"] as? String,
				!title.isEmpty
			else {
				return nil
			}
			return Message(
				id: id,
				title: title,
				body: entry["body"] as? String ?? "",
				link: entry["link"] as? String ?? "",
				at: (entry["at"] as? NSNumber)?.doubleValue ?? 0
			)
		}
		.sorted { $0.id > $1.id }

		// Seen on screen while Ofuq is open: no notification for them later.
		if UIApplication.shared.applicationState == .active, let newest = fresh.first {
			let defaults = UserDefaults.standard
			defaults.set(max(defaults.integer(forKey: Self._notifiedKey), newest.id), forKey: Self._notifiedKey)
		}
		guard fresh != items else { return }
		items = fresh
		// The marks of messages that are gone are forgotten.
		seenIds.formIntersection(fresh.map(\.id))
		_save()
	}

	func markAllSeen() {
		let ids = items.map(\.id)
		guard !Set(ids).isSubset(of: seenIds) else { return }
		seenIds.formUnion(ids)
		_save()
	}

	/// One notification for the messages that came while Ofuq was closed, each message once.
	func notifyNew() {
		let defaults = UserDefaults.standard
		let notified = defaults.integer(forKey: Self._notifiedKey)
		let new = unseen.filter { $0.id > notified }
		guard let newest = new.first else { return }
		defaults.set(newest.id, forKey: Self._notifiedKey)
		OfuqNotifications.post(
			id: "ofuq.message.\(newest.id)",
			title: newest.title,
			body: new.count == 1
				? (newest.body.isEmpty ? .localized("A new message from Ofuq.") : newest.body)
				: .localized("%@ new messages from Ofuq.", arguments: String(new.count)),
			action: .messages
		)
	}

	private func _save() {
		let defaults = UserDefaults.standard
		if let data = try? JSONEncoder().encode(items) {
			defaults.set(data, forKey: Self._itemsKey)
		}
		defaults.set(Array(seenIds), forKey: Self._seenKey)
	}
}
