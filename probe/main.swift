import AppKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers

setvbuf(stdout, nil, _IONBF, 0)
@MainActor func say(_ s: String) { print("PROBE " + s) }

enum Mode: String, CaseIterable { case branch, attached }

@MainActor final class Model: ObservableObject {
    let mode: Mode
    @Published var focus = false
    @Published var editing = false
    @Published var navDeletable = true
    var makes = 0
    var fired: [String] = []
    var navGated = true
    weak var web: WKWebView?
    init(_ m: Mode) { mode = m }
    var active: Bool { focus && !editing }
}

extension View {
    @ViewBuilder func del(_ m: Mode, _ on: Bool, _ a: (() -> Void)?) -> some View {
        if m == .branch { if on { onDeleteCommand(perform: a) } else { self } }
        else { onDeleteCommand(perform: on ? a : nil) }
    }
    @ViewBuilder func cpy(_ m: Mode, _ on: Bool, _ a: @escaping () -> [NSItemProvider]) -> some View {
        if m == .branch { if on { onCopyCommand(perform: a) } else { self } }
        else { onCopyCommand(perform: on ? a : nil) }
    }
    @ViewBuilder func cutt(_ m: Mode, _ on: Bool, _ a: (() -> [NSItemProvider])?) -> some View {
        if m == .branch { if on { onCutCommand(perform: a) } else { self } }
        else { onCutCommand(perform: on ? a : nil) }
    }
    @ViewBuilder func pst(_ m: Mode, _ on: Bool, _ a: @escaping () -> Void) -> some View {
        if m == .branch {
            if on { onPasteCommand(of: [.json], validator: { _ in true }, perform: { (_: Bool) in a() }) } else { self }
        } else {
            onPasteCommand(of: on ? [.json] : [], validator: { _ in on ? true : nil }, perform: { (_: Bool) in a() })
        }
    }
}

final class Handler: NSObject, WKScriptMessageHandler {
    let f: (Any) -> Void
    init(_ f: @escaping (Any) -> Void) { self.f = f }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { f(m.body) }
}

let html = """
<body style="margin:0;font:20px sans-serif"><p id=p style="margin:0;height:300px">This site is ready to customize in Anglesite.</p>
<script>
const p=document.getElementById('p');
document.addEventListener('mousedown',()=>{ if(p.contentEditable!=='true'){p.contentEditable='true';p.focus({preventScroll:true});webkit.messageHandlers.w.postMessage(true);} });
p.addEventListener('blur',()=>setTimeout(()=>{ if(document.activeElement!==p||!document.hasFocus()){p.contentEditable='false';webkit.messageHandlers.w.postMessage(false);} },200));
</script></body>
"""

struct Web: NSViewRepresentable {
    let model: Model
    func makeNSView(context: Context) -> WKWebView {
        model.makes += 1
        let c = WKWebViewConfiguration()
        c.userContentController.add(Handler { [weak model] b in model?.editing = (b as? Bool) ?? false }, name: "w")
        let w = WKWebView(frame: .zero, configuration: c)
        w.loadHTMLString(html, baseURL: nil)
        model.web = w
        return w
    }
    func updateNSView(_ v: WKWebView, context: Context) {}
}

