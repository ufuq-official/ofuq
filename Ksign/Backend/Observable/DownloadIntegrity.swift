//
//  DownloadIntegrity.swift
//  Ofuq
//
//  Every downloaded app is checked before it is opened:
//  - it must be a complete ZIP (an IPA is one): an error page from the server, or a file cut short by a
//    dropped connection, is refused with a clear message instead of failing later while extracting;
//  - when the store gives the file's SHA-256, the file must match it exactly, so a file changed on the way
//    or on the server is never signed and installed.
//

import Foundation
import CryptoKit

enum DownloadIntegrity {
	enum Problem: LocalizedError {
		case notAnApp
		case damaged
		case checksumMismatch

		var errorDescription: String? {
			switch self {
			case .notAnApp:
				return .localized("The server sent something that is not an app (IPA). The download link may be broken.")
			case .damaged:
				return .localized("The downloaded file is incomplete or damaged. Try the download again.")
			case .checksumMismatch:
				return .localized("The downloaded file is not the one the store lists (its SHA-256 does not match). It was deleted for your safety.")
			}
		}
	}

	/// Throws a `Problem` when `file` is not a complete IPA, or not the file the store lists.
	/// Reads the whole file when there is a SHA-256 to compare: call it off the main thread.
	static func verify(_ file: URL, expectedSHA256: String?) throws {
		let handle = try FileHandle(forReadingFrom: file)
		defer { try? handle.close() }

		let size = try handle.seekToEnd()
		// The smallest ZIP is its 22-byte end record.
		guard size >= 22 else { throw Problem.damaged }

		try handle.seek(toOffset: 0)
		let head = try handle.read(upToCount: 4) ?? Data()

		// The end record is in the last 64 KB (its comment is at most 65535 bytes).
		let tailLength = min(size, 65_557)
		try handle.seek(toOffset: size - tailLength)
		let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
		let endRecord = Data([0x50, 0x4B, 0x05, 0x06])
		let hasEnd = tail.range(of: endRecord, options: .backwards) != nil
		let startsLikeZip = head.starts(with: [0x50, 0x4B])

		if !startsLikeZip && !hasEnd {
			throw Problem.notAnApp
		}
		if !hasEnd {
			throw Problem.damaged
		}

		guard let expected = expectedSHA256?.lowercased(), expected.count == 64 else { return }
		try handle.seek(toOffset: 0)
		var hasher = SHA256()
		while true {
			let chunk: Data? = try autoreleasepool {
				try handle.read(upToCount: 4 * 1024 * 1024)
			}
			guard let chunk, !chunk.isEmpty else { break }
			hasher.update(data: chunk)
		}
		let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
		guard digest == expected else { throw Problem.checksumMismatch }
	}
}
