import Foundation
import Security

enum CertificatePasswords {
	private static let service = (Bundle.main.bundleIdentifier ?? "Ofuq") + ".certificate-password"

	private static func query(_ id: String? = nil) -> [String: Any] {
		var query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service
		]
		if let id { query[kSecAttrAccount as String] = id }
		return query
	}

	private static func check(_ status: OSStatus) throws {
		guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
	}

	static func store(_ password: String, for id: String) throws {
		let attributes: [String: Any] = [
			kSecValueData as String: Data(password.utf8),
			kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		]
		let key = query(id)
		let status = SecItemAdd(key.merging(attributes) { _, new in new } as CFDictionary, nil)
		if status == errSecDuplicateItem {
			try check(SecItemUpdate(key as CFDictionary, attributes as CFDictionary))
		} else {
			try check(status)
		}
	}

	static func read(_ id: String) throws -> String? {
		var key = query(id)
		key[kSecReturnData as String] = true
		var result: CFTypeRef?
		let status = SecItemCopyMatching(key as CFDictionary, &result)
		if status == errSecItemNotFound { return nil }
		try check(status)
		guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
			throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
		}
		return password
	}

	static func remove(_ id: String? = nil) throws {
		let status = SecItemDelete(query(id) as CFDictionary)
		if status != errSecItemNotFound { try check(status) }
	}
}
