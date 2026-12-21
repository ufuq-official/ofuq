//
//  AboutNyaView.swift
//  Ksign
//
//  Created by Nagata Asami on 23/5/25.
//  Reworked for Ofuq (Abbas Mousawi); the credits to Ksign and Feather are kept as required by GPL-3.0.
//

import SwiftUI
import NimbleViews
import NimbleJSON

// MARK: - View
struct AboutNyaView: View {
	private let _dataService = NBFetchService()

	@State private var shouldShowPatchNotes = false

	private var _patchNotesKey: String { "Ofuq.patchNotesShown.\(Bundle.main.version)" }

	// MARK: Body
	var body: some View {
		NBList(.localized("About")) {
            Section {
                VStack {
                    if let icon = UIImage(named: Bundle.main.iconFileName ?? "") {
                        Image(uiImage: icon)
                            .appIconStyle(size: 72)
                    }

                    Text(Bundle.main.name)
                        .font(.largeTitle)
                        .bold()
                        .foregroundStyle(.accent)

                    HStack(spacing: 4) {
                        Text("Version")
                        Text(Bundle.main.version)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                    Button {
                        _showPatchNotes()
                    } label: {
                        Text("Show patch notes").bg()
                    }
                    .font(.footnote)
                    .padding(.top, 4)
                    .tint(.accent)
                }
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(EmptyView())

			OfuqLibraryCounts()

			NBSection(.localized("Developer")) {
				_link(
					title: Ofuq.developer,
					subtitle: "@wm3h",
					systemImage: "person.crop.circle.fill",
					url: Ofuq.developerInstagram
				)
			}

			NBSection(.localized("Community")) {
				_link(
					title: .localized("Telegram Channel"),
					subtitle: "@ofuq_store",
					systemImage: "paperplane.fill",
					url: Ofuq.telegramChannel
				)
				_link(
					title: .localized("IPA Channel"),
					subtitle: "@ufuq_ipa",
					systemImage: "arrow.down.app.fill",
					url: Ofuq.ipaChannel
				)
				_link(
					title: .localized("Instagram"),
					subtitle: "@_cpj41",
					systemImage: "camera.fill",
					url: Ofuq.instagram
				)
			}

			NBSection(.localized("Based on")) {
				_credit(name: "Nyasami", desc: String.localized("Ksign developer"), github: "nyasami")
				NavigationLink(destination: AboutView()) {
					HStack {
						Text("About the original Feather")
						Spacer()
					}
				}
			} footer: {
				Text(.localized("Ofuq is built on the open-source Ksign and Feather projects and is distributed under the GPL-3.0 license. Thank you to their developers! ❤️"))
			}
		}
		.onAppear {
			// Show the patch notes once per version.
			if !UserDefaults.standard.bool(forKey: _patchNotesKey) {
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
					_showPatchNotes()
					UserDefaults.standard.set(true, forKey: _patchNotesKey)
				}
			}
		}
	}

	private func _showPatchNotes() {
		UIAlertController.showAlertWithOk(
			title: String.localized("What's new in Ofuq %@", arguments: Bundle.main.version),
			message: Bundle.main.preferredLocalizations.first?.hasPrefix("ar") == true
				? "تفعيل بكود الوصل، ونافذة التحديثات عند الفتح، وتنزيل أسرع يستمر في الخلفية مع الجزيرة الديناميكية، و«مصادري» من قائمة الحساب، واستيراد الشهادة بخطوة واحدة، واسترجاع صور التطبيقات المفقودة. وصار تقدر تطلب تطبيق ما لقيته، وتوصلك رسائل الإدارة داخل أفق، وتنقل كودك لجهاز جديد بنفسك، وتشوف الأكثر تنزيلاً هذا الأسبوع، وتقفل أفق بـ Face ID."
				: "Activation with your receipt code, an updates window at launch, faster downloads that continue in the background with the Dynamic Island, My Sources in the account menu, one-step certificate import and recovered app icons. You can also request an app, read messages from Ofuq, move your code to a new iPhone, see this week's most downloaded apps and lock Ofuq with Face ID.",
			isCancel: true,
			thankYou: true
		)
	}
}

// MARK: - Extension: view
extension AboutNyaView {
	@ViewBuilder
	private func _link(
		title: String,
		subtitle: String,
		systemImage: String,
		url: String
	) -> some View {
		Button {
			UIApplication.open(url)
		} label: {
			HStack(spacing: 12) {
				Image(systemName: systemImage)
					.font(.title2)
					.foregroundStyle(.tint)
					.frame(width: 36)

				VStack(alignment: .leading, spacing: 2) {
					Text(verbatim: title)
						.foregroundStyle(.primary)
					Text(verbatim: subtitle)
						.font(.footnote)
						.foregroundStyle(.secondary)
				}

				Spacer()

				Image(systemName: "arrow.up.right")
					.foregroundStyle(.secondary)
			}
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
	}

	@ViewBuilder
	private func _credit(
		name: String?,
		desc: String?,
		github: String
	) -> some View {
		FRIconCellView(
			title: name ?? github,
			subtitle: desc ?? "",
			iconUrl: URL(string: "https://github.com/\(github).png")!,
			trailing: AnyView(
				Image(systemName: "arrow.up.right")
					.foregroundStyle(.secondary)
			)
		)
		.onTapGesture {
			if let url = URL(string: "https://github.com/\(github)") {
				UIApplication.shared.open(url)
			}
		}
	}
}

/// The counts use exactly the same source rows as the store, including
/// any sources this device added. No source names or links are disclosed.
private struct OfuqLibraryCounts: View {
    @ObservedObject private var catalog = StoreCatalog.shared
    @ObservedObject private var sources = SourcesViewModel.shared
    @Environment(\.locale) private var locale

    private var arabic: Bool { locale.language.languageCode?.identifier == "ar" }
    private var loading: Bool {
        !sources.hasCompletedLoad || !sources.isFinished || catalog.compiledSourceCount != sources.sources.count
    }

    var body: some View {
        Section {
            LabeledContent(arabic ? "التطبيقات" : "Apps", value: catalog.nonGames.count.formatted())
            LabeledContent(arabic ? "الألعاب" : "Games", value: catalog.games.count.formatted())
            LabeledContent(arabic ? "المجموع" : "Total", value: catalog.apps.count.formatted())
                .font(.headline)
        } header: {
            Text(arabic ? "مكتبة أُفق على جهازك" : "Ofuq on this device")
        } footer: {
            if loading {
                Text(arabic ? "جارٍ تحديث العدد…" : "Updating counts…")
            } else if !sources.failures.isEmpty {
                Text(arabic ? "تعذّر تحميل بعض المصادر. يشمل العدد العناصر المتاحة فقط." :
                       "Some sources could not load. Only available items are counted.")
            } else {
                Text(arabic ? "يشمل العدد كل النسخ والتطبيقات المتكررة، بما فيها عناصر مصادرك الشخصية." :
                       "All listings count, including repeated apps, different releases and personal sources.")
            }
        }
    }
}
