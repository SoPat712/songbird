import CryptoKit
import Foundation
import Security
import Synchronization

/// A server's certificate as Songbird knows it: the SHA-256 of the leaf certificate's DER bytes, with the two facts
/// shown beside it. Only the fingerprint decides trust; the subject and the date are there for the listener to read.
public struct ServerCertificate: Sendable, Codable, Hashable {
    /// The SHA-256 of the certificate's DER bytes: 64 uppercase hex digits.
    public let fingerprint: String
    /// Who the certificate says it was issued to, or empty when that couldn't be read.
    public let subject: String
    /// When it expires, when that could be read.
    public let expires: Date?

    /// A certificate known by its fingerprint, in any usual spelling: letter case, colons and spaces don't
    /// matter. Nil when it isn't the 64 hex digits of a SHA-256.
    public init?(fingerprint: String, subject: String = "", expires: Date? = nil) {
        guard let fingerprint = Self.normalizedFingerprint(fingerprint) else { return nil }
        self.fingerprint = fingerprint
        self.subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        self.expires = expires
    }

    /// The certificate with these DER bytes.
    public init(der: Data, subject: String = "", expires: Date? = nil) {
        let digits = Array("0123456789ABCDEF".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: der) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0f)])
        }
        fingerprint = String(decoding: hex, as: UTF8.self)
        self.subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        self.expires = expires
    }

    /// What a server presented: its fingerprint, its subject summary and its last day.
    public init(_ certificate: SecCertificate) {
        self.init(
            der: SecCertificateCopyData(certificate) as Data,
            subject: (SecCertificateCopySubjectSummary(certificate) as String?) ?? "",
            expires: SecCertificateCopyNotValidAfterDate(certificate).map {
                Date(timeIntervalSinceReferenceDate: CFDateGetAbsoluteTime($0))
            }
        )
    }

    private enum CodingKeys: String, CodingKey {
        case fingerprint, subject, expires
    }

    /// Reads a saved certificate through the same check, so stored data can never pin something that isn't a
    /// fingerprint.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let saved = try values.decode(String.self, forKey: .fingerprint)
        guard let fingerprint = Self.normalizedFingerprint(saved) else {
            throw DecodingError.dataCorruptedError(
                forKey: .fingerprint, in: values, debugDescription: "Not a SHA-256 fingerprint"
            )
        }
        self.fingerprint = fingerprint
        subject = try values.decodeIfPresent(String.self, forKey: .subject) ?? ""
        expires = try values.decodeIfPresent(Date.self, forKey: .expires)
    }

    /// The fingerprint as people compare it: pairs of digits with spaces between, which wraps over several lines.
    public var groupedFingerprint: String {
        var pairs: [Substring] = []
        var rest = fingerprint[...]
        while !rest.isEmpty {
            pairs.append(rest.prefix(2))
            rest = rest.dropFirst(2)
        }
        return pairs.joined(separator: " ")
    }

    /// A fingerprint's 64 hex digits in uppercase, read past colons and spaces, or nil when `text` isn't one.
    public static func normalizedFingerprint(_ text: String) -> String? {
        var digits: [UInt8] = []
        digits.reserveCapacity(64)
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "F"):
                digits.append(byte)
            case UInt8(ascii: "a")...UInt8(ascii: "f"):
                digits.append(byte - 32)
            case UInt8(ascii: ":"), UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                continue
            default:
                return nil
            }
        }
        guard digits.count == 64 else { return nil }
        return String(decoding: digits, as: UTF8.self)
    }
}

/// The certificates a listener chose to trust, each for one host. Trust given at one address never reaches
/// another: a host has the certificate that was accepted for it, or none.
public struct ServerTrustPins: Sendable, Codable, Hashable, CustomStringConvertible {
    /// The trusted certificate of each host, the host written as `ServerTrust.hostKey` writes it.
    public private(set) var certificates: [String: ServerCertificate]

    public init() {
        certificates = [:]
    }

    /// One certificate trusted for one host; nothing when `host` isn't a host name.
    public init(host: String, certificate: ServerCertificate) {
        certificates = [:]
        trust(certificate, forHost: host)
    }

