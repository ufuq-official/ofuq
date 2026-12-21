//
//  OfuqVersionGate.swift
//  Ofuq
//
//  The lowest Ofuq release that may open (from Ofuq 1.8). ofuq-store.com serves the policy, signed (see
//  OfuqSignature); the admin raises it from the receipts page once a new release is with the subscribers.
//  Below it, the app only shows the update screen. Saved: a lost connection keeps the last requirement.
//

import SwiftUI

private final class UpdateRequestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum OfuqPolicyRequest {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        return URLSession(configuration: config, delegate: UpdateRequestDelegate(), delegateQueue: nil)
    }()

    static func fetch() async throws -> Data? {
        let request = URLRequest(url: OfuqUpdatePolicy.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        let (stream, response) = try await session.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == OfuqUpdatePolicy.endpoint,
              http.expectedContentLength <= Int64(OfuqUpdatePolicy.maxBytes) else { return nil }
        var data = Data()
        for try await byte in stream {
            guard data.count < OfuqUpdatePolicy.maxBytes else { return nil }
            data.append(byte)
        }
        // Only the copy the site signed (see OfuqSignature): a proxy can't lower the minimum to keep an old
        // copy going, and an older signed policy has a lower revision, which `effective` ignores.
        return OfuqSignature.signedData(of: data)
    }
}

@MainActor
final class OfuqVersionGate: ObservableObject {
    // Not the key of Ofuq 1.8 / 1.9: a revision they saved must not hide the policies of this release.
    private static let key = "ofuq.v2.minimumPolicy"
    private var policy: OfuqUpdatePolicy?
    private let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    @Published private(set) var required: String?
    @Published private(set) var checked = false
    @Published private(set) var checking = false
    @Published private(set) var unavailable = false

    init() {
        policy = OfuqUpdatePolicy.parse(UserDefaults.standard.data(forKey: Self.key))
        if let policy, policy.blocks(installed: installed) {
            required = policy.minimumVersion
        }
        // With a requirement already saved the app opens at once; the check goes on behind it. Only the
        // first launch waits for the site (a few seconds at most).
        checked = policy != nil
    }

    func refresh() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let data = try? await OfuqPolicyRequest.fetch()
        let effective = OfuqUpdatePolicy.effective(saved: policy, received: data)
        if let data, let effective, effective != policy {
            UserDefaults.standard.set(data, forKey: Self.key)
            policy = effective
        }
        unavailable = OfuqUpdatePolicy.parse(data) == nil
        required = effective?.blocks(installed: installed) == true ? effective?.minimumVersion : nil
        checked = true
    }

    func monitor() async {
        // Let a single initial request finish even if iOS briefly deactivates the scene.
        // Returning from Telegram also triggers a fresh check.
        while !Task.isCancelled {
            await Task { await self.refresh() }.value
            do { try await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000) } catch { return }
        }
    }
}

struct OfuqUpdateRequiredView: View {
    let version: String
    @ObservedObject var gate: OfuqVersionGate
    @Environment(\.openURL) private var openURL
    @State private var copied = false
    @State private var failedToOpen = false
    private var arabic: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("ar") != false }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image("LaunchLogo")
                    .resizable().scaledToFit().frame(width: 106, height: 106)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .accessibilityHidden(true)
                VStack(spacing: 12) {
                    Text(arabic ? "يتوفر تحديث جديد لأُفق" : "Update Ofuq to continue")
                        .font(.title.bold())
                    Text(arabic
                         ? "للمتابعة، حدّث أُفق إلى الإصدار \(version) أو أحدث. افتح قناة أُفق على تليجرام للحصول على التحديث."
                         : "Ofuq \(version) or later is required. Open the official Telegram channel to get the update.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                Button {
                    guard let url = URL(string: Ofuq.telegramChannel) else { return }
                    openURL(url) { opened in failedToOpen = !opened }
                } label: {
                    Label(arabic ? "فتح قناة أُفق" : "Open Ofuq on Telegram", systemImage: "paperplane.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    UIPasteboard.general.string = Ofuq.telegramChannel
                    copied = true
                } label: {
                    Label(copied ? (arabic ? "تم نسخ الرابط" : "Link copied") : Ofuq.telegramChannel,
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline)
                }
                if failedToOpen {
                    Text(arabic ? "انسخ الرابط وافتحه في المتصفح." : "Copy the link and open it in your browser.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Divider()
                Button {
                    Task { await gate.refresh() }
                } label: {
                    if gate.checking {
                        ProgressView()
                    } else {
                        Label(arabic ? "إعادة التحقق" : "Check again", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(gate.checking)
                if gate.unavailable {
                    Text(arabic ? "تعذّر الاتصال. يظهر آخر تحديث مطلوب." : "Offline. Showing the last known requirement.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 26)
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }
}
