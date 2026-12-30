import FoundationModels

// The forms in which the Mac's own model answers when code reads the answer.

@available(macOS 26, *)
@Generable nonisolated struct TabSubjects {
    @Guide(description: "Every tab once, in order") var tabs: [TabSubject]
}

@available(macOS 26, *)
@Generable nonisolated struct TabSubject {
    @Guide(description: "The number of the tab") var number: Int
    @Guide(description: "Its broad subject in one or two everyday words, such as Travel, Cooking, Programming, Shopping, Furniture, Health, Money, News, Mail")
    var subject: String
}

@available(macOS 26, *)
@Generable nonisolated struct Recollection {
    @Guide(
        description: "Words likely to be in the page's title or address: names, subjects, the site. Leave out words such as page, article, site, yesterday.",
        .maximumCount(6))
    var words: [String]
    @Guide(description: "Their own words that say when they saw it, copied exactly. Empty when they do not say when.") var said: String
    @Guide(
        description: "What those words mean", .anyOf(["nothing", "today", "yesterday", "in the last few days", "last week", "in the last month", "longer ago"]))
    var time: String
}
