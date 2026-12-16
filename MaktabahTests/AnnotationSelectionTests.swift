//
//  AnnotationSelectionTests.swift
//  MaktabahTests
//

import Foundation
@testable import Maktabah_Debug
import Testing

@Suite("Annotation Selection Tests")
struct AnnotationSelectionTests {
    @Test("Selection keeps parents and drops their selected descendants")
    func parentWinsOverChild() {
        let child = AnnotationNode(title: "Child", kind: .annotation)
        let parent = AnnotationNode(title: "Parent", kind: .tag)
        parent.children = [child]

        let result = AnnotationNode.topLevelNodes([parent, child])

        #expect(result.count == 1)
        #expect(result.first === parent)
    }

    @Test("Selection keeps children when their parent is not selected")
    func childWithoutParent() {
        let child = AnnotationNode(title: "Child", kind: .annotation)
        let parent = AnnotationNode(title: "Parent", kind: .tag)
        parent.children = [child]

        let result = AnnotationNode.topLevelNodes([child])

        #expect(result.count == 1)
        #expect(result.first === child)
    }

    @Test("Selection keeps row order and removes duplicates")
    func orderAndDuplicates() {
        let first = AnnotationNode(title: "First", kind: .annotation)
        let second = AnnotationNode(title: "Second", kind: .annotation)

        let result = AnnotationNode.topLevelNodes([first, second, first])

        #expect(result.count == 2)
        #expect(result[0] === first)
        #expect(result[1] === second)
    }

    @Test("Grandparent wins over grandchild regardless of input order")
    func grandparentWinsOverGrandchild() {
        let grandchild = AnnotationNode(title: "Grandchild", kind: .annotation)
        let parent = AnnotationNode(title: "Parent", kind: .book)
        parent.children = [grandchild]
        let grandparent = AnnotationNode(title: "Grandparent", kind: .dateBucket)
        grandparent.children = [parent]

        for input in [[grandchild, grandparent], [grandparent, grandchild]] {
            let result = AnnotationNode.topLevelNodes(input)

            #expect(result.count == 1)
            #expect(result.first === grandparent)
        }
    }
}
