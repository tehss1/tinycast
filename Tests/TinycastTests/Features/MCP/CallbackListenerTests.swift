import Foundation
import Testing

@testable import Tinycast

extension MCPSuite {
    /// Every test binds the fixed callback port, so each closes its listeners before the next.
    @MainActor
    @Suite("OAuth Callback", .serialized, .timeLimit(.minutes(1)))
    struct CallbackListenerTests {
        @Test func aSecondListenerCannotTakeTheOccupiedPort() async throws {
            let listener = MCPOAuthListener()
            try await listener.start(
                state: "expected", issuer: "https://auth.test", requiresIssuer: true, timeout: .seconds(10))
            let competing = MCPOAuthListener()
            await #expect(throws: (any Error).self) {
                try await competing.start(
                    state: "other", issuer: "https://auth.test", requiresIssuer: true, timeout: .seconds(2))
            }
            await competing.close()
            await listener.close()
        }

        /// A forged redirect must not spend the listener the browser's real one is still coming to.
        @Test func aWrongStateIsRefusedWithoutConsumingTheListener() async throws {
            let listener = MCPOAuthListener()
            try await listener.start(
                state: "expected", issuer: "https://auth.test", requiresIssuer: true, timeout: .seconds(10))

            let refused = try await callback("?state=wrong&code=c")
            #expect(refused.statusCode == 400)
            let accepted = try await callback("?state=expected&code=fixture-code&iss=https%3A%2F%2Fauth.test")
            #expect(accepted.statusCode == 200, "the browser receives the close-tab page")
            #expect(try await listener.code() == "fixture-code")
            await listener.close()
        }

        @Test func aListenerNobodyAnswersTimesOut() async throws {
            let listener = MCPOAuthListener()
            try await listener.start(
                state: "expected", issuer: "https://auth.test", requiresIssuer: false,
                timeout: .milliseconds(80))
            await #expect(throws: MCPOAuth.Failure.timedOut) { try await listener.code() }
            await listener.close()
        }

        @Test func cancellingReleasesTheWaiter() async throws {
            let listener = MCPOAuthListener()
            try await listener.start(state: "expected", issuer: "https://auth.test", requiresIssuer: false)
            listener.cancel()
            await #expect(throws: CancellationError.self) { try await listener.code() }
            await listener.close()
        }

        @Test func aCancelledSessionsCallbackCannotCompleteTheNextSignIn() async throws {
            let cancelledState = UUID().uuidString
            let cancelled = MCPOAuthListener()
            try await cancelled.start(
                state: cancelledState, issuer: "https://auth.test", requiresIssuer: false)
            await cancelled.close()

            let nextState = UUID().uuidString
            let next = MCPOAuthListener()
            try await next.start(state: nextState, issuer: "https://auth.test", requiresIssuer: false)
            let code = UUID().uuidString
            #expect(try await callback("?state=\(cancelledState)&code=\(code)").statusCode == 400)
            #expect(try await callback("?state=\(nextState)&code=\(code)").statusCode == 200)
            let received = try await next.code()
            #expect(received == code, "Only the callback for the current sign-in is accepted")
            await next.close()
        }

        /// The next sign-in binds the port as soon as `close()` returns, so it must already be free.
        @Test func closingReturnsOnlyOnceThePortIsFree() async throws {
            for _ in 0..<500 {
                let listener = MCPOAuthListener()
                try await listener.start(
                    state: "expected", issuer: "https://auth.test", requiresIssuer: false)
                await listener.close()
                try #require(bindCallbackPort() == 0, "close() returned while the port was still held")
            }
        }

        /// Binds and releases the port the way a new listener would, returning `errno` on failure.
        private func bindCallbackPort() -> Int32 {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(descriptor) }
            var reuse: Int32 = 1
            setsockopt(
                descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(4962).bigEndian
            address.sin_addr.s_addr = in_addr_t(0x7F00_0001).bigEndian
            let length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
            }
            return status == 0 ? 0 : errno
        }

        private func callback(_ query: String) async throws -> HTTPURLResponse {
            let url = try #require(URL(string: MCPOAuthListener.redirectURI + query))
            return try await MCPOAuthHTTP.send(URLRequest(url: url)).1
        }
    }
}
