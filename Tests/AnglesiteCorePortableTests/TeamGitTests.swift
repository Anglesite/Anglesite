import Testing

/// The tests that start the `git` program for a site with a team. They run one after the other, also
/// between the suites: a test that waits for a program holds one of the few threads that all tests
/// share, and on a small machine some of them at a time stop every other test for minutes.
@Suite(.serialized)
enum TeamGitTests {}
