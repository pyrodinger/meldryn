import SwiftUI
import WebKit

/// One browser per chat, in the details panel. You and the chat's models use the same page:
/// models through Harness's browser tools (open, read, find, click, type, press, scroll, screenshot).
@Observable
final class BrowserTab: NSObject, WKNavigationDelegate {
    let web: WKWebView
    var url = ""
    var addressDraft: String?
    var title = ""
    var loading = false
    var canBack = false
    var canForward = false
    var driver: String?                    // the model using it right now
    var doing = ""                         // "is typing", for the bar over the page
    var pointer: CGPoint?                  // where it last clicked or typed, in the page's points
    @ObservationIgnored private var loaded: [() -> Void] = []
    @ObservationIgnored private var idle: DispatchWorkItem?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        super.init()
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
        Browser.park(web)
    }

    func open(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") {
            s = s.contains(".") || s.hasPrefix("localhost") || s.hasPrefix("127.") ? (s.hasPrefix("localhost") || s.hasPrefix("127.") ? "http://" : "https://") + s
                : "https://duckduckgo.com/?q=" + (s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s)
        }
        guard let u = URL(string: s) else { return }
        if u.isFileURL { web.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent()) } else { web.load(URLRequest(url: u)) }
    }

    /// Runs `then` once the page has loaded, or after `timeout` if it doesn't.
    func whenLoaded(timeout: Double = 15, _ then: @escaping () -> Void) {
        var fired = false
        let once = { if !fired { fired = true; then() } }
        if !loading && !web.isLoading { return once() }
        loaded.append(once)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once() }
    }

    func using(_ agent: String, _ what: String = "is using this page") {
        if driver != agent { pointer = nil }
        driver = agent; doing = what
        idle?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.driver = nil; self?.pointer = nil }
        idle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    private func sync() {
        url = web.url?.absoluteString ?? ""
        title = web.title ?? ""
        canBack = web.canGoBack; canForward = web.canGoForward
    }
    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { loading = true; sync() }
    func webView(_ w: WKWebView, didCommit n: WKNavigation!) { sync() }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { finished() }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { finished() }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { finished() }
    private func finished() {
        loading = false; sync()
        let l = loaded; loaded = []
        l.forEach { $0() }
    }
}

enum Browser {
    static var tabs: [UUID: BrowserTab] = [:]
    static func tab(for s: Session) -> BrowserTab {
        if let t = tabs[s.id] { return t }
        let t = BrowserTab(); tabs[s.id] = t; return t
    }

    /// Pages keep running when the panel is closed: their view waits in a window that's never shown.
    private static let holder: NSWindow = {
        let w = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1280, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        return w
    }()
    static func park(_ v: NSView) {
        v.removeFromSuperview()
        v.frame = holder.contentView?.bounds ?? v.frame
        holder.contentView?.addSubview(v)
    }

    static let instructions = "Shared browser beside chat. Navigate returns text and refs. Reuse unchanged refs. For layout use screenshot."

    static let tools: [[String: Any]] = [
        tool("navigate", "Open and wait for page. Returns preview and refs.",
             ["url": ["type": "string", "description": "URL, localhost, file://, back or forward"]], ["url"]),
        tool("read_page", "Refresh title, URL, text and all visible control refs (up to 150).", [:], []),
        tool("find", "Find control refs by label substring.",
             ["query": ["type": "string"]], ["query"]),
        tool("click", "Click by ref or visible text.",
             ["ref": ["type": "string"], "text": ["type": "string"]], []),
        tool("type", "Replace field text by ref or label. Submit presses Enter.",
             ["ref": ["type": "string"], "text": ["type": "string"], "label": ["type": "string"], "submit": ["type": "boolean"]], ["text"]),
        tool("press_key", "Press Enter, Tab, Escape, ArrowDown, ArrowUp or Backspace in focus.",
             ["key": ["type": "string"]], ["key"]),
        tool("scroll", "Scroll one screen.",
             ["direction": ["type": "string", "enum": ["up", "down"]]], ["direction"]),
        tool("screenshot", "Capture visible page.", [:], []),
    ]

    /// The page as it looks now, for the card in the chat. Kept on disk; never sent to the model.
    static var lastShot: [UUID: String] = [:]
    private static func snapshot(_ tab: BrowserTab, for id: UUID, then: @escaping () -> Void) {
        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = 640
        tab.web.takeSnapshot(with: cfg) { img, _ in
            if let img, let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("harness-shots", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent("\(id.uuidString.prefix(8))-\(UUID().uuidString.prefix(8)).png")
                if (try? png.write(to: url)) != nil { lastShot[id] = url.path }
            }
            then()
        }
    }

