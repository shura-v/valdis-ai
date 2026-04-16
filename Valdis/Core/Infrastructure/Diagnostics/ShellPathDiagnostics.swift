import Foundation

#if os(macOS)
actor ShellPathDiagnostics {
    static let shared = ShellPathDiagnostics()

    private var didRun = false

    func runOnce() async {
        guard didRun == false else { return }
        didRun = true
    }
}
#else
actor ShellPathDiagnostics {
    static let shared = ShellPathDiagnostics()

    func runOnce() async {}
}
#endif
