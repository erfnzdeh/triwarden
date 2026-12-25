import Foundation
import VaultwardenAPI

/// Match detection in words. Nil is the default. The names are Bitwarden's, so they are recognized; the explanations
/// say what each one does.
extension URIMatch {
    static func title(_ match: URIMatch?) -> String {
        switch match {
        case nil: String(localized: "Default")
        case .domain: String(localized: "Base domain")
        case .host: String(localized: "Host")
        case .startsWith: String(localized: "Starts with")
        case .exact: String(localized: "Exact")
        case .regularExpression: String(localized: "Regular expression")
        case .never: String(localized: "Never")
        }
    }

    static func explanation(_ match: URIMatch?) -> String {
        switch match {
        case nil, .domain: String(localized: "Offered on the whole domain, for example www and login")
        case .host: String(localized: "Offered on this host only")
        case .startsWith: String(localized: "Offered on addresses that begin with this one")
        case .exact: String(localized: "Offered on exactly this address")
        case .regularExpression: String(localized: "Offered on addresses that match this pattern")
        case .never: String(localized: "Never offered for this website")
        }
    }
}
