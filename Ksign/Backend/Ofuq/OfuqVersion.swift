//
//  OfuqVersion.swift
//  Ofuq
//
//  Compares app versions the way people read them: "1.10" is newer than "1.9", "2.0" equals "2",
//  "1.2.3 (45)" and "v1.2.3" are 1.2.3. Used to tell whether the store has a newer version of an app
//  Ofuq installed (see OfuqUpdates).
//

import Foundation

enum OfuqVersion {
	/// The numbers of a version: "v1.10.2-beta (45)" → [1, 10, 2]. The text after the first space or
	/// bracket (a build number written next to the version) is not part of the version.
	static func numbers(_ version: String) -> [Int] {
		var text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		if let cut = text.firstIndex(where: { $0 == " " || $0 == "(" || $0 == "[" }) {
			text = String(text[..<cut])
		}
		if text.hasPrefix("v") {
			text.removeFirst()
		}
		var result: [Int] = []
		for part in text.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" || $0 == "," }) {
			// "2b" → 2: the letters after the number are ignored.
			let digits = part.prefix(while: { $0.isASCII && $0.isNumber })
			guard !digits.isEmpty, let number = Int(digits.prefix(9)) else { break }
			result.append(number)
		}
		// "2.0.0" and "2" are the same version.
		while let last = result.last, last == 0, result.count > 1 {
			result.removeLast()
		}
		return result
	}

	/// `.orderedDescending` when `lhs` is newer than `rhs`. Nil when one of them has no numbers at all.
	/// Equal versions are told apart by their build numbers when both have one.
	static func compare(_ lhs: String, build lhsBuild: String? = nil, to rhs: String, toBuild rhsBuild: String? = nil) -> ComparisonResult? {
		let left = numbers(lhs)
		let right = numbers(rhs)
		guard !left.isEmpty, !right.isEmpty else { return nil }
		for index in 0..<max(left.count, right.count) {
			let l = index < left.count ? left[index] : 0
			let r = index < right.count ? right[index] : 0
			if l != r {
				return l < r ? .orderedAscending : .orderedDescending
			}
		}
		if
			let lhsBuild, let rhsBuild,
			case let lb = numbers(lhsBuild), case let rb = numbers(rhsBuild),
			!lb.isEmpty, !rb.isEmpty, lb != rb
		{
			return compare(lhsBuild, to: rhsBuild)
		}
		return .orderedSame
	}

	/// Whether `candidate` (from the store) is newer than `installed`.
	/// Versions without numbers ("latest", "beta") count as newer only when they differ.
	static func isNewer(_ candidate: String, build candidateBuild: String? = nil, than installed: String, installedBuild: String? = nil) -> Bool {
		if let result = compare(candidate, build: candidateBuild, to: installed, toBuild: installedBuild) {
			return result == .orderedDescending
		}
		let a = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
		let b = installed.trimmingCharacters(in: .whitespacesAndNewlines)
		return !a.isEmpty && !b.isEmpty && a.caseInsensitiveCompare(b) != .orderedSame
	}
}
