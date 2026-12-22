import Foundation

struct SteamWorkshopItem: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var author: String
    var description: String
    var imageURL: String
    var updatedAt: Int
    var appID: UInt32
    var gameName: String
    var tags: [String]
    var fileSize: Int64
    var pageURL: URL { URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)")! }
}

enum SteamWorkshopAPI {
    private static let detailsURL = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!

    static func details(ids: [String]) async throws -> [SteamWorkshopItem] {
        var results: [SteamWorkshopItem] = []
        for start in stride(from: 0, to: ids.count, by: 100) {
            let batch = Array(ids[start..<min(start + 100, ids.count)])
            guard !batch.isEmpty else { continue }
            var request = URLRequest(url: detailsURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 25
            request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            let body = "itemcount=\(batch.count)&" + batch.enumerated().map {
                "publishedfileids%5B\($0.offset)%5D=\($0.element)"
            }.joined(separator: "&")
            request.httpBody = body.data(using: .utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let details = (root["response"] as? [String: Any])?["publishedfiledetails"] as? [[String: Any]] else {
                throw WorkshopAPIError.invalidResponse
            }
            for item in details {
                guard (item["result"] as? Int) == 1,
                      let id = item["publishedfileid"] as? String else { continue }
                let app = (item["consumer_app_id"] as? Int).flatMap(UInt32.init) ??
                          (item["consumer_app_id"] as? String).flatMap(UInt32.init) ?? 0
                let tags = (item["tags"] as? [[String: Any]] ?? []).compactMap { $0["tag"] as? String }
                let bytes = (item["file_size"] as? String).flatMap(Int64.init) ??
                            (item["file_size"] as? Int).map(Int64.init) ?? 0
                results.append(SteamWorkshopItem(
                    id: id,
                    title: item["title"] as? String ?? "Workshop item \(id)",
                    author: "",
                    description: cleanHTML(item["description"] as? String ?? ""),
                    imageURL: item["preview_url"] as? String ?? "",
                    updatedAt: item["time_updated"] as? Int ?? 0,
                    appID: app,
                    gameName: "",
                    tags: tags,
                    fileSize: bytes
                ))
            }
        }
        return results
    }

    static func search(appID: UInt32, term: String, page: Int = 1, sort: WorkshopSort = .popular) async throws -> [SteamWorkshopItem] {
        var components = URLComponents(string: "https://steamcommunity.com/workshop/browse/")!
        components.queryItems = [
            URLQueryItem(name: "appid", value: String(appID)),
            URLQueryItem(name: "searchtext", value: term),
            URLQueryItem(name: "browsesort", value: sort.rawValue),
            URLQueryItem(name: "section", value: "readytouseitems"),
            URLQueryItem(name: "actualsort", value: sort.rawValue),
            URLQueryItem(name: "p", value: String(max(1, page)))
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 25
        request.setValue("Mozilla/5.0 Steam2ipa Workshop", forHTTPHeaderField: "User-Agent")
        request.setValue("birthtime=631152001; lastagecheckage=1-0-1990; wants_mature_content=1; Steam_Language=english", forHTTPHeaderField: "Cookie")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else { throw WorkshopAPIError.invalidResponse }
        let patterns = [
            #"data-publishedfileid=["']([0-9]+)["']"#,
            #"/sharedfiles/filedetails/\?id=([0-9]+)"#,
            #"sharedfiles/filedetails/\?id=([0-9]+)"#
        ]
        var ids: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                let id = ns.substring(with: match.range(at: 1))
                if !ids.contains(id) { ids.append(id) }
            }
            if !ids.isEmpty { break }
        }
        return try await details(ids: Array(ids.prefix(50)))
    }

    static func cleanHTML(_ value: String) -> String {
        var result = value
        for (pattern, replacement) in [
            ("(?i)<br\\s*/?>", "\n"),
            ("(?i)</p\\s*>", "\n\n"),
            ("(?i)<[^>]+>", "")
        ] {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return result
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum WorkshopSort: String, CaseIterable, Identifiable {
    case popular = "trend"
    case newest = "creationorder"
    case updated = "lastupdated"
    case mostSubscribed = "mostsubscribed"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .popular: "Popular"
        case .newest: "Newest"
        case .updated: "Recently Updated"
        case .mostSubscribed: "Most Subscribed"
        }
    }
}

enum WorkshopAPIError: LocalizedError {
    case invalidResponse
    var errorDescription: String? { "Steam Workshop did not return a usable response. Try again." }
}
