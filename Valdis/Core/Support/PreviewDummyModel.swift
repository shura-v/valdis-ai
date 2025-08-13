//
//  PreviewDummyModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftData
import Foundation

#if DEBUG
    @Model
    final class _PreviewDummyModel {
        var _id: UUID = UUID()
        init() {}
    }
#endif
