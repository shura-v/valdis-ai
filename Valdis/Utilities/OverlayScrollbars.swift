#if os(macOS)
import SwiftUI

// MARK: - Public API

public extension View {
    /// Forces overlay-style scrollbars for the nearest NSScrollView in this view subtree.
    func overlayScrollbars(
        autohide: Bool = true,
        style: NSScroller.Style = .overlay
    ) -> some View {
        modifier(ScrollbarOverlayModifier(autohide: autohide, style: style))
    }
}

// MARK: - Modifier

private struct ScrollbarOverlayModifier: ViewModifier {
    let autohide: Bool
    let style: NSScroller.Style

    func body(content: Content) -> some View {
        content.overlay(_OverlayScrollbars(autohide: autohide, style: style).allowsHitTesting(false))
    }
}

// MARK: - Host view that finds NSScrollView and tweaks it

private struct _OverlayScrollbars: NSViewRepresentable {
    let autohide: Bool
    let style: NSScroller.Style

    func makeNSView(context: Context) -> _OverlayStyleView {
        let v = _OverlayStyleView()
        v.autohide = autohide
        v.style = style
        return v
    }

    func updateNSView(_ nsView: _OverlayStyleView, context: Context) {
        nsView.autohide = autohide
        nsView.style = style
        nsView.applyOverlaySoon()
    }
}

private final class _OverlayStyleView: NSView {
    var autohide: Bool = true
    var style: NSScroller.Style = .overlay
    private var flashTimer: Timer?

    deinit {
        flashTimer?.invalidate()
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyOverlaySoon()
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        applyOverlaySoon()
    }

    func applyOverlaySoon() {
        // Дадим SwiftUI завершить раскладку
        DispatchQueue.main.async { [weak self] in self?.applyOverlay() }
    }

    private func applyOverlay() {
        guard let sv = findScrollView() else { return }
        sv.scrollerStyle = style
        sv.autohidesScrollers = autohide
        
        // Убиваем старый таймер если есть
        flashTimer?.invalidate()
        
        if style == .overlay {
            sv.flashScrollers()
            flashTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak sv] _ in
                sv?.flashScrollers()
            }
        }
    }

    private func findScrollView() -> NSScrollView? {
        // 1) Быстрый путь: вверх по супервью
        var v: NSView? = self
        while let cur = v {
            if let sv = cur as? NSScrollView { return sv }
            if let clip = cur as? NSClipView, let sv = clip.superview as? NSScrollView { return sv }
            v = cur.superview
        }
        guard let root = window?.contentView else { return nil }
        return findScrollViewRecursively(in: root) { candidate in
            containsDescendant(of: candidate, target: self)
        }
    }

    private func containsDescendant(of root: NSView, target: NSView) -> Bool {
        if root === target { return true }
        for sub in root.subviews where containsDescendant(of: sub, target: target) { return true }
        return false
    }

    private func findScrollViewRecursively(in view: NSView, where predicate: (NSScrollView) -> Bool) -> NSScrollView? {
        if let sv = view as? NSScrollView, predicate(sv) { return sv }
        for sub in view.subviews {
            if let found = findScrollViewRecursively(in: sub, where: predicate) { return found }
        }
        return nil
    }
}
#endif
