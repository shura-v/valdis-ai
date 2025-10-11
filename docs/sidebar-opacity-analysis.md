# Sidebar Background & Opacity Notes

This document summarizes the layers that control the chat sidebar’s translucency.

## ChatSidebarView background
- `ChatSidebarView` now uses `Color(uiColor: .systemBackground).opacity(0.5)` on iOS (and the window background on macOS), so the sidebar’s backdrop itself is half-opaque.

## Compact layout
- `MainView.compactLayout` presents the sidebar inside a leading-aligned `ZStack`, letting the chat interface remain underneath. When the sidebar slides in, its 50% background now reveals the conversation view rather than an opaque root layer.

## Root view background
- `ValdisApp.rootView` still applies `.background(.background.opacity(0.5))` globally, but because the sidebar is stacked above the conversation this outer layer no longer prevents the translucent effect.
