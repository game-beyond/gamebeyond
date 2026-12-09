import GameBeyondCore
import SwiftUI

/// A quiet suggestion after a slow session: one sentence, one action.
struct GraphicsNoticeView: View {
    let notice: GraphicsNotice
    @ObservedObject var model: GameBeyondModel

    /// Whether the change waits for the environment to stop. A launcher game's
    /// mostly applies on its next Play.
    private var waits: Bool {
        guard model.isRunning(notice.environment) else { return false }
        guard !notice.appID.isEmpty,
              let options = model.graphicsByEnvironment[notice.environment] else { return true }
        return !options.liveChoices(forGame: notice.appID)
            .contains(options.choiceToSet(notice.suggested, forGame: notice.appID))
    }

    private var message: String {
        switch notice.advice {
        case let .tryOther(id, fps, knownFPS):
            let start = "\(notice.name) ran at \(Self.rate(fps)) and the graphics card was the limit."
            guard let knownFPS else {
                return start + " \(GraphicsChoice.name(id)) may run it better."
            }
            return start + " It ran at \(Self.rate(knownFPS)) with \(GraphicsChoice.name(id))."
        case let .goBack(id, fps, previousFPS):
            return "\(GraphicsChoice.name(notice.used)) ran at \(Self.rate(fps)), slower than "
                + "\(GraphicsChoice.name(id)) (\(Self.rate(previousFPS)))."
        case .stoppedEarly:
            return "\(notice.name) stopped early with \(GraphicsChoice.name(notice.used)). "
                + "If it did not start, go back."
        }
    }

    private var action: String {
        switch notice.advice {
        case .tryOther(let id, _, _): "Try " + GraphicsChoice.name(id)
        case .goBack, .stoppedEarly: "Go back"
        }
    }

    private static func rate(_ fps: Double) -> String { "\(Int(fps.rounded())) fps" }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "speedometer")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if waits {
                    Text("Stop \(model.selectedName) to change it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Not now") { model.graphicsNotice = nil }
                .buttonStyle(.glass)
            Button(action) { model.acceptGraphicsNotice() }
                .buttonStyle(.glassProminent)
                .disabled(waits || model.isBusy(notice.environment))
        }
        .controlSize(.regular)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}
