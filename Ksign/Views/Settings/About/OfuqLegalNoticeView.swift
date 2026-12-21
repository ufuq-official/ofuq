//
//  OfuqLegalNoticeView.swift
//  Ofuq
//
//  The legal notices GPL-3.0 asks an app with an interface to show (section 5d): the copyright of the
//  projects Ofuq is built on, that it comes with no warranty, that it may be shared under the same license,
//  and where to read the license. Opened from the last row of Settings > About.
//

import SwiftUI

struct OfuqLegalNoticeView: View {
	@Environment(\.locale) private var _locale

	private var _arabic: Bool { _locale.language.languageCode?.identifier == "ar" }

	var body: some View {
		List {
			Section {
				Text(verbatim: _arabic
					? "أفق مبني على مشروعين مفتوحين المصدر:"
					: "Ofuq is built on two open-source projects:")
				LabeledContent("Ksign", value: "© Nagata Asami")
				LabeledContent("Feather", value: "© 2024 Samara M (khcrysalis)")
			}
			Section {
				Text(verbatim: _arabic
					? "يتوزّع أفق تحت رخصة GNU العمومية العامة، الإصدار 3 (GPL-3.0). تقدر تعيد توزيعه أو تعدّل عليه بشروط هذه الرخصة. يجي البرنامج بدون أي ضمان، بالحدود اللي يسمح بيها القانون."
					: "Ofuq is distributed under the GNU General Public License, version 3 (GPL-3.0). You may redistribute and modify it under the terms of that license. It comes with no warranty, to the extent permitted by law.")
					.font(.footnote)
				Link(destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!) {
					Text(verbatim: _arabic ? "قراءة نص الرخصة" : "Read the License")
				}
			}
		}
		.navigationTitle(String.localized("Licenses"))
		.navigationBarTitleDisplayMode(.inline)
	}
}
