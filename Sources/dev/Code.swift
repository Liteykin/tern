/// Looks after the code itself.
enum Code {
    private static let places = ["--parallel", "--recursive", "Package.swift", "Sources", "Tests"]

    static func check() async throws {
        try await Shell.run(["swift", "build", "--build-tests"])
        try await Shell.run(["swift", "format", "lint", "--strict"] + places)
    }

    static func format() async throws { try await Shell.run(["swift", "format", "--in-place"] + places) }
}
