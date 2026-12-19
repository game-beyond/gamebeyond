/// What a sidebar row says about its game or launcher. Exactly one at a
/// time, so every row is drawn the same way whatever is going on.
public enum SidebarStatus: Equatable, Sendable {
    /// Something is being done to it; `progress` is 0...1 when known.
    case working(String, progress: Double?)
    case running
    case needsAttention
    case offline(disk: String?)
    case idle

    /// Work in hand outranks everything, then what can be read of it.
    public static func resolve(name: String, state: GameClient.State, installing: Bool,
                               running: Bool, busyLabel: String?, progress: Double?,
                               disk: String?) -> SidebarStatus {
        if let busyLabel {
            return .working(short(busyLabel, name: name), progress: progress)
        }
        if installing { return .working("Installing…", progress: progress) }
        if state == .offline { return .offline(disk: disk) }
        if running { return .running }
        if state == .incomplete { return .needsAttention }
        return .idle
    }

    /// "Stopping Steam" under the name Steam is just "Stopping…".
    static func short(_ label: String, name: String) -> String {
        var text = label
        if !name.isEmpty, let range = text.range(of: " " + name) {
            text.removeSubrange(range)
        }
        return text + "…"
    }

    public var text: String? {
        switch self {
        case .working(let label, _): label
        case .running: "Running"
        case .needsAttention: "Needs attention"
        case .offline(let disk): (disk ?? "Disk") + " not connected"
        case .idle: nil
        }
    }
}
