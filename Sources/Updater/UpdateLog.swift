import os

/// What the updater did and why, for diagnosing an update on a Mac we cannot see:
/// `log stream --predicate 'subsystem == "org.unmukto.obadh"'`. Versions, outcomes
/// and reasons only; there is nothing else here to log.
let updateLog = Logger(subsystem: "org.unmukto.obadh", category: "updater")
