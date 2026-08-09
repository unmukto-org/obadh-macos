/// Index arithmetic for moving through the candidate bar.
enum CandidateSelection {
    /// Wraps at both ends, so stepping back from the first candidate lands on the
    /// last. Returns 0 for an empty list, which is the baseline slot.
    static func moved(from index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let span = ((index + delta) % count + count) % count
        return span
    }
}
