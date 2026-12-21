//
//  OfuqNotifications.swift
//  Ofuq
//
//  Local notifications of Ofuq: an app ready to install after its download finished in the background,
//  new versions of installed and favorite apps, the end of the subscription and of the certificate,
//  and new messages from the owner (fetched with the signed license answer).
//  Nothing leaves the iPhone: they are scheduled on the device, never pushed by a server.
//
//  Permission is asked once, the first time it is useful (the first install from the store). After a
//  "Don't Allow" nothing is asked again; Settings > Notifications still turns them on.
//

import Foundation
import UserNotifications
import UIKit

enum OfuqNotifications {
	/// `userInfo["ofuq.action"]` of a notification, what a tap on it opens.
	enum Action: String {
		case updates
		case account
		case messages
	}

	private static let _center = UNUserNotificationCenter.current()
	private static let _delegate = _Delegate()

	/// Called once at launch: lets notifications show while Ofuq is open, and handles taps.
	static func setUp() {
		_center.delegate = _delegate
	}

	/// Asks for permission once, when it has never been asked.
	static func requestIfNeeded() {
		_center.getNotificationSettings { settings in
			guard settings.authorizationStatus == .notDetermined else { return }
			_center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
		}
	}

	/// Shows a notification now, or at `date`, replacing an earlier one with the same `id`.
	/// Does nothing when notifications are not allowed, or when `date` has passed.
	static func post(
		id: String,
		title: String,
		body: String,
		at date: Date? = nil,
		action: Action? = nil
	) {
		_center.getNotificationSettings { settings in
			switch settings.authorizationStatus {
			case .authorized, .provisional, .ephemeral:
				break
			default:
				return
			}

			let content = UNMutableNotificationContent()
			content.title = title
			content.body = body
			content.sound = .default
			if let action {
				content.userInfo = ["ofuq.action": action.rawValue]
			}

			var trigger: UNNotificationTrigger?
			if let date {
				let interval = date.timeIntervalSinceNow
				guard interval > 1 else { return }
				trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
			}

			_center.removePendingNotificationRequests(withIdentifiers: [id])
			_center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
		}
	}

	/// Cancels scheduled notifications that are no longer true (a renewed subscription, a new certificate).
	static func cancel(_ ids: [String]) {
		_center.removePendingNotificationRequests(withIdentifiers: ids)
	}

	private final class _Delegate: NSObject, UNUserNotificationCenterDelegate {
		func userNotificationCenter(
			_ center: UNUserNotificationCenter,
			willPresent notification: UNNotification,
			withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
		) {
			completionHandler([.banner, .list, .sound])
		}

		func userNotificationCenter(
			_ center: UNUserNotificationCenter,
			didReceive response: UNNotificationResponse,
			withCompletionHandler completionHandler: @escaping () -> Void
		) {
			let raw = response.notification.request.content.userInfo["ofuq.action"] as? String
			DispatchQueue.main.async {
				switch raw.flatMap(Action.init(rawValue:)) {
				case .updates:
					// The window opens once the store is on screen (and the license allows it).
					OfuqUpdates.shared.isPresentingWindow = true
				case .messages:
					OfuqMessages.shared.isPresentingInbox = true
				case .account, .none:
					break
				}
				completionHandler()
			}
		}
	}
}
