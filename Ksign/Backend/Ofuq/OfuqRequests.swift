//
//  OfuqRequests.swift
//  Ofuq
//
//  "Request an app": a subscriber who doesn't find an app asks for it. ofuq-store.com keeps the requests
//  (with the session, so only subscribers can ask, five a day at most), and Wasl > الطلبات والرسائل lists them,
//  most asked first. When the owner marks one added, everyone who asked gets a message inside Ofuq.
//

import Foundation

enum OfuqRequests {
	enum Result: Equatable {
		case sent
		case already
		case tooMany(String)
		case failed
	}

	/// The name the request screen starts with (the search that found nothing). Main queue.
	static var draftName = ""

	static func takeDraft() -> String {
		defer { draftName = "" }
		return draftName
	}

	static func send(name: String, note: String) async -> Result {
		guard
			let session = OfuqLicense.currentSession(),
			let url = URL(string: "\(Ofuq.api)/request"),
			let body = try? JSONSerialization.data(withJSONObject: ["session": session, "name": name, "note": note])
		else {
			return .failed
		}
		var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
		request.httpMethod = "POST"
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.httpBody = body

		guard
			let result = try? await URLSession.shared.data(for: request),
			let http = result.1 as? HTTPURLResponse
		else {
			return .failed
		}
		let json = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]
		switch http.statusCode {
		case 200:
			return json?["already"] as? Bool == true ? .already : .sent
		case 429:
			return .tooMany(json?["message"] as? String ?? "")
		default:
			return .failed
		}
	}
}
