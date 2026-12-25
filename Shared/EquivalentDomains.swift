import Foundation
import VaultwardenAPI

/// Sites that share sign-ins — the server's equivalent domains (yours, plus Bitwarden's global list unless you turned
/// a group off): a login saved for google.com also fills on youtube.com.
struct EquivalentDomains: Sendable {
    /// Each group's domains, lowercased.
    let groups: [Set<String>]

    static let none = EquivalentDomains(groups: [])

    init(groups: [Set<String>]) { self.groups = groups }

    /// Directly from the already-decoded `SyncResponse.Domains` (avoids re-parsing the sync payload).
    init(domains: SyncResponse.Domains?) {
        guard let domains else { self.init(groups: []); return }
        var groups: [Set<String>] = []
        for group in domains.equivalentDomains ?? [] {
            groups.append(Set(group.map { $0.lowercased() }))
        }
        for global in domains.globalEquivalentDomains ?? [] {
            guard global.excluded != true, let list = global.domains else { continue }
            groups.append(Set(list.map { $0.lowercased() }))
        }
        self.init(groups: groups.filter { $0.count > 1 })
    }

    /// From a sync payload (`domains`: `equivalentDomains` and `globalEquivalentDomains`, excluded ones skipped).
    init(syncData: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: syncData) as? [String: Any] else { self.init(groups: []); return }
        func value(_ dict: [String: Any], _ key: String) -> Any? { dict[key] ?? dict[key.prefix(1).uppercased() + key.dropFirst()] }
        guard let domains = value(root, "domains") as? [String: Any] else { self.init(groups: []); return }
        var groups: [Set<String>] = []
        for group in value(domains, "equivalentDomains") as? [[String]] ?? [] {
            groups.append(Set(group.map { $0.lowercased() }))
        }
        for global in value(domains, "globalEquivalentDomains") as? [[String: Any]] ?? [] {
            guard (value(global, "excluded") as? Bool) != true, let list = value(global, "domains") as? [String] else { continue }
            groups.append(Set(list.map { $0.lowercased() }))
        }
        self.init(groups: groups.filter { $0.count > 1 })
    }

    /// `host` itself or a subdomain of `domain`.
    static func within(_ host: String, _ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }

    /// Every domain that shares sign-ins with `host` (including the one it falls under).
    func related(to host: String) -> Set<String> {
        let host = host.lowercased()
        return groups.filter { $0.contains { Self.within(host, $0) } }.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    /// Whether a login saved for `itemHost` belongs on `site`: the same site or a subdomain either way, or two
    /// domains in one group.
    func matches(itemHost: String, site: String) -> Bool {
        let a = itemHost.lowercased(), b = site.lowercased()
        if Self.within(a, b) || Self.within(b, a) { return true }
        return groups.contains { group in group.contains { Self.within(a, $0) } && group.contains { Self.within(b, $0) } }
    }

    /// Whether `item` belongs on `site` (see `matcher`).
    func matches(_ item: VaultItem, site: String, page: URL? = nil) -> Bool { matcher(for: site, page: page)(item) }

    /// Which items belong on `site`, by each website's match detection. The default takes the same base domain and the
    /// sites that share sign-ins (no transitivity). `page` is the full address when the caller knows it; without it,
    /// Starts with and Exact compare the host, and a regular expression matches nothing.
    func matcher(for site: String, page: URL? = nil) -> (VaultItem) -> Bool {
        let b = site.lowercased()
        let related = related(to: b)
        let base = PublicSuffix.baseDomain(of: b)
        func domainMatches(_ a: String) -> Bool {
            if Self.within(a, b) || Self.within(b, a) || related.contains(where: { Self.within(a, $0) }) { return true }
            guard let base else { return false }
            return Self.within(a, base) && PublicSuffix.baseDomain(of: a) == base
        }
        return { item in
            guard !item.uriMatches.isEmpty else { return item.hosts.contains(where: domainMatches) }
            return item.websites.contains { website in
                let match = item.uriMatches[website] ?? .domain
                if match == .never { return false }
                if match == .regularExpression {
                    guard let page = page?.absoluteString else { return false }
                    return page.range(of: website, options: [.regularExpression, .caseInsensitive]) != nil
                }
                guard let url = VaultItem.websiteURL(website), let host = url.host()?.lowercased() else { return false }
                if match == .domain { return domainMatches(host) }
                guard host == b else { return false }
                guard let page else { return true }
                return switch match {
                case .host: Self.port(url) == Self.port(page) || !website.contains("://") && url.port == nil
                case .startsWith: page.absoluteString.hasPrefix(url.absoluteString)
                default: Self.address(url) == Self.address(page)
                }
            }
        }
    }

    private static func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443) }

    /// Browsers report https://example.com as https://example.com/.
    private static func address(_ url: URL) -> String {
        url.absoluteString + (url.path().isEmpty && url.query() == nil && url.fragment() == nil ? "/" : "")
    }
}
