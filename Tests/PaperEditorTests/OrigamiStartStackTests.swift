import Foundation
import Testing
import PaperModel
@testable import PaperEditor

/// Origami opens with every Screen whose Start State is on presented, in layer order.
@Suite struct OrigamiStartStackTests {
    @Test func everyStartScreenIsStackedInLayerOrderOverTheFirst() {
        let later = Layer.newPage(name: "Later")
        let base = Layer.newPage(name: "Base")
        let top = Layer.newPage(name: "Top")
        let shared = Layer(name: "Tab Bar", kind: .view)
        var children = [later, base, top, shared]
        OrigamiGraph.stackStartScreens(&children, starting: [base.id, top.id])
        #expect(children.map(\.id) == [base.id, later.id, top.id, shared.id])
        #expect(children.map(\.startsPresented) == [nil, nil, true, nil])
    }

    @Test func oneOrNoStartScreenMarksNothing() {
        let first = Layer.newPage(name: "First")
        let second = Layer.newPage(name: "Second")
        var children = [first, second]
        OrigamiGraph.stackStartScreens(&children, starting: [second.id])
        #expect(children.map(\.id) == [second.id, first.id])
        #expect(children.allSatisfy { $0.startsPresented == nil })

        var untouched = [first, second]
        OrigamiGraph.stackStartScreens(&untouched, starting: [])
        #expect(untouched.map(\.id) == [first.id, second.id])
        #expect(untouched.allSatisfy { $0.startsPresented == nil })
    }
}
