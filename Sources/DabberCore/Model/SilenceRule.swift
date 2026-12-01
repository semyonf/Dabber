public struct SilenceRule: Sendable, Equatable {
    public static let thresholdDb: Double = -60
    public static let windowSeconds: Double = 10
    /// How long a mic must deliver only exact zeros before Dabber says so. On 2026-12-01 macOS ran Voice Isolation
    /// on the built-in mic for Dabber and passed on zeros for a whole call while the mic itself heard speech.
    public static let zeroSeconds: Double = 15
    private var silentSince: Double?

    public init() {}

    public mutating func update(micDb: Double, computerDb: Double, now: Double) -> Bool {
        guard micDb < Self.thresholdDb, computerDb >= Self.thresholdDb else {
            silentSince = nil
            return false
        }
        let since = silentSince ?? now
        silentSince = since
        return now - since >= Self.windowSeconds
    }
}
