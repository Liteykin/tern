import Foundation

/// Something that did not work, in words for whoever asked for it.
nonisolated struct Oops: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
