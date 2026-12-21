import Testing
@testable import AnglesiteCore

@Suite struct GeneratedDesignDocumentTests {
    @Test func isOwnedTrueOnlyWhenMarkerIsTheFirstLine() {
        #expect(GeneratedDesignDocument.isOwned(GeneratedDesignDocument.marker + "\n\n# Design\n"))
        #expect(!GeneratedDesignDocument.isOwned("# Design\n\n" + GeneratedDesignDocument.marker))
        #expect(!GeneratedDesignDocument.isOwned("# Hand-authored"))
        #expect(!GeneratedDesignDocument.isOwned(""))
        #expect(!GeneratedDesignDocument.isOwned(nil))
    }

    @Test func isOwnedAcceptsTheMarkerAsTheFrontMattersFirstLine() {
        let owned = "---\n\(GeneratedDesignDocument.frontMatterMarker)\nversion: alpha\n---\n"
        #expect(GeneratedDesignDocument.isOwned(owned))
        #expect(!GeneratedDesignDocument.isOwned("---\nversion: alpha\n\(GeneratedDesignDocument.frontMatterMarker)\n---\n"))
        #expect(!GeneratedDesignDocument.isOwned(GeneratedDesignDocument.frontMatterMarker))
    }
}
