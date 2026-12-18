import AppKit
import SwiftUI

if CommandLine.arguments.count > 1 {
    let args = Array(CommandLine.arguments.dropFirst())
    if args[0] == "render" {
        let path = args.count > 1 ? args[1] : "/tmp/fanmini-ui.png"
        let manual = args.contains("manual")
        let status = MainActor.assumeIsolated { renderInterface(to: path, manual: manual) }
        exit(status)
    }
    let status = FanCLI.run(args)
    exit(status)
}

@MainActor
func renderInterface(to path: String, manual: Bool) -> Int32 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let model = FanModel()
    model.loadNow()
    if manual {
        model.draftAuto = false
        model.draftRPM = min(max(3200, model.rpmRange.lowerBound), model.rpmRange.upperBound)
    }
    let host = NSHostingView(rootView: ContentView(model: model).background(Color(nsColor: .windowBackgroundColor)))
    host.frame = NSRect(x: 0, y: 0, width: 380, height: 900)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 380, height: 900),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.contentView = host
    window.setFrameOrigin(NSPoint(x: -2400, y: -2400))
    window.orderFrontRegardless()
    let until = Date().addingTimeInterval(0.6)
    while Date() < until {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    host.layoutSubtreeIfNeeded()
    let fitted = host.fittingSize.height
    let height: CGFloat = fitted > 120 ? fitted : 680
    host.frame = NSRect(x: 0, y: 0, width: 380, height: height)
    window.setContentSize(NSSize(width: 380, height: height))
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    let bounds = host.bounds
    guard bounds.width > 10, bounds.height > 10,
          let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(bounds.width * 2),
            pixelsHigh: Int(bounds.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
          ) else {
        fputs("界面导出失败\n", stderr)
        return 1
    }
    rep.size = bounds.size
    host.cacheDisplay(in: bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("界面编码失败\n", stderr)
        return 1
    }
    do {
        try png.write(to: URL(fileURLWithPath: path))
    } catch {
        fputs("界面写入失败\n", stderr)
        return 1
    }
    window.orderOut(nil)
    return 0
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = FanModel()
    var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.loadNow()
        model.start()
        let host = NSHostingController(rootView: ContentView(model: model))
        let window = NSWindow(contentViewController: host)
        window.title = "风扇"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    let menu = NSMenu()
    let appItem = NSMenuItem()
    menu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "退出风扇", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    app.mainMenu = menu
    app.delegate = delegate
    app.run()
}
