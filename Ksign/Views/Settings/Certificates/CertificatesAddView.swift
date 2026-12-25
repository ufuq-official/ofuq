import SwiftUI
import NimbleViews
import UniformTypeIdentifiers
import Security

struct CertificatesAddView: View {
    private typealias Picker = CertificateImportSelection.Picker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var files = CertificateImportSelection()
    @State private var picker: Picker?
    @State private var pending: (Picker, [URL])?
    @State private var advanced = false
    @State private var saving = false
    @State private var message: String?
    @State private var detent: PresentationDetent = .medium
    @FocusState private var editingPassword: Bool

    private var arabic: Bool { locale.language.languageCode?.identifier == "ar" }

    var body: some View {
        NBNavigationView(.localized("New Certificate"), displayMode: .inline) {
            Form {
                Section {
                    Button {
                        picker = .both
                    } label: {
                        Label(arabic ? "استيراد الملفين" : "Import Both Files", systemImage: "doc.on.doc.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    Text(arabic
                         ? "حدّد ملف الشهادة ‎.p12 وملف التعريف ‎.mobileprovision معاً، ثم اضغط «فتح» للحفظ تلقائياً."
                         : "Select one .p12 and one .mobileprovision together, then tap Open to save automatically.")
                }

                if saving {
                    HStack {
                        ProgressView()
                        Text(arabic ? "جارٍ استيراد الشهادة…" : "Importing certificate…")
                    }
                } else if let message {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    fileButton(.certificate, title: arabic ? "استيراد ملف الشهادة" : String.localized("Import Certificate File"),
                               symbol: "key.fill", url: files.certificate)
                    fileButton(.profile, title: arabic ? "استيراد ملف التعريف" : String.localized("Import Provisioning File"),
                               symbol: "doc.text.fill", url: files.profile)
                } header: {
                    Text(arabic ? "أو اختر كل ملف على حدة" : "Or select files separately")
                }

                Section {
                    DisclosureGroup(isExpanded: $advanced) {
                        SecureField(String.localized("Password"), text: $files.password)
                            .focused($editingPassword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField(String.localized("Nickname (Optional)"), text: $files.nickname)
                        Text(arabic
                             ? "كلمة المرور الافتراضية 1. إذا كانت الشهادة بلا كلمة مرور، امسح الحقل."
                             : "The default password is 1. Clear the field for a certificate without a password.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } label: {
                        Label(arabic ? "إعدادات متقدمة" : "Advanced Settings", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .disabled(saving)
            .onChange(of: advanced) { isOpen in
                if isOpen { detent = .large }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String.localized("Cancel")) { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String.localized("Save")) { save() }
                        .disabled(!files.isComplete || saving)
                }
            }
            .sheet(item: $picker, onDismiss: finishPicking) { mode in
                FileImporterRepresentableView(
                    allowedContentTypes: types(for: mode),
                    allowsMultipleSelection: mode == .both
                ) { urls in
                    pending = (mode, urls)
                    picker = nil
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
    }

    private func types(for mode: Picker) -> [UTType] {
        switch mode {
        case .both: return [.p12, .mobileProvision]
        case .certificate: return [.p12]
        case .profile: return [.mobileProvision]
        }
    }

    private func fileButton(_ mode: Picker, title: String, symbol: String, url: URL?) -> some View {
        Button {
            picker = mode
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if let url {
                        Text(verbatim: url.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                if url != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .contentShape(Rectangle())
        }
    }

    // Wait for the Files sheet to close before dismissing the parent or showing errors.
    private func finishPicking() {
        guard let (mode, urls) = pending else { return }
        pending = nil
        switch files.select(urls, for: mode) {
        case .cancelled: return
        case .invalid:
            showError(arabic
                      ? "اختر شهادة ‎.p12 واحدة وملف تعريف ‎.mobileprovision واحداً، أو استخدم الزرّين المنفصلين."
                      : "Select one .p12 and one .mobileprovision, or use the separate buttons.")
        case .selected: message = nil
        case .importPair: save()
        }
    }

    private func showError(_ text: String) {
        message = text
        detent = .large
    }

    private func save() {
        guard !saving, let key = files.certificate, let profile = files.profile else { return }
        editingPassword = false
        message = nil
        guard FileManager.default.isReadableFile(atPath: key.path),
              FileManager.default.isReadableFile(atPath: profile.path) else {
            showError(arabic ? "تعذّر فتح أحد الملفين. اختره مجدداً من تطبيق الملفات."
                             : "A file is no longer readable. Select it again in Files.")
            return
        }
        guard let decoded = CertificateReader(profile).decoded else {
            showError(arabic ? "تعذّرت قراءة ملف التعريف. اختر ملف ‎.mobileprovision صالحاً."
                             : "Unable to read the provisioning profile. Select a valid .mobileprovision file.")
            return
        }
        let password = files.password
        guard FR.checkPasswordForCertificate(for: key, with: password, using: profile) else {
            advanced = true
            showError(arabic
                      ? "تعذّر فتح الشهادة. راجع كلمة المرور في الإعدادات المتقدمة ثم اضغط «حفظ»."
                      : "Could not open the certificate. Check the password in Advanced Settings and tap Save.")
            return
        }
        if let certificates = decoded.DeveloperCertificates, !certificates.isEmpty,
           let leaf = Self.signingCertificate(at: key, password: password), !certificates.contains(leaf) {
            showError(arabic ? "الشهادة لا تطابق ملف التعريف. استبدل أحد الملفين ثم اضغط «حفظ»."
                             : "The certificate does not match the profile. Replace one file and tap Save.")
            return
        }
        saving = true
        FR.handleCertificateFiles(
            p12URL: key, provisionURL: profile, p12Password: password,
            certificateName: files.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        ) { error in
            saving = false
            if error != nil {
                showError(arabic ? "تعذّر حفظ الشهادة. تأكد من مساحة التخزين وافتح قفل الجهاز ثم أعد المحاولة."
                                 : "Could not save the certificate. Check storage and unlock your device before retrying.")
                return
            }
            dismiss()
        }
    }

    // Keep the existing signer as the password validator. Some P12 encodings are
    // supported by the signer but not by the system identity reader.
    private static func signingCertificate(at url: URL, password: String) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        var imported: CFArray?
        guard SecPKCS12Import(data as CFData, options, &imported) == errSecSuccess,
              let records = imported as? [[String: Any]],
              let identity = records.first?[kSecImportItemIdentity as String],
              CFGetTypeID(identity as CFTypeRef) == SecIdentityGetTypeID() else { return nil }
        var leaf: SecCertificate?
        guard SecIdentityCopyCertificate(identity as! SecIdentity, &leaf) == errSecSuccess,
              let leaf else { return nil }
        return SecCertificateCopyData(leaf) as Data
    }
}
