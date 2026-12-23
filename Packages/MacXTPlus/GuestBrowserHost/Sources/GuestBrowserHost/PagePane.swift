// A page shown over the guest's picture, where the guest's WebBrowser has it.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import WebKit

/// What shows the guest's screen on the Mac. Pages go into it, above the guest's picture.
@MainActor
public protocol PageGlass: NSView {
    /// Where the guest's screen is drawn, in the view's coordinates.
    var guestScreenRect: NSRect { get }
    /// Whether it shows a screen of this size now, and the NeXTdimension's (`deep`) or the CPU board's.
    func shows(width: Int, height: Int, deep: Bool) -> Bool
    /// A page came, went or moved.
    func pagesMoved()
    /// Whether a mouse button is held that was not pressed on a page: the guest may be moving a window.
    var dragsOutsidePages: Bool { get }
}

/// Where the guest's WebBrowser says its page is: message "L". In guest pixels from the top left.
struct PagePlace: Equatable {
    var screen: (width: Int, height: Int)
    var deep: Bool
    var origin: CGPoint
    /// Parts of the page that other windows are in front of, from the page's own top left.
    var covers: [CGRect]

    static func == (a: Self, b: Self) -> Bool {
        a.screen == b.screen && a.deep == b.deep && a.origin == b.origin && a.covers == b.covers
    }

    /// nil when the page is not to be shown.
    init?(_ m: [UInt8]) {
        guard m.count >= 12, m[1] != 0 else { return nil }
        func signed(_ at: Int) -> Int { Int(Int16(bitPattern: UInt16(m[at]) << 8 | UInt16(m[at + 1]))) }
        screen = (signed(3), signed(5))
        deep = m[2] != 0
        origin = CGPoint(x: signed(7), y: signed(9))
        covers = stride(from: 12, to: m.count - 7, by: 8).map {
            CGRect(x: signed($0), y: signed($0 + 2), width: signed($0 + 4), height: signed($0 + 6))
        }
    }

    /// What is left of a rectangle without some others.
    static func parts(of whole: CGRect, without covers: [CGRect]) -> [CGRect] {
        covers.reduce([whole]) { parts, cover in
            parts.flatMap { part -> [CGRect] in
                let hidden = part.intersection(cover)
                if hidden.isEmpty { return [part] }
                return [CGRect(x: part.minX, y: part.minY, width: part.width, height: hidden.minY - part.minY),
                        CGRect(x: part.minX, y: hidden.maxY, width: part.width, height: part.maxY - hidden.maxY),
                        CGRect(x: part.minX, y: hidden.minY, width: hidden.minX - part.minX, height: hidden.height),
                        CGRect(x: hidden.maxX, y: hidden.minY, width: part.maxX - hidden.maxX, height: hidden.height)].filter { !$0.isEmpty }
            }
        }
    }
}

/// The page's web view. The guest hands it what is meant for it; it takes no events by itself.
final class PageView: WKWebView {
    /// Keys handed to it. One the page has no use for comes back as an event of the application.
    private static let passedKeys = NSHashTable<NSEvent>(options: [.weakMemory, .objectPointerPersonality])
    static func hasPassed(_ event: NSEvent) -> Bool { passedKeys.contains(event) }

    func pass(key event: NSEvent) {
        Self.passedKeys.add(event)
        if event.type == .keyDown { super.keyDown(with: event) } else { super.keyUp(with: event) }
    }

