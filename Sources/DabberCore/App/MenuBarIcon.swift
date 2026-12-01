/// The menu bar icon. Its shape answers one question, whether Dabber is recording, and adds at most one signal to
/// act on; the details are in the menu. Every icon is a template image, so it follows the menu bar's colours, except
/// the two alarms for a call being lost, which are red: a meeting not recorded, and a recording whose microphones
/// give no sound.
public enum MenuBarIcon: Equatable, Sendable {
    case idle, idleProblem, meetingNotRecorded, recording, recordingProblem, markMade, recordingMicLost

    /// Highest first: a mark just made, recording with the mic lost, recording with a problem, recording, a meeting
    /// without a recording, a problem while idle, idle.
    public static func pick(
        markMade: Bool, recording: Bool, problem: Bool, meetingNotRecorded: Bool, micLost: Bool = false
    ) -> MenuBarIcon {
        if recording {
            if markMade { return .markMade }
            if micLost { return .recordingMicLost }
            return problem ? .recordingProblem : .recording
        }
        if meetingNotRecorded { return .meetingNotRecorded }
        return problem ? .idleProblem : .idle
    }

    public var symbol: String {
        switch self {
        case .idle: "waveform"
        case .idleProblem: "waveform.badge.exclamationmark"
        case .meetingNotRecorded: "calendar.badge.exclamationmark"
        case .recording: "record.circle.fill"
        case .recordingProblem: "exclamationmark.circle.fill"
        case .markMade: "bookmark.fill"
        case .recordingMicLost: "mic.slash.fill"
        }
    }

    public var isRed: Bool { self == .meetingNotRecorded || self == .recordingMicLost }

    /// What VoiceOver reads for the icon.
    public var label: String {
        switch self {
        case .idle: "Dabber"
        case .idleProblem: "Dabber: needs attention"
        case .meetingNotRecorded: "Dabber: a meeting is on and not recorded"
        case .recording: "Dabber: recording"
        case .recordingProblem: "Dabber: recording, needs attention"
        case .markMade: "Dabber: mark made"
        case .recordingMicLost: "Dabber: recording, the microphone gives no sound"
        }
    }
}
