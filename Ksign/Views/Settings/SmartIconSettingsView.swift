import SwiftUI

struct SmartIconSettingsView: View {
    @AppStorage(IconPreference.recovery) private var recover = true
    @AppStorage(IconPreference.improve) private var improve = true
    @AppStorage(IconPreference.official) private var official = true
    @AppStorage(IconPreference.hd) private var hd = true
    @AppStorage(IconPreference.wifi) private var wifi = false
    @AppStorage(IconPreference.revision) private var revision = ""
    @State private var report = IconDiagnostics()
    @State private var busy = false
    @State private var message: String?

    static func label(_ ar: String, _ en: String) -> String {
        (Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en").hasPrefix("ar") ? ar : en
    }
    static var title: String { label("تحسين الصور", "Smart Icons") }

    var body: some View {
        Form {
            Section {
                Toggle(Self.label("استرجاع الصور المفقودة", "Recover missing icons"), isOn: $recover)
                Toggle(Self.label("تحسين جودة الأيقونات", "Improve icon quality"), isOn: $improve)
                Toggle(Self.label("استخدام المصادر الرسمية المسموح بها", "Use approved official sources"), isOn: $official)
                Toggle(Self.label("صور عالية الدقة", "High resolution artwork"), isOn: $hd)
                Toggle(Self.label("التحسين عبر Wi-Fi فقط", "Enhance only on Wi-Fi"), isOn: $wifi)
            } footer: {
                Text(Self.label("يستمر عرض صور المصدر الأصلية على بيانات الهاتف. تُفحص الصور عند ظهورها في القائمة.",
                                "Original source icons still load on mobile data. Images are checked as you browse."))
            }
            Section {
                LabeledContent(Self.label("المساحة المستخدمة", "Storage used"),
                               value: ByteCountFormatter.string(fromByteCount: Int64(report.disk), countStyle: .file))
                Button(Self.label("إعادة فحص الصور المفقودة", "Retry missing icons")) { reset(true) }
                Button(Self.label("مسح ذاكرة الصور المؤقتة", "Clear icon cache"), role: .destructive) { reset(false) }
            } footer: {
                if let message { Text(message) }
            }
            .disabled(busy)
            #if DEBUG
            Section("Icon diagnostics") {
                LabeledContent("Checked", value: String(report.checked))
                LabeledContent("Usable", value: "\(report.percent)%")
                ForEach([IconState.valid, .recovered, .low, .missing], id: \.self) { state in
                    LabeledContent(state.rawValue, value: String(report.states[state, default: 0]))
                }
                ForEach(IconProvider.allCases, id: \.self) { source in
                    LabeledContent(source.rawValue, value: String(report.providers[source, default: 0]))
                }
                LabeledContent("HTTP", value: String(report.requests))
                LabeledContent("Cache hits", value: String(report.hits))
                ForEach(report.errors.keys.sorted(), id: \.self) { key in
                    LabeledContent(key, value: String(report.errors[key, default: 0]))
                }
                LabeledContent("Review", value: String(report.review.count))
                ForEach(Array(report.review.enumerated()), id: \.offset) { entry in Text(entry.element) }
                Button("Refresh") { Task { report = await SmartIconService.shared.diagnostics() } }
            }
            #endif
        }
        .navigationTitle(Self.title)
        .task { report = await SmartIconService.shared.diagnostics() }
        .onChange(of: [recover, improve, official, hd, wifi]) { _ in revision = UUID().uuidString }
    }

    private func reset(_ missingOnly: Bool) {
        busy = true
        Task {
            await SmartIconService.shared.clear(missingOnly: missingOnly)
            revision = UUID().uuidString
            report = await SmartIconService.shared.diagnostics()
            message = missingOnly ? Self.label("ستُفحص الصور المفقودة عند ظهورها.", "Missing icons will retry as they appear.")
                                  : Self.label("تم مسح ذاكرة الصور.", "Icon cache cleared.")
            busy = false
        }
    }
}
