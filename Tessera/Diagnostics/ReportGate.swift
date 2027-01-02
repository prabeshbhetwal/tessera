import Foundation
import Synchronization

/// The only way out for reports, shut while they are off. Closing Sentry's SDK sends whatever is still waiting: right when
/// quitting, but not when someone has just turned reports off. Shut, every request fails here without reaching the network.
final class ReportGate: URLProtocol {
    private static let isShut = Mutex(true)

    static func setOpen(_ open: Bool) { isShut.withLock { $0 = !open } }

    /// Keeps no cookies or caches.
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReportGate.self] + (configuration.protocolClasses ?? [])
        return URLSession(configuration: configuration)
    }

    override static func canInit(with request: URLRequest) -> Bool { isShut.withLock { $0 } }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)) }
    override func stopLoading() {}
}
