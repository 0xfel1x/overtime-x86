import Foundation

/// The result of `ot-sdk status --json` (lib/doctor.sh). The scripts decide the state
/// of Overtime's changes; the app shows what they report, so the window and the
/// command line always agree. tests/state decodes the scripts' output with this type.
struct Diagnosis: Decodable, Equatable {
    enum State: String, Decodable {
        case active, disabled, degraded, broken, busy

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = State(rawValue: raw) ?? .broken
        }
    }

    struct Check: Decodable, Equatable, Identifiable {
        enum Status: String, Decodable {
            case ok, warn, fail, info

            init(from decoder: Decoder) throws {
                let raw = try decoder.singleValueContainer().decode(String.self)
                self = Status(rawValue: raw) ?? .info
            }
        }

        let id: String
        let status: Status
        let title: String
        let detail: String
        let action: String
    }

    struct Xcode: Decodable, Equatable {
        let path: String
        let version: String
        let build: String
    }

    struct SDK: Decodable, Equatable {
        let version: String
        let canonical: String
        let set: String
        let previousSet: String
        let platforms: [String]
    }

    struct Toolchain: Decodable, Equatable {
        let version: String
        let toolchain: String
    }

    struct Verify: Decodable, Equatable {
        let time: String
        let result: String
        let sdk: String
        let xcode: String
        let detail: String

        var passed: Bool { result == "passed" }
        var date: Date? { ISO8601DateFormatter().date(from: time) }
    }

    let schema: Int
    let state: State
    let summary: String
    let setUp: Bool
    let linked: Bool
    let xcode: Xcode
    let sdk: SDK
    let swift: Toolchain
    let checks: [Check]
    let lastVerify: Verify?

    /// Checks that need attention, most serious first.
    var problems: [Check] {
        checks.filter { $0.status == .fail } + checks.filter { $0.status == .warn }
    }

    /// "Xcode 26.3 + macOS SDK 27.2", the combination Overtime works with.
    var combination: String {
        let xcodeText = xcode.version.isEmpty ? "Xcode" : "Xcode \(xcode.version)"
        return sdk.version.isEmpty ? xcodeText : "\(xcodeText) + macOS SDK \(sdk.version)"
    }

    static func decode(_ data: Data) -> Diagnosis? {
        try? JSONDecoder().decode(Diagnosis.self, from: data)
    }
}
