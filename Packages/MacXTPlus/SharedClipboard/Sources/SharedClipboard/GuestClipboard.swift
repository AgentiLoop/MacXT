// The guest's clipboard as the Mac reaches it: the SharedClipboard program there keeps one
// connection open and waits. From CLEANROOM_SPEC.md, 3.
// Manual: none; the program and its messages are MacXT's own.

import Foundation
import os
import UserModeNetwork

/// Used from any thread.
public final class GuestClipboard: Sendable {
    public static let port: UInt16 = 3336
    static let greeting = Data("MacXTclp".utf8)

    private struct State {
        /// The program that said hello last. One from an earlier login has to end.
        var link: Link?
        /// What the guest is to have, until its program says that it has it: one from before the guest was
        /// started again never will. And how many are under way to the program.
        var offered: ClipboardContents?
        var underWay = 0
        var isAsked = false
        var receive: (@Sendable (ClipboardContents) -> Void)?
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init() {}

    /// Called with what was copied in the guest when it was asked for and is new.
    func onCopied(_ receive: @escaping @Sendable (ClipboardContents) -> Void) { state.withLockUnchecked { $0.receive = receive } }

    /// Puts something on the guest's pasteboard, now or when its program comes.
    func offer(_ contents: ClipboardContents) {
        state.withLockUnchecked { state in
            state.offered = contents
            guard let link = state.link else { return }
            state.underWay += 1
            link.send(Data("P".utf8) + contents.items)
        }
    }

    /// Asks what was copied. False: nobody is there to answer.
    @discardableResult func ask() -> Bool {
        state.withLockUnchecked { state in
            guard let link = state.link else { return false }
            if !state.isAsked { link.send(Data("G".utf8)) }
            state.isAsked = true
            return true
        }
    }

    /// Nothing that waits is to go over any more.
    func forget() { state.withLockUnchecked { $0.offered = nil } }

    fileprivate func opened(_ link: Link) {
        state.withLockUnchecked { state in
            state.link?.send(Data("Q".utf8))
            state.link?.close()
            (state.link, state.isAsked, state.underWay) = (link, false, 0)
            guard let offered = state.offered else { return }
            state.underWay = 1
            link.send(Data("P".utf8) + offered.items)
        }
    }

    fileprivate func closed(_ link: Link) {
        state.withLockUnchecked { if $0.link === link { ($0.link, $0.isAsked) = (nil, false) } }
    }

    fileprivate func taken(_ link: Link) {
        state.withLockUnchecked { state in
            guard state.link === link else { return }
            state.underWay -= 1
            if state.underWay <= 0 { state.offered = nil }
        }
    }

    fileprivate func answered(_ contents: ClipboardContents?, _ link: Link) {
        let receive: (@Sendable (ClipboardContents) -> Void)? = state.withLockUnchecked { state in
            guard state.link === link, state.isAsked else { return nil }
            state.isAsked = false
            return state.receive
        }
        if let contents, !contents.isEmpty { receive?(contents) }
    }

    /// One connection of the guest's.
    fileprivate final class Link: GuestService {
        private let clipboard: GuestClipboard
        private(set) var send: @Sendable (Data) -> Void = { _ in }, close: @Sendable () -> Void = {}
        private var messages = GuestMessages()

        init(_ clipboard: GuestClipboard) { self.clipboard = clipboard }

        func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
            (self.send, self.close) = (send, close)
            send(GuestClipboard.greeting)
        }

        func received(_ data: Data) {
            guard let said = try? messages.add(data) else {
                clipboard.closed(self)
                return close()
            }
            for message in said {
                switch message {
                case .hello: clipboard.opened(self)
                case .taken: clipboard.taken(self)
                case .nothingNew: clipboard.answered(nil, self)
                case let .copied(contents): clipboard.answered(contents, self)
                }
            }
        }

        func drained() {}
        func closed() { clipboard.closed(self) }
    }

    /// A service for one connection.
    func service() -> any GuestService { Link(self) }
}

public extension UserNetwork {
    func attach(_ clipboard: GuestClipboard) { addService(port: GuestClipboard.port) { clipboard.service() } }
}
