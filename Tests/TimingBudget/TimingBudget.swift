/// Notes a figure measured against its budget, both in milliseconds: prints it for
/// `scripts/test-timing.py`, and returns the words for the `#expect` that checks it.
///
/// A failed expectation that carries these words is a missed budget, which ci.yml reports
/// without failing the run and `perf.yml` enforces (D754). One without them is an ordinary
/// failure and fails the run, in a timing test too.
public func timed(_ what: String, _ value: Double, under limit: Double, test: String = #function) -> String {
    print("TIMING-BUDGET \(test) | \(what) | \(value) | \(limit)")
    return "budget: \(what) | \(value) | \(limit)"
}
