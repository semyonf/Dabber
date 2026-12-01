import Testing
@testable import DabberCore

private func pick(mark: Bool = false, recording: Bool = false, problem: Bool = false, meeting: Bool = false) -> MenuBarIcon {
    MenuBarIcon.pick(markMade: mark, recording: recording, problem: problem, meetingNotRecorded: meeting)
}

@Test func whileRecordingTheIconSaysRecordingAndAMarkOutranksAProblem() {
    #expect(pick(recording: true) == .recording)
    #expect(pick(recording: true, problem: true) == .recordingProblem)
    #expect(pick(mark: true, recording: true, problem: true) == .markMade)
    #expect(pick(recording: true, problem: true, meeting: true) == .recordingProblem)
}

@Test func whileIdleAMeetingOutranksAProblemAndAStrayMarkIsIgnored() {
    #expect(pick() == .idle)
    #expect(pick(problem: true) == .idleProblem)
    #expect(pick(problem: true, meeting: true) == .meetingNotRecorded)
    #expect(pick(mark: true) == .idle)
}

@Test func onlyTheAlarmsForALostCallAreRed() {
    let all: [MenuBarIcon] = [
        .idle, .idleProblem, .meetingNotRecorded, .recording, .recordingProblem, .markMade, .recordingMicLost,
    ]
    #expect(all.filter(\.isRed) == [.meetingNotRecorded, .recordingMicLost])
    #expect(Set(all.map(\.symbol)).count == all.count)
}

@Test func aLostMicOutranksAProblemButNotAMarkAndNeedsARecording() {
    let lost = { (mark: Bool, recording: Bool) in
        MenuBarIcon.pick(markMade: mark, recording: recording, problem: true, meetingNotRecorded: false, micLost: true)
    }
    #expect(lost(false, true) == .recordingMicLost)
    #expect(lost(true, true) == .markMade)
    #expect(lost(false, false) == .idleProblem)
}
