import Foundation
import SongbirdModels

/// One allstarr GET to perform inside an authenticated batch.
public struct AllstarrBatchRequest: Encodable, Sendable {
    public let id: String
    public let path: String

    /// Keeps the caller's correlation id separate from the resource path.
    public init(id: String, path: String) {
        self.id = id
        self.path = path
    }
}

/// Independent answers keyed by the request's correlation id.
public struct AllstarrBatchResponse: Decodable, Sendable {
    public let responses: [String: Part]

    /// A failed or malformed part does not discard its successful siblings.
    public struct Part: Decodable, Sendable {
        public let status: Int
        public let etag: String?
        let body: BatchJSON

        private enum CodingKeys: String, CodingKey { case status, etag, body }

        /// A not-modified part may omit its body.
        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            status = try fields.decode(Int.self, forKey: .status)
            etag = try fields.decodeIfPresent(String.self, forKey: .etag)
            body = try fields.decodeIfPresent(BatchJSON.self, forKey: .body) ?? .null
        }

        /// Decodes just this part, leaving other parts usable if its body is malformed.
        public func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
            try body.decode(type)
        }
    }

    private enum CodingKeys: String, CodingKey { case responses }

    /// Skips malformed parts while requiring a valid batch envelope.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let values = try fields.decode([String: LossyPart].self, forKey: .responses)
        responses = values.compactMapValues(\.value)
    }

    private struct LossyPart: Decodable {
        let value: Part?
        init(from decoder: any Decoder) { value = try? Part(from: decoder) }
    }
}

extension AllstarrService {
    /// Runs supported allstarr reads together; a missing endpoint returns nil for individual fallbacks.
    public func batch(
        _ requests: [AllstarrBatchRequest], session: URLSession = .api
    ) async throws -> AllstarrBatchResponse? {
        guard supports(.tracks), supports(.batch) else { return nil }
        guard (1...20).contains(requests.count), Set(requests.map(\.id)).count == requests.count,
            requests.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 64 && $0.path.hasPrefix("/allstarr/v1/") })
        else {
            throw AllstarrServiceError.invalidRequest("A batch requires 1–20 distinct allstarr reads.")
        }
        struct Body: Encodable { let requests: [AllstarrBatchRequest] }
        var request = URLRequest(url: try connection.url(path: ["allstarr", "v1", "batch"], query: []))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpBody = try JSONEncoder().encode(Body(requests: requests))
        for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try Task.checkCancellation()
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch response.statusCode {
        case 200: return try JSONDecoder().decode(AllstarrBatchResponse.self, from: data)
        case 404: return nil
        default: throw AllstarrServiceError.response(status: response.statusCode, data: data)
        }
    }
}

/// Preserves each body independently, including unknown fields, for ETag reuse and tolerant view decoding.
indirect enum BatchJSON: Codable, Sendable {
    case object([String: BatchJSON])
    case array([BatchJSON])
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let object = try? value.decode([String: BatchJSON].self) {
            self = .object(object)
        } else if let array = try? value.decode([BatchJSON].self) {
            self = .array(array)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let integer = try? value.decode(Int64.self) {
            self = .integer(integer)
        } else {
            self = .number(try value.decode(Double.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .object(let object): try value.encode(object)
        case .array(let array): try value.encode(array)
        case .string(let string): try value.encode(string)
        case .integer(let integer): try value.encode(integer)
        case .number(let number): try value.encode(number)
        case .bool(let bool): try value.encode(bool)
        case .null: try value.encodeNil()
        }
    }

    subscript(_ key: String) -> BatchJSON? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        return try decoder.decode(type, from: JSONEncoder().encode(self))
    }
}
