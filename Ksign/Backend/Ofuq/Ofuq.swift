//
//  Ofuq.swift
//  Ofuq
//
//  Ofuq identity: developer and community links in one place.
//  Ofuq is based on Ksign (Nagata Asami) and Feather (khcrysalis), licensed under GPL-3.0.
//

import Foundation

enum Ofuq {
	static let developer = "Abbas Mousawi"

	static let telegramChannel = "https://t.me/ofuq_store"
	static let ipaChannel = "https://t.me/ufuq_ipa"
	/// Ofuq's official Instagram.
	static let instagram = "https://www.instagram.com/_cpj41"
	/// The developer's personal Instagram.
	static let developerInstagram = "https://www.instagram.com/wm3h"

	/// Ofuq 2: the store's content comes from ofuq-store.com, and only with the session the app gets when
	/// a valid activation code is entered (see OfuqLicense.swift). The server reads the lists from this
	/// repository (`sources/`, `banners/`, `cards/`) and points the Ofuq catalog's downloads at itself.
	/// Without a session these are empty and nothing is loaded.
	static var remoteSourcesIndex: String { OfuqLicense.feedURL("sources") }
	/// The pictures at the top of the Today tab (`banners/` folder, see banners/README.md).
	static var bannersIndex: String { OfuqLicense.feedURL("banners") }
	/// The large pictures between the apps of the Today tab (`cards/` folder, see cards/README.md).
	static var cardsIndex: String { OfuqLicense.feedURL("cards") }

	/// The site that checks activation codes and serves the store.
	static let api = "https://ofuq-store.com/api/app"
}
