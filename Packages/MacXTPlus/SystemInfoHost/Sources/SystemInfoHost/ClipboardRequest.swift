// The port 3335 request grammar, separate from the service so it can be tested on its own:
//   "TIME\n"            host uptime
//   "COPY\n"            copy the host's report
//   "COPY <n>\n<bytes>" copy a guest report of exactly n bytes (1...maximumReport)
// Bytes may arrive in any number of pieces; anything else is rejected.
// From this module's CLEANROOM_SPEC.md, 2.3 and 3.2, which defines the protocol.
// Manual: none; the service and its requests are MacXT's own.

import Foundation

public enum ClipboardRequest: Equatable, Sendable {
    case time
    case copyHostReport
    case copyGuestReport(String)

    public static let maximumReport = 8192
    static let longestCommand = 15
    static let reportHeader = "MacXT System Info\n"

    /// What the bytes so far amount to.
    public enum Progress: Equatable, Sendable {
        case incomplete
        case complete(ClipboardRequest)
        case rejected
    }

    /// Collects one request from pieces of input.
    public struct Parser: Sendable {
        private var buffer = Data()
        private var payloadLength: Int?
        public private(set) var progress = Progress.incomplete

        public init() {}

        @discardableResult
        public mutating func feed(_ data: Data) -> Progress {
            guard progress == .incomplete else { return progress }
            guard data.count <= ClipboardRequest.maximumReport + 16 - buffer.count else { return reject() }
            buffer += data
            if payloadLength == nil {
                guard let newline = buffer.firstIndex(of: 10) else {
                    return buffer.count > ClipboardRequest.longestCommand ? reject() : .incomplete
                }
                guard let command = String(data: buffer[..<newline], encoding: .utf8) else { return reject() }
                let body = Data(buffer[buffer.index(after: newline)...])
                if command.hasPrefix("COPY ") {
                    let digits = command.dropFirst(5)
                    guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
                          let length = Int(digits), (1...ClipboardRequest.maximumReport).contains(length) else {
                        return reject()
                    }
                    payloadLength = length
                    buffer = body
                } else {
                    guard body.isEmpty else { return reject() }
                    switch command {
                    case "TIME": return complete(.time)
                    case "COPY": return complete(.copyHostReport)
                    default: return reject()
                    }
                }
            }
            guard let length = payloadLength else { return .incomplete }
            if buffer.count < length { return .incomplete }
            guard buffer.count == length, let text = String(data: buffer, encoding: .utf8),
                  text.hasPrefix(ClipboardRequest.reportHeader), !text.utf8.contains(0) else {
                return reject()
            }
            return complete(.copyGuestReport(text))
        }

        private mutating func reject() -> Progress {
            progress = .rejected
            return progress
        }

        private mutating func complete(_ request: ClipboardRequest) -> Progress {
            progress = .complete(request)
            return progress
        }
    }
}
