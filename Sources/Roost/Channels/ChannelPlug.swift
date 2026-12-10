import Nexus

// MARK: - AssignKey

/// Typed assign key for injecting the `ChannelRegistry` into the connection pipeline.
public enum ChannelRegistryKey: AssignKey {
    public typealias Value = ChannelRegistry
}

// MARK: - Connection extension

extension Connection {
    /// The `ChannelRegistry` injected by Roost's bootstrap.
    /// Available in route handlers when `channels` is configured on the app.
    public var channels: ChannelRegistry {
        guard let registry = self[ChannelRegistryKey.self] else {
            fatalError("No ChannelRegistry configured. Set `channels` in your RoostApp.")
        }
        return registry
    }
}