    /// Reads saved pins with their hosts written the one way they are looked up by.
    public init(from decoder: any Decoder) throws {
        certificates = [:]
        for (host, certificate) in try decoder.singleValueContainer().decode([String: ServerCertificate].self) {
            trust(certificate, forHost: host)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(certificates)
    }

    public var isEmpty: Bool { certificates.isEmpty }

    /// The hosts with a trusted certificate, in alphabetical order.
    public var hosts: [String] { certificates.keys.sorted() }

    /// The certificate trusted for `host`, whatever its letter case.
    public func certificate(forHost host: String) -> ServerCertificate? {
        ServerTrust.hostKey(host).flatMap { certificates[$0] }
    }

    /// Trusts `certificate` for `host` in place of any it had.
    public mutating func trust(_ certificate: ServerCertificate, forHost host: String) {
        guard let key = ServerTrust.hostKey(host) else { return }
        certificates[key] = certificate
    }

    /// Trusts no certificate for `host` any more.
    public mutating func stopTrusting(host: String) {
        guard let key = ServerTrust.hostKey(host) else { return }
        certificates[key] = nil
    }

    /// These pins with `other`'s over them: where both name a host, `other`'s certificate is the one kept.
    public func merging(_ other: ServerTrustPins) -> ServerTrustPins {
        var merged = self
        merged.certificates.merge(other.certificates) { _, theirs in theirs }
        return merged
    }

    /// The pins of the hosts these addresses are at, and no others.
    public func limited(to addresses: [URL]) -> ServerTrustPins {
        guard !certificates.isEmpty else { return self }
        let hosts = Set(addresses.compactMap { ServerTrust.hostKey(for: $0) })
        var limited = self
        limited.certificates = certificates.filter { hosts.contains($0.key) }
        return limited
    }

    /// A description that names no host.
    public var description: String { "ServerTrustPins(\(certificates.count))" }
}

/// Lets Songbird reach a server whose certificate iOS doesn't trust, such as a self-signed one or one signed by a
/// private authority, once the listener has looked at that certificate and trusted it.
///
/// Trust is on first use and pinned: the listener accepts one certificate for one host, and from then on that host
/// is let through only while it presents the same certificate. Nothing is ever accepted for a host without a pin,
/// and a redirect to another host is that host's own question, since pins are kept by host.
///
/// One registry serves every session in the process, because iOS asks a session, not a request, whether to trust
/// a server. Whoever trusts something owns its pins: an account (by its id) for as long as it is signed in, or a
/// sign-in attempt until it ends. A host is let through while any owner trusts what it presents.
public final class ServerTrust: Sendable {
    /// The registry every session of the app asks.
    public static let shared = ServerTrust()

    /// What to tell iOS about a server-trust challenge.
    public enum Action: Sendable, Equatable {
        /// iOS decides as it would have without Songbird.
        case performDefaultHandling
        /// The server presented the certificate the listener trusted for it.
        case useCredential
        /// The server has a pin and presented another certificate, which iOS doesn't trust either.
        case cancel
    }

    /// The answer to one challenge and whether the certificate is kept to show the listener.
    public struct Verdict: Sendable, Equatable {
        public let action: Action
        /// True when the certificate was turned away, by iOS or by a pin: the screens show it afterwards, as
        /// the one to trust or as the one that replaced the trusted one.
        public let remembersCertificate: Bool

        public init(action: Action, remembersCertificate: Bool) {
            self.action = action
            self.remembersCertificate = remembersCertificate
        }
    }

    private struct State {
        var owners: [UUID: ServerTrustPins] = [:]
        /// The last certificate each host presented that neither iOS nor a pin vouched for.
        var untrusted: [String: ServerCertificate] = [:]
    }

    /// Hosts whose turned-away certificate is kept. Covers and redirects can lead to any number of hosts.
    private static let untrustedLimit = 32

    private let state = Mutex(State())

    public init() {}

    /// A host as trust is kept by it: in lowercase, without the brackets of an IPv6 address or a trailing dot. The
    /// port plays no part, as in `RedirectHeaders.isSameHost`.
    public static func hostKey(_ host: String) -> String? {
        var key = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasPrefix("["), key.hasSuffix("]") { key = String(key.dropFirst().dropLast()) }
        if key.hasSuffix(".") { key.removeLast() }
        return key.isEmpty ? nil : key
    }

    /// The host an address is at, as trust is kept by it.
    public static func hostKey(for address: URL) -> String? {
        address.host(percentEncoded: false).flatMap { hostKey($0) }
    }

