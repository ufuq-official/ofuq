import SwiftUI
import AltSourceKit

struct StoreAppIcon: View {
    let input: IconInput
    let size: CGFloat
    @AppStorage(IconPreference.revision) private var revision = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: IconResult?
    @State private var shown: IconInput?
    @State private var token = UUID()

    init(app: ASRepository.App, source: ASRepository, isGame: Bool? = nil, size: CGFloat = 60) {
        input = IconInput(app, source, game: isGame)
        self.size = size
    }
    init(logo: URL?, size: CGFloat) {
        input = IconInput(logo: logo)
        self.size = size
    }

    private struct Request: Equatable {
        let input: IconInput
        let large: Bool
        let revision: String
    }

    var body: some View {
        let large = size > 96
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.2337, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemFill))
            if shown == input, let current {
                Image(decorative: current.bitmap.image, scale: 1)
                    .resizable().scaledToFit()
                    .transition(.opacity)
                if let page = current.storePage {
                    VStack {
                        Spacer()
                        Link("App Store", destination: page)
                            .font(.caption2).minimumScaleFactor(0.65).lineLimit(1)
                            .padding(3).background(.regularMaterial, in: Capsule())
                    }
                }
            } else {
                Image(systemName: input.game ? "gamecontroller.fill" : (input.logo ? "shippingbox.fill" : "square.stack.3d.up.fill"))
                    .font(.system(size: size * 0.43, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2337, style: .continuous))
        .task(id: Request(input: input, large: large, revision: revision)) {
            let ticket = UUID()
            token = ticket
            if shown != input { current = nil }
            shown = input
            let result = await SmartIconService.shared.image(input, large: large) { preliminary in
                Task { @MainActor in
                    if token == ticket && shown == input { current = preliminary }
                }
            }
            guard !Task.isCancelled, ticket == token else { return }
            token = UUID()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { current = result }
        }
    }
}