    override func keyDown(with event: NSEvent) { if !Self.hasPassed(event) { nextResponder?.keyDown(with: event) } }
    override func keyUp(with event: NSEvent) { if !Self.hasPassed(event) { nextResponder?.keyUp(with: event) } }
    override func flagsChanged(with event: NSEvent) { nextResponder?.flagsChanged(with: event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    override func addTrackingArea(_ trackingArea: NSTrackingArea) {}    // or it would follow the Mac's pointer itself
}

/// A page in the glass, exactly where the guest's window has it, and only where nothing of
/// the guest's is in front of it there.
public final class PagePane: NSView {
    let web: WKWebView
    private let pageSize: () -> (width: Int, height: Int)
    private var place: PagePlace
    private(set) var inSight: [CGRect] = []          // in the page, in guest pixels
    private(set) var lastScroll = -Double.infinity
    /// While windows are dragged the guest's own picture of the page is seen: the page itself would
    /// always be a little behind its window.
    private(set) var isLifted = false
    private var landing: DispatchWorkItem?
    /// What the guest is given to say where a window it let go of has come to rest.
    static let landingTime = 0.15
    /// The window's title bar and tool bar, above the page.
    private static let handle = 60.0

    init(_ web: WKWebView, at place: PagePlace, pageSize: @escaping () -> (width: Int, height: Int)) {
        (self.web, self.place, self.pageSize) = (web, place, pageSize)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(web)
    }
    required init?(coder: NSCoder) { fatalError("PagePane is made in code") }

    private var glass: (any PageGlass)? { superview as? any PageGlass }

    /// The Mac's points to one guest pixel.
    var zoom: Double {
        guard let glass, place.screen.width > 0, glass.guestScreenRect.width > 0 else { return 1 }
        return glass.guestScreenRect.width / Double(place.screen.width)
    }

    func move(to place: PagePlace) {
        self.place = place
        if glass?.dragsOutsidePages == true { isLifted = true }
        if isLifted { land() }
        arrange()
    }

    /// The mouse is dragged from `point` in the glass, which is not on a page. By the window's title:
    /// the page gives way at once, before the guest has said that the window moved.
    public func dragged(from point: NSPoint) {
        let above = (point.y - frame.maxY) / zoom
        guard !isLifted, !inSight.isEmpty, point.x >= frame.minX, point.x <= frame.maxX, above >= 0, above <= Self.handle else { return }
        isLifted = true
        arrange()
    }

    /// The page comes back once no button is held and the window has rested for a moment.
    public func land() {
        landing?.cancel()
        guard isLifted else { return }
        let landing = DispatchWorkItem { [weak self] in
            guard let self, glass?.dragsOutsidePages != true else { return }     // letting go calls again
            isLifted = false
            arrange()
        }
        self.landing = landing
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.landingTime, execute: landing)
    }

    /// Also for when the glass has another size or shows another screen.
    public func arrange() {
        guard let glass else { return }
        let zoom = zoom, area = glass.guestScreenRect, page = pageSize()
        let whole = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        let screen = CGRect(x: -place.origin.x, y: -place.origin.y, width: CGFloat(place.screen.width), height: CGFloat(place.screen.height))
        inSight = !isLifted && glass.shows(width: place.screen.width, height: place.screen.height, deep: place.deep)
            ? PagePlace.parts(of: whole.intersection(screen), without: place.covers).filter { !$0.isEmpty } : []
        let size = NSSize(width: whole.width * zoom, height: whole.height * zoom)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = NSRect(x: area.minX + place.origin.x * zoom, y: area.maxY - place.origin.y * zoom - size.height, width: size.width, height: size.height)
        if abs(web.pageZoom - zoom) > 0.0005 { web.pageZoom = zoom }
        if web.frame != bounds { web.frame = bounds }
        if inSight == [whole] {
            layer?.mask = nil
        } else {
            let path = CGMutablePath()
            for part in inSight {
                path.addRect(CGRect(x: part.minX * zoom, y: size.height - part.maxY * zoom, width: part.width * zoom, height: part.height * zoom))
            }
            let mask = layer?.mask as? CAShapeLayer ?? CAShapeLayer()
            mask.path = path
            layer?.mask = mask
        }
        CATransaction.commit()
        glass.pagesMoved()
    }

    /// Whether the page itself is what is seen at a place in the glass.
    public func isSeen(at point: NSPoint) -> Bool {
        guard !isHiddenOrHasHiddenAncestor else { return false }
        let inPage = CGPoint(x: (point.x - frame.minX) / zoom, y: (frame.maxY - point.y) / zoom)
        return inSight.contains { $0.contains(inPage) }
    }

    /// Straight from the wheel or trackpad: NeXTSTEP has no event for them.
    public func scroll(_ event: NSEvent) {
        lastScroll = ProcessInfo.processInfo.systemUptime
        web.scrollWheel(with: event)
    }

    public var hasKeys: Bool { window != nil && window?.firstResponder === web }

    /// Whether this key was handed to a page, which had no use for it: nobody else's then.
    public static func isPages(_ event: NSEvent) -> Bool { PageView.hasPassed(event) }

    func close() {
        landing?.cancel()
        let glass = glass, window = window, hasKeys = hasKeys
        removeFromSuperview()
        if hasKeys { window?.makeFirstResponder(glass) }
        glass?.pagesMoved()
    }
}
