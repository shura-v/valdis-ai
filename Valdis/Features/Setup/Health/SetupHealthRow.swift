//
//  SetupHealthRow.swift
//  Valdis
//
//  Created by You on 2025-09-24.
//

import SwiftUI

public struct SetupHealthRow: View {
    public let item: SetupHealthItem

    public init(item: SetupHealthItem) {
        self.item = item
    }

    public var body: some View {
        let (statusIcon, statusTint) = statusGlyph(for: item.status)
        HStack(spacing: 12) {
            statusIcon
                .foregroundStyle(statusTint)
                .frame(width: 24, height: 24)

            if let stepSymbol = item.symbolSystemName {
                Label(item.title, systemImage: stepSymbol)
                    .labelStyle(.titleAndIcon)
            } else {
                Text(item.title)
            }

            Spacer()
        }
        .font(.title3)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title) \(accessibilityStatusText(for: item.status))")
        .animation(.default, value: item.status)
    }

    private func statusGlyph(for status: SetupHealthStatus) -> (AnyView, Color) {
        switch status {
        case .pending:
            return (AnyView(Image(systemName: "circle.dotted").symbolRenderingMode(.monochrome)), .secondary)
        case .checking:
            return (AnyView(ProgressView().controlSize(.small)), .secondary)
        case .ok:
            return (AnyView(Image(systemName: "circle.fill").symbolRenderingMode(.monochrome)), .green)
        case .error:
            return (AnyView(Image(systemName: "xmark.octagon.fill").symbolRenderingMode(.monochrome)), .red)
        }
    }

    private func accessibilityStatusText(for status: SetupHealthStatus) -> String {
        switch status {
        case .pending:  return "Pending"
        case .checking: return "Checking"
        case .ok:       return "OK"
        case .error:    return "Error"
        }
    }
}

#Preview("Row States") {
    VStack(spacing: 12) {
        SetupHealthRow(item: .init(title: "Pending", status: .pending, run: { .success(()) }))
        SetupHealthRow(item: .init(title: "Checking", status: .checking, run: { .success(()) }))
        SetupHealthRow(item: .init(title: "OK", status: .ok, run: { .success(()) }))
        SetupHealthRow(item: .init(title: "Error", status: .error("Something went wrong"), run: { .success(()) }))
    }
    .padding()
    .frame(width: 420)
}