final class Sentinel: NSView {
    var change: ((Bool) -> Void)?
    var obs: NSKeyValueObservation?
    var last = false
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        obs = nil
        guard let window else { set(false); return }
        obs = window.observe(\.firstResponder, options: [.initial, .new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    func refresh() {
        guard let window, let v = window.firstResponder as? NSView else { return set(false) }
        let t = v.convert(v.visibleRect, to: nil)
        set(!t.isEmpty && convert(bounds, to: nil).intersects(t))
    }
    func set(_ f: Bool) { if f != last { last = f; change?(f) } }
}
struct Sent: NSViewRepresentable {
    let model: Model
    func makeNSView(context: Context) -> Sentinel { let s = Sentinel(); s.change = { [weak model] in model?.focus = $0 }; return s }
    func updateNSView(_ v: Sentinel, context: Context) {}
    static func dismantleNSView(_ v: Sentinel, coordinator: ()) { v.set(false); v.change = nil; v.obs = nil }
}

/// An AppKit view that can have focus and has no edit commands of its own.
final class Plain: NSView {
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
}
struct PlainRep: NSViewRepresentable {
    func makeNSView(context: Context) -> Plain { Plain() }
    func updateNSView(_ v: Plain, context: Context) {}
}

struct Nav: View {
    @ObservedObject var model: Model
    @State var sel: Int? = 1
    var body: some View {
        List(1..<4, id: \.self, selection: $sel) { Text("Row \($0)") }
            .del(model.mode, !model.navGated || !model.focus, model.navDeletable ? { model.fired.append("nav-delete") } : nil)
            .frame(width: 160)
    }
}
struct Canvas: View {
    @ObservedObject var model: Model
    var body: some View {
        Web(model: model)
            .background(Sent(model: model))
            .del(model.mode, model.active) { model.fired.append("canvas-delete") }
            .cpy(model.mode, model.active) { model.fired.append("canvas-copy"); return [] }
            .cutt(model.mode, model.active) { model.fired.append("canvas-cut"); return [] }
            .pst(model.mode, model.active) { model.fired.append("canvas-paste") }
    }
}
struct Root: View {
    @ObservedObject var model: Model
    let split: Bool
    var body: some View {
        Group {
            if split { NavigationSplitView { Nav(model: model) } detail: { Canvas(model: model) } }
            else { HStack(spacing: 0) { Nav(model: model); Canvas(model: model) } }
        }
        .onPasteCommand(of: [.url]) { _ in model.fired.append("window-paste") }
        .frame(minWidth: 700, minHeight: 400)
    }
}

@MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
@MainActor func find<T: NSView>(_ t: T.Type, _ v: NSView) -> T? {
    if let x = v as? T { return x }
    for s in v.subviews { if let x = find(t, s) { return x } }
    return nil
}
@MainActor func open(_ m: Model, split: Bool) async -> NSWindow {
    let w = NSWindow(contentRect: .init(x: 100, y: 100, width: 800, height: 450), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = NSHostingView(rootView: Root(model: m, split: split))
    w.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    await wait(0.8)
    return w
}
/// The first responder in the chain that takes `sel`, as the Edit menu finds it.
@MainActor func target(_ w: NSWindow, _ sel: Selector) -> (NSResponder?, Bool) {
    var r: NSResponder? = w.firstResponder
    while let x = r, !x.responds(to: sel) {
        if let s = x.supplementalTarget(forAction: sel, sender: nil) as? NSResponder, s.responds(to: sel) { r = s; break }
        r = x.nextResponder
    }
    guard let t = r else { return (nil, false) }
    let item = NSMenuItem(title: "x", action: sel, keyEquivalent: "")
    let ok = (t as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? (t as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
    return (t, ok)
}
@MainActor func name(_ r: NSResponder?) -> String { r.map { String(String(describing: type(of: $0)).prefix(50)) } ?? "none" }
@MainActor func mouse(_ w: NSWindow, _ v: NSView, _ p: NSPoint) {
    let at = v.convert(p, to: nil)
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        w.sendEvent(e)
    }
}
@MainActor func key(_ w: NSWindow, _ c: String, _ code: UInt16) {
    for t in [NSEvent.EventType.keyDown, .keyUp] {
        let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
        w.sendEvent(e)
    }
}
final class Counter { var made = 0 }
struct Page: NSViewRepresentable {
    let counter: Counter
    func makeNSView(context: Context) -> NSView { counter.made += 1; return NSView() }
    func updateNSView(_ v: NSView, context: Context) {}
}
struct Pane: View {
    let mode: Mode, command: Int, on: Bool, counter: Counter
    var body: some View {
        let page = Page(counter: counter)
        switch command {
        case 0: page.del(mode, on) {}
        case 1: page.cpy(mode, on) { [] }
        case 2: page.cutt(mode, on) { [] }
        default: page.pst(mode, on) {}
        }
    }
}
@MainActor func unitShape() {
    for mode in Mode.allCases { for c in 0..<4 {
        let k = Counter()
        let h = NSHostingView(rootView: Pane(mode: mode, command: c, on: false, counter: k))
        h.frame = NSRect(x: 0, y: 0, width: 200, height: 100); h.layoutSubtreeIfNeeded()
        let first = k.made
        for on in [true, false, true] { h.rootView = Pane(mode: mode, command: c, on: on, counter: k); h.layoutSubtreeIfNeeded() }
        say("5. unit test shape \(mode.rawValue) command \(c): made \(first) then \(k.made)")
    } }
}

let sels = ["copy:", "cut:", "paste:", "delete:"].map { Selector(($0)) }

@MainActor func run() async {
    unitShape()
    for split in [false, true] {
        for mode in Mode.allCases {
            let tag = "[\(split ? "split" : "hstack") \(mode.rawValue)]"
            // 1. does a flip make a new web view?
            var m = Model(mode)
            var w = await open(m, split: split)
            say("\(tag) key=\(w.isKeyWindow) active=\(NSApp.isActive) makes at open: \(m.makes)")
            m.focus = true; await wait(0.3); m.focus = false; await wait(0.3)
            say("\(tag) 1. makes after focus on and off: \(m.makes)")
            w.close()

            // 2. a real click and typing
            m = Model(mode)
            w = await open(m, split: split)
            var before = m.makes
            if let web = m.web { mouse(w, web, NSPoint(x: 40, y: web.isFlipped ? 10 : web.bounds.height - 10)) }
            await wait(1.5)
            say("\(tag) 2. makes for one click: \(m.makes - before); focus=\(m.focus) editing=\(m.editing) firstResponder=\(name(w.firstResponder))")
            key(w, "x", 7); await wait(0.4)
            let text = try? await m.web?.evaluateJavaScript("document.getElementById('p').textContent") as? String
            say("\(tag) 2. text after typing x: \(text ?? "nil")")
            for s in sels { let (t, ok) = target(w, s); say("\(tag) 2. while editing \(s) -> \(name(t)) enabled=\(ok)") }
            NSPasteboard.general.clearContents()
            _ = try? await m.web?.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('p')); 0")
            await wait(0.2)
            let sent = NSApp.sendAction(Selector(("copy:")), to: nil, from: nil); await wait(0.4)
            say("\(tag) 2. copy while editing sent=\(sent) pasteboard=\(NSPasteboard.general.string(forType: .string) ?? "nil") fired=\(m.fired)")
            before = m.makes
            w.close()

            // 3. a block is selected, no text is being edited
            m = Model(mode)
            w = await open(m, split: split)
            if let web = m.web { w.makeFirstResponder(web) }
            await wait(1.0)
            if let web = m.web, w.firstResponder !== web { w.makeFirstResponder(web); await wait(0.8) }
            say("\(tag) 3. block selected: focus=\(m.focus) makes=\(m.makes) firstResponder=\(name(w.firstResponder))")
            for s in sels { let (t, ok) = target(w, s); say("\(tag) 3. \(s) -> \(name(t)) enabled=\(ok)") }
            for s in sels { m.fired = []; let r = NSApp.sendAction(s, to: nil, from: nil); await wait(0.2); say("\(tag) 3. sent \(s) \(r) fired=\(m.fired)") }
            m.fired = []; key(w, "\u{7f}", 51); await wait(0.5)
            say("\(tag) 3. Delete key fired=\(m.fired)")
            w.close()

            // 4. the list has the focus: whose Delete is it?
            for gated in [true, false] {
                var ok = 0, right = 0, disabledWhenNil = 0, last = ""
                let n = 4
                for i in 0..<n {
                    m = Model(mode); m.navGated = gated
                    w = await open(m, split: split)
                    if let t = find(NSTableView.self, w.contentView!) { w.makeFirstResponder(t) }
                    await wait(0.3)
                    if i % 2 == 1, mode == .attached || i % 4 == 1 { m.focus = true; await wait(0.2); m.focus = false; await wait(0.2)
                        if let t = find(NSTableView.self, w.contentView!) { w.makeFirstResponder(t) }; await wait(0.2) }
                    let (t, enabled) = target(w, Selector(("delete:")))
                    last = "\(name(w.firstResponder)) -> \(name(t))"
                    if enabled { ok += 1 }
                    m.fired = []
                    _ = NSApp.sendAction(Selector(("delete:")), to: nil, from: nil); await wait(0.1)
                    if m.fired == ["nav-delete"] { right += 1 } else { last += " fired=\(m.fired)" }
                    m.navDeletable = false; await wait(0.2)
                    if !target(w, Selector(("delete:"))).1 { disabledWhenNil += 1 }
                    m.navDeletable = true
                    if i == 0 {
                        m.fired = []; key(w, "\u{7f}", 51); await wait(0.3)
                        say("\(tag) 4. navGated=\(gated) Delete key in list fired=\(m.fired)")
                        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([NSURL(string: "https://example.com")!])
                        m.fired = []; let e = target(w, Selector(("paste:"))).1; _ = NSApp.sendAction(Selector(("paste:")), to: nil, from: nil); await wait(0.2)
                        say("\(tag) 4. URL paste with list focus enabled=\(e) fired=\(m.fired)")
                    }
                    w.close()
                }
                say("\(tag) 4. navGated=\(gated) list focus: enabled \(ok)/\(n), right handler \(right)/\(n), disabled when nil \(disabledWhenNil)/\(n); last \(last)")
            }
        }
    }
    say("done"); exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
Task { @MainActor in await wait(0.5); await run() }
app.run()
