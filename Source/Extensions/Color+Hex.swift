//
//  Color+Hex.swift
//  Maktabah
//

import SwiftUI

extension Color {
    init?(hex: String) {
        guard let color = PlatformColor(hex: hex) else {
            return nil
        }

        self.init(color)
    }

    static func effectiveAnnotationColor(
        hex: String,
        isUnderline: Bool = false
    ) -> Color {
        .init(PlatformColor.effectiveAnnotationColor(
            hex: hex, isUnderline: isUnderline
        ))
    }
}
