import Foundation
import GooglyShared

/// Files Hermes made on its server, fetched through Keramik Hub's artifact API (`POST /artifacts`, `GET /artifacts/{id}`)
/// with the hub's usual authentication: Tailscale identity, or the hub key as a bearer header. Never in a URL.
struct HubArtifactsAPI {
    enum Failure: LocalizedError, Equatable {
        case notSetUp, unauthorized, forbidden(String), missing, unsupported(String), unreachable, failed(Int, String)
        var errorDescription: String? {
            switch self {
            case .notSetUp: return "Keramik Hub ist nicht eingerichtet (Einstellungen ▸ Hermes)."
            case .unauthorized: return "Keramik Hub hat den Zugriff abgelehnt (keine Berechtigung)."
            case .forbidden(let why): return "Diese Datei gibt Keramik Hub nicht frei: \(why)"
            case .missing: return "Die Audiodatei gibt es auf dem Hermes-Server nicht mehr."
            case .unsupported(let why): return "Diese Datei kann nicht übernommen werden: \(why)"
            case .unreachable: return "Keramik Hub ist gerade nicht erreichbar."
            case .failed(let code, let why): return "Keramik Hub antwortete \(code): \(why.prefix(160))"
            }
        }
    }

    var baseURL: String = HubSettings.url
    var key: String = HubSettings.key
    var session: URLSession = .shared

    private func request(_ path: String) throws -> URLRequest {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty, let url = URL(string: base + "/" + path), let scheme = url.scheme,
              ["https", "http"].contains(scheme), url.host != nil else { throw Failure.notSetUp }
        var request = URLRequest(url: url, timeoutInterval: 60)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw Failure.unreachable }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreachable }
        guard (200..<300).contains(http.statusCode) else {
            let why = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String ?? ""
            switch http.statusCode {
            case 401: throw Failure.unauthorized
            case 403: throw Failure.forbidden(why)
            case 404, 410: throw Failure.missing
            case 400, 413, 415: throw Failure.unsupported(why)
            default: throw Failure.failed(http.statusCode, why)
            }
        }
        return (data, http)
    }

    /// Asks the hub to share a file Hermes mentioned. The hub decides whether that file may be shared.
    func share(path: String) async throws -> ChatAttachment {
        var request = try request("artifacts")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["path": path])
        let (data, _) = try await send(request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (json["id"] as? String).flatMap(UUID.init(uuidString:)),
              let mime = json["mime"] as? String, mime.hasPrefix("audio/") else {
            throw Failure.unsupported("unerwartete Antwort")
        }
        let name = ((json["name"] as? String).map { ($0 as NSString).lastPathComponent } ?? "Audio").prefix(120)
        let size = json["size"] as? Int ?? 0
        return ChatAttachment(id: id, name: String(name), mime: mime, size: size, origin: .hermesHub)
    }

    /// The bytes of a shared artifact.
    func download(_ id: UUID) async throws -> Data {
        let request = try request("artifacts/\(id.uuidString.lowercased())")
        let (data, _) = try await send(request)
        guard !data.isEmpty, data.count <= ChatAttachment.maxBytes else { throw Failure.unsupported("leer oder größer als 10 MB") }
        return data
    }
}
