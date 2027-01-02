//
//  IbarotTextOptions.swift
//  Maktabah
//

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct IbarotTextOptions {
    var content: BookContent?
    #if canImport(AppKit)
    var color: NSColor?
    #elseif canImport(UIKit)
    var color: UIColor?
    #endif
    var isMultiLanguage: Bool?
    var isImported: Bool?
    var keepScrollPosition: Bool?
    #if os(macOS)
    var targetScrollOrigin: CGPoint?
    #endif
}