    /// Replaces what `owner` trusts. No pins at all removes the owner.
    public func setPins(_ pins: ServerTrustPins, for owner: UUID) {
        state.withLock { $0.owners[owner] = pins.isEmpty ? nil : pins }
    }

    /// Forgets what `owner` trusted: its account signed out, or its sign-in attempt ended.
    public func removePins(for owner: UUID) {
        state.withLock { $0.owners[owner] = nil }
    }

    /// The fingerprints of the certificates trusted for `host`, by any owner.
    public func fingerprints(forHost host: String) -> Set<String> {
        guard let key = Self.hostKey(host) else { return [] }
        return state.withLock { state in
            Set(state.owners.values.compactMap { $0.certificates[key]?.fingerprint })
        }
    }

    /// The last certificate `host` presented that was turned away, until it presents one that is let through.
    public func untrustedCertificate(forHost host: String) -> ServerCertificate? {
        guard let key = Self.hostKey(host) else { return nil }
        return state.withLock { $0.untrusted[key] }
    }

    /// Forgets the certificate `host` was turned away with, before asking it again.
    public func forgetUntrustedCertificate(forHost host: String) {
        guard let key = Self.hostKey(host) else { return }
        state.withLock { $0.untrusted[key] = nil }
    }

    /// The decision itself, apart from iOS's types so it can be tested: what to answer when a host with these
    /// pinned fingerprints presents a certificate with this one. `systemTrusts` is only asked when no pin
    /// matches, since asking iOS can take a while.
    public static func verdict(
        pins: Set<String>, fingerprint: String?, systemTrusts: @autoclosure () -> Bool
    ) -> Verdict {
        if let fingerprint, pins.contains(fingerprint) {
            return Verdict(action: .useCredential, remembersCertificate: false)
        }
        // A server that moved to a certificate iOS trusts needs no pin any more, and one without a pin is iOS's to
        // judge either way.
        if systemTrusts() { return Verdict(action: .performDefaultHandling, remembersCertificate: false) }
        return Verdict(action: pins.isEmpty ? .performDefaultHandling : .cancel, remembersCertificate: true)
    }

    /// Decides for `host` presenting `certificate` and keeps what the screens need afterwards: the certificate
    /// when it was turned away, nothing once the host is let through.
    public func verdict(
        forHost host: String, presenting certificate: ServerCertificate?, systemTrusts: @autoclosure () -> Bool
    ) -> Verdict {
        guard let key = Self.hostKey(host) else {
            return Verdict(action: .performDefaultHandling, remembersCertificate: false)
        }
        let decision = Self.verdict(
            pins: fingerprints(forHost: key), fingerprint: certificate?.fingerprint, systemTrusts: systemTrusts()
        )
        state.withLock { state in
            guard decision.remembersCertificate else {
                state.untrusted[key] = nil
                return
            }
            guard let certificate else { return }
            if state.untrusted[key] == nil, state.untrusted.count >= Self.untrustedLimit,
                let other = state.untrusted.keys.first
            {
                state.untrusted[other] = nil
            }
            state.untrusted[key] = certificate
        }
        return decision
    }

    /// Answers one authentication challenge. Anything but a server's certificate is left to iOS.
    public func respond(
        to challenge: URLAuthenticationChallenge
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first.map { ServerCertificate($0) }
        let decision = verdict(
            forHost: space.host, presenting: leaf, systemTrusts: SecTrustEvaluateWithError(trust, nil)
        )
        switch decision.action {
        case .performDefaultHandling: return (.performDefaultHandling, nil)
        case .useCredential: return (.useCredential, URLCredential(trust: trust))
        case .cancel: return (.cancelAuthenticationChallenge, nil)
        }
    }

    /// Answers a session's or a task's challenge through its completion handler. A certificate is judged off the
    /// session's delegate queue: asking iOS for its own verdict can wait on the network, and that queue also
    /// delivers every other request's answers.
    public func answer(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let (disposition, credential) = self.respond(to: challenge)
            completionHandler(disposition, credential)
        }
    }
}

/// Puts `ServerTrust.shared` in front of a session's connections. It is the delegate of a session that needs no
/// other, and of a single request on a session that has none (`URLSession.shared`): iOS asks the session's
/// delegate about a server's certificate, and the request's own when the session's doesn't answer.
public final class ServerTrustDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    /// It keeps nothing of its own, so one serves every session.
    public static let shared = ServerTrustDelegate()

    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }
}
