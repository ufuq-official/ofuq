//
//  OfuqSignature.swift
//  Ofuq
//
//  ofuq-store.com signs its answers to the activation check, the activation and the update policy with an
//  Ed25519 key ("signed answers" in functions/api of ofuq-site). The app has the public key built in and reads
//  only the signed copy of an answer, so a proxy, a VPN app's script or a tweak can't turn "locked" into
//  "allowed", reuse another device's answer (each one carries the request's random nonce and this install's
//  id), or slip a fake message from the owner into the app. An answer that fails is treated like no answer.
//

import Foundation
import CryptoKit
import Security

enum OfuqSignature {
	/// The site's public keys, as https://ofuq-store.com/api/app/key shows them. Before the site ever changes
	/// its key, the new one is added here first, so the copies already installed keep trusting the answers.
	static let publicKeys: [String] = [
		"+zskl58hXO1ZcJV6zayNCe1HSPpjj7wuw4sArSDhPwY=",
	]

	private static let _keys: [Curve25519.Signing.PublicKey] = publicKeys.compactMap { text in
		guard let raw = Data(base64Encoded: text), raw.count == 32 else { return nil }
		return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
	}

	/// A random value for one request; the signed answer has to carry it back.
	static func nonce() -> String {
		var bytes = [UInt8](repeating: 0, count: 24)
		if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
			bytes = (0..<24).map { _ in UInt8.random(in: .min ... .max) }
		}
		return Data(bytes).base64EncodedString()
			.replacingOccurrences(of: "+", with: "-")
			.replacingOccurrences(of: "/", with: "_")
			.replacingOccurrences(of: "=", with: "")
	}

	/// The signed copy of an answer `{..., "signed": base64 JSON, "sig": base64}`, when the signature is right.
	static func signedData(of answer: Data) -> Data? {
		guard
			let outer = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
			let signed = (outer["signed"] as? String).flatMap({ Data(base64Encoded: $0) }),
			let signature = (outer["sig"] as? String).flatMap({ Data(base64Encoded: $0) }),
			_keys.contains(where: { $0.isValidSignature(signature, for: signed) })
		else {
			return nil
		}
		return signed
	}

	/// The signed answer to the request that sent `nonce` from this install, or nil.
	static func answer(_ data: Data, nonce: String, installId: String) -> [String: Any]? {
		guard
			let signed = signedData(of: data),
			let json = try? JSONSerialization.jsonObject(with: signed) as? [String: Any],
			json["nonce"] as? String == nonce,
			json["installId"] as? String == installId
		else {
			return nil
		}
		return json
	}
}
