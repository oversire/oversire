import OverSireCore

/// The state of the live feed of a tracker account. The daemon reports it.
public enum LiveFeedState: Hashable, Sendable {
    case off
    case connecting
    case live
    /// The stream dropped. It connects again.
    case retrying(ProviderError)
    case stopped(ProviderError)
}
