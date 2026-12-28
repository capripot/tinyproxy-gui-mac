import Foundation

/// Online status reporting through a StatusCake push test.
///
/// StatusCake marks a push test as down when it receives no push within the test's period,
/// so we push only after a check finds tinyproxy running. When tinyproxy stops,
/// the pushes stop and StatusCake reports it down. See
/// https://www.statuscake.com/kb/knowledge-base/what-is-push-monitoring/
package enum StatusCake {
    /// Returns the URL if it looks like a push URL: https, with the `PK` and `TestID` parameters.
    package static func validatedPushURL(_ string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              let items = components.queryItems,
              items.contains(where: { $0.name == "PK" && $0.value?.isEmpty == false }),
              items.contains(where: { $0.name == "TestID" && $0.value?.isEmpty == false })
        else { return nil }
        return components.url
    }

    /// Sends one push. StatusCake answers errors with a 4xx status and `{"error": "..."}`.
    package static func push(to url: URL) async throws {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct ErrorBody: Decodable { let error: String }
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            throw StatusCakeError.rejected(status: status, message: message)
        }
    }
}

package enum StatusCakeError: LocalizedError {
    case rejected(status: Int, message: String?)

    package var errorDescription: String? {
        switch self {
        case let .rejected(status, message?): "StatusCake: \(message) (HTTP \(status))"
        case let .rejected(status, nil): "StatusCake returned HTTP \(status)"
        }
    }
}
