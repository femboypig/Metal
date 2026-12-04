package struct DetailTargets: Codable, Equatable {
    package static let storageKey = "Metal_IndexingLibraryDetailTargets"
    package let enriched: Set<String>
    package let full: Set<String>

    package init(enriched: Set<String>, full: Set<String>) {
        self.enriched = enriched
        self.full = full
    }
}
