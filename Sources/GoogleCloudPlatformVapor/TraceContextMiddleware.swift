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
import HTTPTypes
import NIOHTTP1
import Vapor

/// Reads distributed-tracing headers from the incoming request and
/// attaches generic trace metadata to `request.logger` under the
/// transport-neutral keys defined by `TraceContext.MetadataKey`:
///
///   - `trace.id`      — 32-hex trace id from `traceparent` or `X-Cloud-Trace-Context`
///   - `trace.span_id` — 16-hex span id (decimal span ids are normalised)
///   - `trace.sampled` — sampling flag when the upstream signalled one
///
/// The `LogHandler` decides how to render those keys on the wire — a
/// GCP-shaped handler renames them to `logging.googleapis.com/trace`,
/// `…/spanId`, `…/trace_sampled` and applies the GCP project prefix;
/// other handlers can emit the generic keys as-is. This keeps the
/// middleware deployment-agnostic.
///
/// Should be registered *before* any logging middleware (or any handler
/// that logs) so the request-completion log line carries the trace
/// metadata. When no recognised header is present, the middleware is a
/// no-op and Vapor's framework-assigned `request-id` remains the only
/// correlation key.
public struct TraceContextMiddleware: AsyncMiddleware {
    public init() {}

    public func respond(
        to request: Request,
        chainingTo next: AsyncResponder
    ) async throws -> Response {
        guard let trace = TraceContext.extract(from: Self.traceFields(from: request.headers))
        else {
            return try await next.respond(to: request)
        }
        request.logger[metadataKey: TraceContext.MetadataKey.traceID] = .string(trace.traceID)
        if let spanHex = trace.spanIDHex {
            request.logger[metadataKey: TraceContext.MetadataKey.spanID] = .string(spanHex)
        }
        if let sampled = trace.sampled {
            request.logger[metadataKey: TraceContext.MetadataKey.sampled] =
                .stringConvertible(sampled)
        }
        return try await next.respond(to: request)
    }

    /// Builds an `HTTPFields` view containing only the trace headers
    /// `TraceContext.extract` looks at. Vapor still exposes
    /// `NIOHTTP1.HTTPHeaders`, so we project across the two collections
    /// without round-tripping the full header set.
    private static func traceFields(from headers: HTTPHeaders) -> HTTPFields {
        var fields = HTTPFields()
        if let value = headers.first(name: TraceContext.traceparentHeader.canonicalName) {
            fields[TraceContext.traceparentHeader] = value
        }
        if let value = headers.first(name: TraceContext.xCloudTraceHeader.canonicalName) {
            fields[TraceContext.xCloudTraceHeader] = value
        }
        return fields
    }
}