    static func tool(_ name: String, _ about: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
        ["name": name, "description": about, "inputSchema": ["type": "object", "properties": props, "required": required]]
    }

    private static let helper = #"""
    if (!window.__hx) { const H = window.__hx = {n: 0};
      H.label = e => (e.getAttribute('aria-label') || e.innerText || e.value || e.placeholder || e.title || e.alt || e.name || '').trim().replace(/\s+/g, ' ').slice(0, 80);
      H.role = e => e.getAttribute('role') || ({A: 'link', BUTTON: 'button', SELECT: 'combobox', TEXTAREA: 'textbox', SUMMARY: 'button', LABEL: 'label'})[e.tagName]
        || (e.tagName === 'INPUT' ? (['submit', 'button', 'reset'].includes(e.type) ? 'button' : e.type === 'checkbox' || e.type === 'radio' ? e.type : 'textbox') : e.tagName.toLowerCase());
      H.visible = e => { const r = e.getBoundingClientRect(), s = getComputedStyle(e); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
      H.sel = 'a[href],button,input:not([type=hidden]),select,textarea,[role=button],[role=link],[role=tab],[role=checkbox],[role=menuitem],[role=option],[onclick],summary,[contenteditable=true]';
      H.list = q => { const out = []; for (const e of document.querySelectorAll(H.sel)) { if (!H.visible(e)) continue; const l = H.label(e);
          if (q && !l.toLowerCase().includes(q.toLowerCase())) continue; if (!e.dataset.hx) e.dataset.hx = String(++H.n);
          out.push('ref_' + e.dataset.hx + ': ' + H.role(e) + (l ? ' "' + l + '"' : '')); if (out.length >= 150) break; } return out; };
      H.get = (ref, text) => { if (ref) return document.querySelector('[data-hx="' + String(ref).replace('ref_', '') + '"]');
        if (!text) return null; const t = text.toLowerCase(); let near = null;
        for (const e of document.querySelectorAll(H.sel + ',label')) { if (!H.visible(e)) continue; const l = H.label(e).toLowerCase(); if (l === t) return e; if (!near && l.includes(t)) near = e; }
        return near; };
      H.field = (ref, label) => { let e = H.get(ref, label); if (e && e.tagName === 'LABEL') e = e.control || e.querySelector('input,textarea,select'); return e || document.activeElement; };
    }
    """#

    private static func js(_ tab: BrowserTab, _ body: String, _ args: [String: Any] = [:], _ done: @escaping (Any?, String?) -> Void) {
        tab.web.callAsyncJavaScript(helper + "\nconst H = window.__hx;\n" + body, arguments: args, in: nil, in: .page) { r in
            switch r { case .success(let v): done(v, nil); case .failure(let e): done(nil, e.localizedDescription) }
        }
    }

    /// Only suppress a previously delivered, byte-identical section of an automatic
    /// action result. Explicit reads always refresh both sections, even on the same URL.
    struct PageSnapshot {
        let title, address, excerpt, controls: String

        func render(for turn: Meter?, afterAction: Bool) -> String {
            let previous = turn?.lastPage
            turn?.lastPage = self
            let samePage = afterAction && previous?.address.utf8.elementsEqual(address.utf8) == true
                && previous?.title.utf8.elementsEqual(title.utf8) == true
            func section(_ value: String, _ old: String?) -> String {
                if samePage, value.utf8.count > 100, old?.utf8.elementsEqual(value.utf8) == true {
                    return "(unchanged from previous snapshot, read_page to refresh)"
                }
                return value
            }
            let text = section(excerpt, previous?.excerpt)
            let refs = controls.isEmpty ? "(none)" : section(controls, previous?.controls)
            return "Title: \(title)\nAddress: \(address)\n\nText:\n\(text)\n\nClickable and typeable:\n\(refs)"
        }
    }

    private static func summary(_ tab: BrowserTab, chars: Int, turn: Meter?, afterAction: Bool = false,
                                _ done: @escaping (String) -> Void) {
        js(tab, "return [document.title, location.href, (document.body ? document.body.innerText : '').slice(0, \(chars)), H.list('').join('\\n')]") { v, err in
            let a = v as? [String] ?? []
            if a.count < 4 { return done("Page: \(tab.url)" + (err.map { "\n(\($0))" } ?? "")) }
            done(PageSnapshot(title: a[0], address: a[1], excerpt: a[2], controls: a[3])
                .render(for: turn, afterAction: afterAction))
        }
    }

    /// What was clicked or typed into, and where: the model's pointer moves there.
    private static func point(_ v: Any?, on tab: BrowserTab) -> String? {
        guard let a = v as? [Any], a.count == 3, let what = a[0] as? String else { return nil }
        if let x = (a[1] as? NSNumber)?.doubleValue, let y = (a[2] as? NSNumber)?.doubleValue { tab.pointer = CGPoint(x: x, y: y) }
        return what
    }

    /// One tool call from a model in chat `s`.
    static func call(_ name: String, _ input: [String: Any], in s: Session, turn: Meter? = nil, done: @escaping (ToolResult) -> Void) {
        let tab = tab(for: s)
        tab.using(s.who, ["navigate": "is opening a page", "read_page": "is reading the page", "find": "is looking for something", "click": "is clicking",
                          "type": "is typing", "press_key": "is pressing a key", "scroll": "is scrolling", "screenshot": "is taking a picture"][name] ?? "is using this page")
        if ["navigate", "scroll"].contains(name) { tab.pointer = nil }
        // The panel stays as you left it: the chat shows a card, and you open the page when you want it.
        let finish = done
        let done: (ToolResult) -> Void = { r in snapshot(tab, for: s.id) { finish(r) } }
        let str = { (k: String) in (input[k] as? String) ?? "" }
        let settle = { (then: @escaping () -> Void) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { tab.whenLoaded(timeout: 10, then) }
        }
        switch name {
        case "navigate":
            let u = str("url")
            if u == "back" { tab.web.goBack() } else if u == "forward" { tab.web.goForward() } else { tab.open(u) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { tab.whenLoaded { summary(tab, chars: 1500, turn: turn) { done(ToolResult(text: $0)) } } }
        case "read_page":
            summary(tab, chars: 20000, turn: turn) { done(ToolResult(text: $0)) }
        case "find":
            js(tab, "return H.list(q).join('\\n')", ["q": str("query")]) { v, err in
                let t = v as? String ?? ""
                done(err != nil ? .fail(err!) : ToolResult(text: t.isEmpty ? "Nothing on the page matches “\(str("query"))”." : t))
            }
        case "click":
            js(tab, "const e = H.get(ref, text); if (!e) return null; e.scrollIntoView({block: 'center'}); e.focus && e.focus(); const b = e.getBoundingClientRect(), what = H.role(e) + ' \"' + H.label(e) + '\"'; e.click(); return [what, b.x + b.width / 2, b.y + b.height / 2];",
               ["ref": str("ref"), "text": str("text")]) { v, err in
                guard let what = point(v, on: tab) else { return done(.fail(err ?? "Nothing on the page matches that. Use read_page or find for refs.")) }
                settle { summary(tab, chars: 1200, turn: turn, afterAction: true) { done(ToolResult(text: "Clicked \(what).\n\n" + $0)) } }
            }
        case "type":
            js(tab, """
                const e = H.field(ref, label); if (!e) return null; e.focus();
                if (e.isContentEditable) { e.textContent = text; } else {
                  const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : e.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
                  Object.getOwnPropertyDescriptor(proto, 'value').set.call(e, text); }
                e.dispatchEvent(new Event('input', {bubbles: true})); e.dispatchEvent(new Event('change', {bubbles: true}));
                if (submit) { e.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true})); if (e.form) e.form.requestSubmit ? e.form.requestSubmit() : e.form.submit(); }
                const b = e.getBoundingClientRect();
                return [H.role(e) + ' "' + H.label(e) + '"', b.x + Math.min(b.width / 2, 120), b.y + b.height / 2];
                """, ["ref": str("ref"), "label": str("label"), "text": str("text"), "submit": input["submit"] as? Bool ?? false]) { v, err in
                guard let what = point(v, on: tab) else { return done(.fail(err ?? "No field to type into. Use read_page or find for refs.")) }
                settle { summary(tab, chars: 800, turn: turn, afterAction: true) { done(ToolResult(text: "Typed into \(what).\n\n" + $0)) } }
            }
        case "press_key":
            js(tab, """
                const e = document.activeElement || document.body;
                for (const t of ['keydown', 'keyup']) e.dispatchEvent(new KeyboardEvent(t, {key: key, bubbles: true}));
                if (key === 'Enter' && e.form) e.form.requestSubmit ? e.form.requestSubmit() : e.form.submit();
                if (key === 'Enter' && !e.form && e.click && e !== document.body) e.click();
                return true;
                """, ["key": str("key")]) { _, err in
                settle { summary(tab, chars: 800, turn: turn, afterAction: true) { done(err != nil ? .fail(err!) : ToolResult(text: "Pressed \(str("key")).\n\n" + $0)) } }
            }
        case "scroll":
            js(tab, "window.scrollBy(0, (dir === 'up' ? -1 : 1) * innerHeight * 0.8); return Math.round(scrollY)", ["dir": str("direction")]) { v, _ in
                done(ToolResult(text: "Scrolled \(str("direction")). Now \(v as? Int ?? 0)px from the top."))
            }
        case "screenshot":
            tab.web.takeSnapshot(with: nil) { img, err in
                guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { return done(.fail(err?.localizedDescription ?? "Couldn't take a screenshot.")) }
                done(ToolResult(text: "Screenshot of \(tab.url)", image: png))
            }
        default:
            done(.fail("Unknown browser tool \(name)."))
        }
    }
}

// MARK: The pane

struct BrowserPane: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @FocusState private var editingAddress: Bool

    var body: some View {
        let tab = Browser.tab(for: session)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                icon("chevron.left", on: tab.canBack, help: "Back") { tab.web.goBack() }
                icon("chevron.right", on: tab.canForward, help: "Forward") { tab.web.goForward() }
                icon(tab.loading ? "xmark" : "arrow.clockwise", on: true, help: tab.loading ? "Stop loading" : "Reload") { if tab.loading { tab.web.stopLoading() } else { tab.web.reload() } }
                TextField("Address or search", text: Binding(get: { tab.addressDraft ?? tab.url },
                        set: { tab.addressDraft = $0 })).focused($editingAddress)
                    .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border))
                    .onSubmit {
                        if let value = tab.addressDraft { tab.open(value) }
                        tab.addressDraft = nil
                        editingAddress = false
                    }
                    .onExitCommand { tab.addressDraft = nil; editingAddress = false }
                icon("arrow.up.right.square", on: !tab.url.isEmpty, help: "Open in your browser") { if let u = URL(string: tab.url) { NSWorkspace.shared.open(u) } }
            }
            .padding(.horizontal, 12).frame(height: 44)
            Rectangle().fill(Palette.border).frame(height: 1)
            // While a model uses the page: who, what it's doing, and a way to take it back.
            if let who = tab.driver {
                HStack(spacing: 8) {
                    Spinner(tint: session.provider.tint)
                    ModelName(name: who, provider: session.provider)
                    Text(tab.doing).font(Fonts.panel).foregroundStyle(Palette.reading).lineLimit(1)
                    Spacer(minLength: 8)
                    SecondaryButton(label: "Take over", icon: "hand.raised") { model.stop(session) }
                        .help("Stops \(who) so you can use the page")
                }
                .padding(.leading, 14).padding(.trailing, 8).frame(height: 44)
                .background(session.provider.soft)
                .transition(.opacity)
            }
            ZStack(alignment: .bottom) {
                if tab.url.isEmpty && !tab.loading {
                    VStack(spacing: 8) {
                        Text("Nothing open").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                        Text("Type an address above, or ask a model to open a page. It uses this same page, so you see what it does.")
                            .font(Fonts.small).foregroundStyle(Palette.text2).multilineTextAlignment(.center)
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                WebHost(web: tab.web).opacity(tab.url.isEmpty && !tab.loading ? 0 : 1)
            }
            .overlay(alignment: .topLeading) {
                if let who = tab.driver, let p = tab.pointer {
                    VStack(alignment: .leading, spacing: 0) {
                        Image(systemName: "cursorarrow").font(.system(size: 16)).foregroundStyle(session.provider.tint)
                        Text(who).font(Fonts.smallStrong).foregroundStyle(session.provider.tint)
                            .padding(.horizontal, 8).frame(height: 20)
                            .background(session.provider.soft, in: RoundedRectangle(cornerRadius: 6)).padding(.leading, 10)
                    }
                    .offset(x: p.x, y: p.y).allowsHitTesting(false)
                    .animation(Motion.settle, value: p)
                }
            }
            .clipped()
            .overlay { if tab.driver != nil { Rectangle().strokeBorder(session.provider.tint, lineWidth: 2).allowsHitTesting(false) } }
        }
        .animation(Motion.settle, value: tab.driver)
    }

    private func icon(_ name: String, on: Bool, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12, weight: .medium)).foregroundStyle(on ? Palette.text2 : Palette.text3.opacity(0.5))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!on).help(help)
    }
}

/// Shows a view that lives on between appearances (a page, a terminal): borrowed while shown, parked after.
struct WebHost: NSViewRepresentable {
    let web: NSView
    func makeNSView(context: Context) -> NSView { let v = NSView(); attach(v); return v }
    func updateNSView(_ v: NSView, context: Context) { if web.superview !== v { attach(v) } }
    static func dismantleNSView(_ v: NSView, coordinator: ()) { if let w = v.subviews.first { Browser.park(w) } }
    private func attach(_ v: NSView) {
        v.subviews.forEach { $0.removeFromSuperview() }
        web.removeFromSuperview()
        web.frame = v.bounds
        web.autoresizingMask = [.width, .height]
        v.addSubview(web)
    }
}
