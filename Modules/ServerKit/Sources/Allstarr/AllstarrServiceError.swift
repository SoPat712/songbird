import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Errors from the allstarr client API, independent of generated response types.
public enum AllstarrServiceError: Error, Equatable, Sendable {
    case notFound
    case conflict
    case unavailable
    case invalidRequest(String)
    case server(statusCode: Int, code: String?, message: String?)
}

struct AllstarrErrorBody: Decodable {
    let code: String
    let error: String
}

extension AllstarrServiceError {
    static func response(status: Int, data: Data) -> AllstarrServiceError {
        let body = try? JSONDecoder().decode(AllstarrErrorBody.self, from: data)
        switch status {
        case 404: return .notFound
        case 409: return .conflict
        case 503: return .unavailable
        default: return .server(statusCode: status, code: body?.code, message: body?.error)
        }
    }
}

struct AllstarrErrorMiddleware: ClientMiddleware {
    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, body) = try await next(request, body, baseURL)
        guard response.status.code >= 400 else { return (response, body) }
        let data = if let body { (try? await Data(collecting: body, upTo: 64 * 1024)) ?? Data() } else { Data() }
        throw AllstarrServiceError.response(status: response.status.code, data: data)
    }
}
