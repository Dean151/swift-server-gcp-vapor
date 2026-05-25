//
//  MIT License
//
//  Copyright (c) 2026 Thomas Durand
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import GoogleCloudPlatform
import Logging
import NIOHTTP1
import Testing
import Vapor

@testable import GoogleCloudPlatformVapor

@Suite("TraceContextMiddleware")
struct TraceContextMiddlewareTests {
    /// Captures the logger from the request the middleware hands to the
    /// downstream responder. Wrapped in a class so the non-Sendable
    /// closure can read/write across the async boundary without tripping
    /// Swift 6 isolation checks.
    private final class LoggerSink: @unchecked Sendable {
        var logger: Logger?
    }

    /// Minimal `AsyncResponder` that runs an arbitrary closure — Vapor
    /// doesn't ship a public closure-based responder, and pulling in the
    /// router just to wire the middleware up adds noise.
    private struct ClosureAsyncResponder: AsyncResponder {
        let closure: @Sendable (Request) async throws -> Response
        func respond(to request: Request) async throws -> Response {
            try await closure(request)
        }
    }

    /// Spins up a throwaway `Application` so we can construct a real
    /// `Vapor.Request`, exercises the middleware against the supplied
    /// headers, and returns the logger the downstream responder saw.
    @discardableResult
    private func runMiddleware(headers: HTTPHeaders) async throws -> Logger {
        let app = try await Application.make(.testing)
        let sink = LoggerSink()
        do {
            let request = Request(
                application: app,
                method: .GET,
                url: URI(path: "/"),
                headers: headers,
                on: app.eventLoopGroup.next()
            )
            let middleware = TraceContextMiddleware()
            _ = try await middleware.respond(
                to: request,
                chainingTo: ClosureAsyncResponder { req in
                    sink.logger = req.logger
                    return Response(status: .ok)
                }
            )
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
        // `next` is always called by this middleware — even on the no-op path.
        return sink.logger!
    }

    @Test("traceparent surfaces trace.id, trace.span_id and trace.sampled on the logger")
    func traceparentPopulatesMetadata() async throws {
        var headers = HTTPHeaders()
        headers.add(
            name: TraceContext.traceparentHeader.canonicalName,
            value: "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"
        )

        let logger = try await runMiddleware(headers: headers)

        #expect(
            logger[metadataKey: TraceContext.MetadataKey.traceID]
                == .string("0af7651916cd43dd8448eb211c80319c")
        )
        #expect(
            logger[metadataKey: TraceContext.MetadataKey.spanID]
                == .string("b7ad6b7169203331")
        )
        #expect(
            logger[metadataKey: TraceContext.MetadataKey.sampled]?.description == "true"
        )
    }

    @Test("Unsampled traceparent surfaces trace.sampled = false")
    func traceparentUnsampledMetadata() async throws {
        var headers = HTTPHeaders()
        headers.add(
            name: TraceContext.traceparentHeader.canonicalName,
            value: "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-00"
        )

        let logger = try await runMiddleware(headers: headers)

        #expect(
            logger[metadataKey: TraceContext.MetadataKey.sampled]?.description == "false"
        )
    }

    @Test("X-Cloud-Trace-Context normalises the decimal span id to 16-hex on the logger")
    func xCloudPopulatesMetadataWithHexSpan() async throws {
        var headers = HTTPHeaders()
        headers.add(
            name: TraceContext.xCloudTraceHeader.canonicalName,
            value: "105445aa7843bc8bf206b12000100000/1234;o=1"
        )

        let logger = try await runMiddleware(headers: headers)

        #expect(
            logger[metadataKey: TraceContext.MetadataKey.traceID]
                == .string("105445aa7843bc8bf206b12000100000")
        )
        // Decimal 1234 → 0x4d2, zero-padded to 16 hex chars.
        #expect(
            logger[metadataKey: TraceContext.MetadataKey.spanID]
                == .string("00000000000004d2")
        )
        #expect(
            logger[metadataKey: TraceContext.MetadataKey.sampled]?.description == "true"
        )
    }

    @Test("X-Cloud trace id alone leaves span and sampled metadata unset")
    func xCloudTraceIDOnlyOmitsSpanAndSampled() async throws {
        var headers = HTTPHeaders()
        headers.add(
            name: TraceContext.xCloudTraceHeader.canonicalName,
            value: "105445aa7843bc8bf206b12000100000"
        )

        let logger = try await runMiddleware(headers: headers)

        #expect(
            logger[metadataKey: TraceContext.MetadataKey.traceID]
                == .string("105445aa7843bc8bf206b12000100000")
        )
        #expect(logger[metadataKey: TraceContext.MetadataKey.spanID] == nil)
        #expect(logger[metadataKey: TraceContext.MetadataKey.sampled] == nil)
    }

    @Test("traceparent wins when both trace headers are present")
    func traceparentTakesPrecedenceOverXCloud() async throws {
        var headers = HTTPHeaders()
        headers.add(
            name: TraceContext.traceparentHeader.canonicalName,
            value: "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"
        )
        headers.add(
            name: TraceContext.xCloudTraceHeader.canonicalName,
            value: "105445aa7843bc8bf206b12000100000/1;o=0"
        )

        let logger = try await runMiddleware(headers: headers)

        #expect(
            logger[metadataKey: TraceContext.MetadataKey.traceID]
                == .string("0af7651916cd43dd8448eb211c80319c")
        )
        #expect(
            logger[metadataKey: TraceContext.MetadataKey.spanID]
                == .string("b7ad6b7169203331")
        )
    }

    @Test("Missing trace headers leave the logger untouched")
    func noTraceHeadersIsNoOp() async throws {
        let logger = try await runMiddleware(headers: HTTPHeaders())

        #expect(logger[metadataKey: TraceContext.MetadataKey.traceID] == nil)
        #expect(logger[metadataKey: TraceContext.MetadataKey.spanID] == nil)
        #expect(logger[metadataKey: TraceContext.MetadataKey.sampled] == nil)
    }

    @Test("Malformed traceparent with no fallback header is a no-op")
    func malformedTraceparentIsNoOp() async throws {
        var headers = HTTPHeaders()
        headers.add(
            name: TraceContext.traceparentHeader.canonicalName,
            value: "not-a-traceparent"
        )

        let logger = try await runMiddleware(headers: headers)

        #expect(logger[metadataKey: TraceContext.MetadataKey.traceID] == nil)
    }

    @Test("Middleware forwards the response returned by next unchanged")
    func nextResponseIsReturnedUnchanged() async throws {
        let app = try await Application.make(.testing)
        do {
            var headers = HTTPHeaders()
            headers.add(
                name: TraceContext.traceparentHeader.canonicalName,
                value: "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"
            )
            let request = Request(
                application: app,
                method: .GET,
                url: URI(path: "/"),
                headers: headers,
                on: app.eventLoopGroup.next()
            )
            let middleware = TraceContextMiddleware()

            let response = try await middleware.respond(
                to: request,
                chainingTo: ClosureAsyncResponder { _ in
                    let response = Response(status: .imATeapot)
                    response.headers.add(name: "X-Marker", value: "from-next")
                    return response
                }
            )

            #expect(response.status == .imATeapot)
            #expect(response.headers.first(name: "X-Marker") == "from-next")
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }
}
