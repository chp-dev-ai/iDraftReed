// Standalone Release diagnostic. Run each invocation in a new GUI process.
// Nothing is presented or loaded. This isolates synchronous system setup.

import AppKit
import WebKit
import QuartzCore
import Metal

func cpu() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000 +
        Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
}
func measure<T>(_ name: String, _ make: () -> T) -> T {
    let before = CACurrentMediaTime()
    let start = cpu()
    let output = make()
    let time = cpu() - start
    print(String(format: "%@,%.3f,%.3f",name,1000*(CACurrentMediaTime()-before),time))
    return output
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.finishLaunching()
let deferred = CommandLine.arguments.contains("deferred")
let chrome = CommandLine.arguments.contains("chrome")
let w = measure("window") {
    NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 700),
             styleMask: [.titled, .closable, .miniaturizable, .resizable],
             backing: .buffered, defer: deferred)
}
w.isReleasedWhenClosed = false
let screen = NSScreen.main!.visibleFrame
measure("position") { w.setFrameTopLeftPoint(NSPoint(x: screen.maxX - w.frame.width, y: screen.maxY)) }
// Optional independent control for the first toolbar and graphics setup.
// The window stays hidden. No editor, sidebar or document has been created.
if chrome {
    let bar = measure("toolbarCreate") { NSToolbar(identifier: "Diagnostic") }
    bar.displayMode = .iconOnly
    measure("toolbarAttach") { w.toolbar = bar }
    measure("toolbarStyle") { w.toolbarStyle = .unifiedCompact }
    let queue = measure("metalQueue") { MTLCreateSystemDefaultDevice()?.makeCommandQueue() }
    withExtendedLifetime(queue) {}
}
let cfg = measure("configuration") {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    return config
}
let web = measure("webView") { WKWebView(frame: NSRect(x:0,y:0,width:960,height:640),configuration: cfg) }
let w2 = measure("warmWindow") {
    NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 700),
             styleMask: [.titled, .closable, .miniaturizable, .resizable],
             backing: .buffered, defer: deferred)
}
withExtendedLifetime((w,web,w2)) {}
