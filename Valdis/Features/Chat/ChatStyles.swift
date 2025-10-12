//
//  ChatStyles.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//
import Foundation

struct ChatStyles {
    static let conversationMaxWidth: CGFloat = 952.0
    static let composerMaxWidth: CGFloat = 960.0

    static let conversationPaddingHorizontal: CGFloat = 24

    static let composerContainerPaddingHorizontal: CGFloat = 16
    #if os(iOS)
        static let composerContainerPaddingBottom: CGFloat = 0
    #else
        static let composerContainerPaddingBottom: CGFloat = 16
    #endif

    #if os(iOS)
        static let composerPaddingTop: CGFloat = 6
    #else
        static let composerPaddingTop: CGFloat = 12
    #endif
    static let composerPaddingBottom: CGFloat = 12
    static let composerPaddingHorizontal: CGFloat = 12
    
    static let messageRowPaddingVertical: CGFloat = 12
    static let messageRowPaddingHorizontal: CGFloat = 16
}
