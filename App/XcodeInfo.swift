import Foundation

/// What Overtime needs to know about one Xcode installation. Everything is read
/// from files inside the bundle; the Xcode itself is never launched or changed.
struct XcodeInfo: Equatable {
    let url: URL
    let version: String
    let sdkVersion: String
    let archs: [String]
    let hasIntelSwiftInterfaces: Bool
    /// True for an Xcode prepared by scripts/patch-xcode.sh (or a copy made by a
    /// version before 3.0) while the newer SDK is switched on in it: one of its SDK
    /// links points into Overtime's folder. Links to SDKs elsewhere are not Overtime's.
    let isPrepared: Bool

    var runsOnIntel: Bool { archs.contains("x86_64") }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

enum InspectError: LocalizedError {
    case xip(String)
    case notApp(String)
    case notXcode(String)
    case noSDK(String)
    case missing(String)

    var errorDescription: String? {
        switch self {
        case .xip(let name):
            return "“\(name)” is still packed. Double-click it in the Finder to unpack it, then drop the Xcode app that appears."
        case .notApp(let name):
            return "“\(name)” is not an app. Drop the Xcode apps themselves."
        case .notXcode(let name):
            return "“\(name)” is not Xcode."
        case .missing(let name):
            return "“\(name)” was not found. It may have been moved or deleted."
        case .noSDK(let name):
            return "“\(name)” contains no macOS SDK. It may be incomplete; unpack it again."
        }
    }
}

enum Inspector {
    private static let sdksPath = "Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs"
    /// Overtime's folder ($OT_HOME); SetupModel sets it.
    static var overtimeHome = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Developer/Overtime").path

    static func inspect(_ rawURL: URL) throws -> XcodeInfo {
        let url = rawURL.resolvingSymlinksInPath().standardizedFileURL
        let fileName = url.lastPathComponent
        guard FileManager.default.fileExists(atPath: url.path) else { throw InspectError.missing(fileName) }
        switch url.pathExtension.lowercased() {
        case "xip": throw InspectError.xip(fileName)
        case "app": break
        default: throw InspectError.notApp(fileName)
        }

        let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard plist?["CFBundleIdentifier"] as? String == "com.apple.dt.Xcode" else {
            throw InspectError.notXcode(fileName)
        }
        let version = plist?["CFBundleShortVersionString"] as? String ?? "?"

        let sdks = url.appendingPathComponent(sdksPath)
        let sdk = sdks.appendingPathComponent("MacOSX.sdk")
        let settings = NSDictionary(contentsOf: sdk.appendingPathComponent("SDKSettings.plist"))
        guard let sdkVersion = settings?["Version"] as? String else {
            throw InspectError.noSDK(fileName)
        }

        let fm = FileManager.default
        let interface = sdk.appendingPathComponent("usr/lib/swift/Swift.swiftmodule/x86_64-apple-macos.swiftinterface")
        // A prepared Xcode carries a symlink to an SDK in Overtime's folder.
        let entries = (try? fm.contentsOfDirectory(atPath: sdks.path)) ?? []
        let prepared = entries.contains { entry in
            let target = try? fm.destinationOfSymbolicLink(atPath: sdks.appendingPathComponent(entry).path)
            return target?.hasPrefix(overtimeHome + "/") ?? false
        }

        return XcodeInfo(
            url: url,
            version: version,
            sdkVersion: sdkVersion,
            archs: machOArchs(url.appendingPathComponent("Contents/MacOS/Xcode")),
            hasIntelSwiftInterfaces: fm.fileExists(atPath: interface.path),
            isPrepared: prepared
        )
    }

    /// CPU architectures of a Mach-O file, read from its header.
    static func machOArchs(_ url: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 4096)
        guard data.count >= 8 else { return [] }

        func be32(_ offset: Int) -> UInt32 {
            guard offset + 4 <= data.count else { return 0 }
            return data[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
        func name(_ cpuType: UInt32) -> String {
            switch cpuType {
            case 0x0100_0007: return "x86_64"
            case 0x0100_000C: return "arm64"
            case 0x0000_0007: return "i386"
            default: return String(format: "cpu-%08x", cpuType)
            }
        }

        switch be32(0) {
        case 0xCAFE_BABE, 0xCAFE_BABF:  // universal file, big-endian header
            let entrySize = be32(0) == 0xCAFE_BABE ? 20 : 32
            let count = Int(min(be32(4), 16))
            return (0..<count).map { name(be32(8 + $0 * entrySize)) }
        case 0xCFFA_EDFE:  // 64-bit Mach-O, little-endian
            return [name(be32(4).byteSwapped)]
        default:
            return []
        }
    }

    /// Xcode apps in the usual places, including ones Overtime prepared earlier.
    static func findInstalled() -> [XcodeInfo] {
        let fm = FileManager.default
        let folders = [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"),
        ]
        var found: [XcodeInfo] = []
        for folder in folders {
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension == "app" && item.lastPathComponent.hasPrefix("Xcode") {
                if let info = try? inspect(item) { found.append(info) }
            }
        }
        return found
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }
}

/// The newest Xcode that runs on Intel, for a given macOS.
///
/// Xcode 27 is Apple silicon only, so the list ends with 26.6. The entries for
/// macOS 15.6 and later are the ones Overtime is tested with; the older ones are
/// the last Xcode of each macOS and may need manual changes.
struct BaseXcode: Equatable {
    let version: String
    let minimumOS: OperatingSystemVersion
    /// Path of the download on Apple's developer site.
    let downloadPath: String
    let tested: Bool

    private init(_ version: String, os major: Int, _ minor: Int, _ file: String, tested: Bool) {
        self.version = version
        self.minimumOS = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
        self.downloadPath = "/Developer_Tools/Xcode_\(version)/\(file)"
        self.tested = tested
    }

    /// Newest first.
    static let all = [
        BaseXcode("26.6", os: 26, 2, "Xcode_26.6_Universal.xip", tested: true),   // Tahoe
        BaseXcode("26.3", os: 15, 6, "Xcode_26.3_Universal.xip", tested: true),   // Sequoia
        BaseXcode("16.2", os: 14, 5, "Xcode_16.2.xip", tested: false),            // Sonoma
        BaseXcode("15.2", os: 13, 5, "Xcode_15.2.xip", tested: false),            // Ventura
        BaseXcode("14.2", os: 12, 5, "Xcode_14.2.xip", tested: false),            // Monterey
    ]

    static func == (a: BaseXcode, b: BaseXcode) -> Bool { a.version == b.version }

    /// Newest entry whose macOS requirement the given system meets, or nil when
    /// the system is too old for all of them.
    static func recommended(for os: OperatingSystemVersion) -> BaseXcode? {
        all.first { entry in
            (os.majorVersion, os.minorVersion) >= (entry.minimumOS.majorVersion, entry.minimumOS.minorVersion)
        }
    }

    var downloadURL: URL {
        URL(string: "https://developer.apple.com/services-account/download?path=\(downloadPath)")!
    }

    var minimumOSText: String { "\(minimumOS.majorVersion).\(minimumOS.minorVersion)" }
}
