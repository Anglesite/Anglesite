import AnglesiteCore

/// Records the commits a model asks for (#2679).
actor CommitSpy {
    private(set) var commits: [[String]] = []
    nonisolated var commit: SettingsCommitter.Commit {
        { _, paths, _ in
            await self.record(paths)
            return "deadbeef"
        }
    }
    private func record(_ paths: [String]) { commits.append(paths) }
}
