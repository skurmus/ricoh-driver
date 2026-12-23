import AppKit

let usage = """
usage: ricoh scan [--dpi 300] FILE.jpg|.png|.pdf    scan an A4 page from the glass
       ricoh status                                 printer state and toner
       ricoh status --raw                           also show the undecoded status bytes
option: --host NAME                                 printer address (default Ricoh.local)
"""

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

func runCommand(_ input: [String]) {
    var args = input
    func option(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name) else { return nil }
        guard i + 1 < args.count else { fail(usage) }
        defer { args.removeSubrange(i...i + 1) }
        return args[i + 1]
    }
    if let host = option("--host") { printerHost = host }
    let dpiText = option("--dpi") ?? "300"
    do {
        switch args.first {
        case "scan" where args.count == 2:
            guard let dpi = Int(dpiText), (50...600).contains(dpi) else { fail("--dpi must be between 50 and 600") }
            let file = URL(fileURLWithPath: args[1])
            guard ["jpg", "jpeg", "png", "pdf"].contains(file.pathExtension.lowercased()) else { fail("Use a .jpg, .png or .pdf file name.") }
            let scanner = Scanner()
            // Ctrl-C must still abort and unlock, or the scanner can hang.
            let sources = [SIGINT, SIGTERM, SIGHUP].map { number -> DispatchSourceSignal in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler { scanner.cancel() }
                source.resume()
                return source
            }
            defer { sources.forEach { $0.cancel() } }
            var shown = ""
            let image = try scanner.scan(dpi: dpi) { text, part in
                let line = part > 0 && part < 1 ? "\(text) \(Int(part * 10) * 10)%" : text
                if line != shown { print(line); shown = line }
            }
            try save(image, dpi: dpi, to: file)
            print("Saved \(file.path) (\(image.width) x \(image.height))")
        case "status" where args.count == 1 || args.dropFirst() == ["--raw"]:
            let status = try Status.read()
            print("State: \(status.text)\nToner: \(status.toner)%")
            if args.count == 2 { print("Raw:   \(status.raw.hex)") }
        default:
            fail(usage)
        }
    } catch is CancellationError {
        fail("Canceled.")
    } catch {
        fail(error.localizedDescription)
    }
}

final class App: NSObject, NSApplicationDelegate {
    let state = NSTextField(labelWithString: "Printer: checking…")
    let message = NSTextField(wrappingLabelWithString: "Place a page face down on the glass.")
    let quality = NSPopUpButton(), format = NSPopUpButton()
    let bar = NSProgressIndicator(), preview = NSImageView()
    lazy var scanButton = NSButton(title: "Scan", target: self, action: #selector(scan))
    lazy var showButton = NSButton(title: "Show in Finder", target: self, action: #selector(show))
    lazy var refreshButton = NSButton(title: "Refresh", target: self, action: #selector(refresh))
    var window: NSWindow!
    var scanner: Scanner?
    var quitting = false
    var lastFile: URL?

    func applicationDidFinishLaunching(_ note: Notification) {
        quality.addItems(withTitles: ["Email (150 dpi)", "Normal (300 dpi)", "Detailed (600 dpi)"])
        quality.selectItem(at: 1)
        format.addItems(withTitles: ["PDF", "JPG"])
        scanButton.keyEquivalent = "\r"
        showButton.isEnabled = false
        bar.isIndeterminate = false
        bar.maxValue = 1
        preview.imageFrameStyle = .grayBezel
        preview.setContentHuggingPriority(.defaultLow, for: .vertical)

        func row(_ views: [NSView]) -> NSStackView { let r = NSStackView(views: views); r.spacing = 10; return r }
        let stack = NSStackView(views: [row([state, refreshButton]), row([quality, format, scanButton, showButton]), bar, message, preview])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Ricoh Scan"
        window.contentView = stack
        for view in [bar, message, preview] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true }
        preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        preview.setContentCompressionResistancePriority(.init(1), for: .vertical)
        preview.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refresh()
    }

    @objc func refresh() {
        state.stringValue = "Printer: checking…"
        DispatchQueue.global().async {
            let text: String
            do { let s = try Status.read(); text = "Printer: \(s.text)   Toner: \(s.toner)%" } catch { text = "Printer: no status available" }
            DispatchQueue.main.async { self.state.stringValue = text }
        }
    }

    @objc func scan() {
        if let scanner { scanner.cancel(); message.stringValue = "Canceling…"; return }
        let scanner = Scanner()
        self.scanner = scanner
        let dpi = [150, 300, 600][quality.indexOfSelectedItem], kind = format.indexOfSelectedItem == 0 ? "pdf" : "jpg"
        scanButton.title = "Cancel"
        refreshButton.isEnabled = false
        DispatchQueue.global().async {
            let result = Result { () -> (URL, CGImage) in
                let image = try scanner.scan(dpi: dpi) { text, part in
                    DispatchQueue.main.async { self.message.stringValue = text; self.bar.doubleValue = part }
                }
                let folder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Ricoh Scans")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = DateFormatter()
                name.locale = Locale(identifier: "en_US_POSIX")
                name.dateFormat = "'Scan' yyyy-MM-dd HH.mm.ss"
                let file = folder.appendingPathComponent(name.string(from: Date())).appendingPathExtension(kind)
                try save(image, dpi: dpi, to: file)
                return (file, image)
            }
            DispatchQueue.main.async { self.finish(result) }
        }
    }

    func finish(_ result: Result<(URL, CGImage), Error>) {
        scanner = nil
        scanButton.title = "Scan"
        refreshButton.isEnabled = true
        bar.doubleValue = 0
        switch result {
        case .success(let (file, image)):
            lastFile = file
            showButton.isEnabled = true
            preview.image = NSImage(cgImage: image, size: .zero)
            message.stringValue = "Saved in Pictures, Ricoh Scans: \(file.lastPathComponent)"
        case .failure(is CancellationError): message.stringValue = "Canceled."
        case .failure(let error): message.stringValue = error.localizedDescription
        }
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    @objc func show() { if let lastFile { NSWorkspace.shared.activateFileViewerSelecting([lastFile]) } }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// Finish aborting a running scan before quitting, or the scanner can hang.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let scanner else { return .terminateNow }
        quitting = true
        scanner.cancel()
        return .terminateLater
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty {
    let app = NSApplication.shared, delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
    sub.addItem(withTitle: "Quit Ricoh Scan", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.submenu = sub
    menu.addItem(item)
    app.mainMenu = menu
    app.run()
} else {
    runCommand(arguments)
}
