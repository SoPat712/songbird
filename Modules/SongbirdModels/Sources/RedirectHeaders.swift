import Foundation

/// What a redirect may carry to another host. An account's `Authorization` and the listener's own headers were
/// entered for one server; URLSession copies a request's headers onto the request it follows a redirect with,
/// wherever that leads, so a redirect that leaves the server's host has them taken off first.
public enum RedirectHeaders {
    /// Whether two addresses are at the same host, whatever its letter case, port or path.
    public static func isSameHost(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = host(lhs), let right = host(rhs) else { return false }
        return left == right
    }

    /// The request to follow a redirect with: `redirect` as it is while it stays at the host of `origin`, the
    /// address the request was first made to, and without `Authorization` and the headers in `names` once it goes
    /// to another host. An origin that isn't known counts as another host.
    public static func request(
        _ redirect: URLRequest, from origin: URL?, withholding names: some Sequence<String>
    ) -> URLRequest {
        if let origin, let target = redirect.url, isSameHost(origin, target) { return redirect }
        var request = redirect
        for name in ["Authorization"] + Array(names) where request.value(forHTTPHeaderField: name) != nil {
            request.setValue(nil, forHTTPHeaderField: name)
        }
        return request
    }

    private static func host(_ url: URL) -> String? {
        guard var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }
}
