import Testing
@testable import DabberCore

@Test func anotherDabberIsTheOneToHandOverTo() {
    #expect(SingleInstance.other(than: 200, among: [200, 100]) == 100)
    #expect(SingleInstance.other(than: 200, among: [100, 200]) == 100)
}

@Test func aloneThereIsNoOneToHandOverTo() {
    #expect(SingleInstance.other(than: 200, among: [200]) == nil)
    #expect(SingleInstance.other(than: 200, among: []) == nil)
}
