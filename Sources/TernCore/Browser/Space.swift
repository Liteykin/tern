import Foundation

package struct Space: Codable, Identifiable, Hashable, Sendable {
    package let id: String
    package var title: String
    package var icon: String
    /// Which of the interface's own colours it wears.
    package var tint: Int
    /// Colours the user mixed. They win over `tint`.
    package var custom: Theme?
    /// Spaces with the same profile share logins and favourites.
    package var profile: String
    package var pinned: [String]
    package var today: [String]
    package var selected: String?

    package init(
        id: String = UUID().uuidString, title: String, icon: String, tint: Int = 0, custom: Theme? = nil, profile: String = "default", pinned: [String] = [],
        today: [String] = []
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.tint = tint
        self.custom = custom
        self.profile = profile
        self.pinned = pinned
        self.today = today
    }
}

/// Two colours as 0xRRGGBB and a texture strength from 0 to 1.
package struct Theme: Codable, Hashable, Sendable {
    package var top: Int
    package var bottom: Int
    package var grain: Double

    package init(top: Int, bottom: Int, grain: Double = 0) {
        self.top = top
        self.bottom = bottom
        self.grain = grain
    }
    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(top: try c.decode(Int.self, forKey: .top), bottom: try c.decode(Int.self, forKey: .bottom), grain: try c.decode(.grain, or: 0))
    }
}

/// A list that can hold items.
package enum Place: Hashable, Sendable {
    case favorites(profile: String)
    case pinned(space: String)
    case today(space: String)
    case folder(String)
}

package struct Archived: Codable, Identifiable, Hashable, Sendable {
    package var item: Item
    /// What was inside an archived folder or split.
    package var inner: [Item] = []
    package var space: String
    package var at: Date
    /// True when it aged out rather than being closed by hand.
    package var auto: Bool
    package var id: String { item.id }
}

/// Extra CSS for one site, written by the user.
package struct SiteStyle: Codable, Hashable, Sendable {
    package var host: String
    package var css: String
    package var on: Bool

    package init(host: String, css: String, on: Bool) {
        self.host = host
        self.css = css
        self.on = on
    }
}

/// Sends links from other apps to a Space when their address contains `text`.
package struct LinkRule: Codable, Hashable, Sendable {
    package var text: String
    package var space: String

    package init(text: String, space: String) {
        self.text = text
        self.space = space
    }
}

/// A link that a self-filling folder should hold.
package struct Link: Hashable, Sendable {
    package var url: String
    package var title: String

    package init(url: String, title: String) {
        self.url = url
        self.title = title
    }
}
