public struct ProviderRegistry: Sendable {
    private let providers: [String: any ChatProvider]

    public init(_ providers: [any ChatProvider]) throws {
        var indexed: [String: any ChatProvider] = [:]
        for provider in providers {
            guard indexed.updateValue(provider, forKey: provider.id) == nil else {
                throw BackupError.duplicateProvider
            }
        }
        self.providers = indexed
    }

    public func provider(id: String) -> (any ChatProvider)? { providers[id] }
}
