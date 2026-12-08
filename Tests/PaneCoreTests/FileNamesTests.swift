import PaneCore
import Testing

@Suite struct FileNamesTests {
    @Test func acceptsOrdinaryNames() {
        #expect(FileNames.problem("Report 2026.pdf") == nil)
        #expect(FileNames.problem(".hidden") == nil)
        #expect(FileNames.problem("Zürich…") == nil)
    }

    @Test func refusesNamesThatAddressSomethingElse() {
        #expect(FileNames.problem("") != nil)
        #expect(FileNames.problem("a/b") != nil)
        #expect(FileNames.problem("../x") != nil)
        #expect(FileNames.problem(".") != nil)
        #expect(FileNames.problem("..") != nil)
        #expect(FileNames.problem("a\u{0}b") != nil)
        #expect(FileNames.problem(String(repeating: "ä", count: 128)) != nil)
        #expect(FileNames.problem(String(repeating: "a", count: 255)) == nil)
    }

    @Test func clashIgnoresCaseButNotTheItemItself() {
        #expect(FileNames.clashes("readme", with: ["README", "src"]))
        #expect(!FileNames.clashes("docs", with: ["README", "src"]))
        #expect(!FileNames.clashes("Readme", with: ["README", "src"], renaming: "README"))
        #expect(FileNames.clashes("src", with: ["README", "src"], renaming: "README"))
    }
}
