# Sidebar Background & Opacity Notes

This document summarizes the layers that control the chat sidebar’s translucency.

## ChatSidebarView background
- `ChatSidebarView` now wraps its content in a platform-specific visual-effect view and overlays the system background with 50% opacity, so the perceived opacity is exactly 0.5 while still inheriting blur/vibrancy from the host platform.

## Compact layout
- `MainView.compactLayout` presents the sidebar inside a leading-aligned `ZStack`, letting the chat interface remain underneath. When the sidebar slides in, its 50% background now reveals the conversation view rather than an opaque root layer.

## Root view background
- `ValdisApp.rootView` still applies `.background(.background.opacity(0.5))` globally, but the new visual-effect background lets the chat content shine through the sidebar while preserving the global tint.
