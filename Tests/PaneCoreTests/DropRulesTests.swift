import DualisKit
import PaneCore
import Testing

@Suite struct DropRulesTests {
    func p(_ path: String, _ volume: String = VFSPath.localVolume) -> VFSPath { VFSPath(volume: volume, path: path) }

    @Test func ordinaryDropIsAllowed() {
        #expect(DropRules.refusal(sources: [p("/a/x.txt"), p("/a/dir")], destination: p("/b")) == nil)
        #expect(DropRules.refusal(sources: [p("/a/x.txt")], destination: p("/a/dir")) == nil)
        // Same path on another volume is a different place.
        #expect(DropRules.refusal(sources: [p("/a")], destination: p("/a/b", "nas")) == nil)
        #expect(DropRules.refusal(sources: [p("/a")], destination: p("/a", "nas")) == nil)
    }

    @Test func refusals() {
        #expect(DropRules.refusal(sources: [], destination: p("/b")) == .nothing)
        #expect(DropRules.refusal(sources: [p("/a")], destination: p("/a")) == .ontoItself)
        #expect(DropRules.refusal(sources: [p("/x"), p("/a")], destination: p("/a/b/c")) == .intoItself)
        #expect(DropRules.refusal(sources: [p("/a/x"), p("/a/y")], destination: p("/a")) == .alreadyThere)
        // One item from elsewhere makes the drop meaningful.
        #expect(DropRules.refusal(sources: [p("/a/x"), p("/c/y")], destination: p("/a")) == nil)
    }

    @Test func prefixIsNotContainment() {
        #expect(!DropRules.isInside(p("/abc"), p("/ab")))
        #expect(DropRules.isInside(p("/ab/c"), p("/ab")))
        #expect(DropRules.isInside(p("/ab"), p("/")))
        #expect(!DropRules.isInside(p("/"), p("/")))
        #expect(DropRules.refusal(sources: [p("/ab")], destination: p("/abc")) == nil)
    }

    @Test func copyIsTheDefault() {
        #expect(!DropRules.isMove(command: false, moveAllowed: true))
        #expect(DropRules.isMove(command: true, moveAllowed: true))
        #expect(!DropRules.isMove(command: true, moveAllowed: false))
    }
}
