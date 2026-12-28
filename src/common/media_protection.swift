import AVFoundation
import Foundation
import os

enum MediaProtection {
    case unflagged, protected, protectedExtension, unknown

    static let unknownReason = "Cannot determine movpkg protection"

    func recordingSkipReason(musical: Bool) -> String? {
        if !musical { return "Not a music track" }
        if self.isProtected { return nil }
        if self == .unknown { return MediaProtection.unknownReason }
        return "Recording requires a positive DRM indication"
    }

    var isProtected: Bool { self == .protected || self == .protectedExtension }
}

// A playlist may reference a package more than once. Keep the result only for this run.
final class MediaProtectionResolver {
    private let probe: (URL) throws -> MediaProtection
    private var packages: [URL: MediaProtection] = [:]

    init(probe: @escaping (URL) throws -> MediaProtection = readPackageProtection) {
        self.probe = probe
    }

    func resolve(libraryProtected: Bool, location: URL?) throws -> MediaProtection {
        try cancellation.check()
        if libraryProtected { return .protected }
        guard let location else { return .unflagged }
        if location.pathExtension.lowercased() == "m4p" { return .protectedExtension }
        guard location.isFileURL else { return .unflagged }
        let source = location.resolvingSymlinksInPath().standardizedFileURL
        if source.pathExtension.lowercased() == "m4p" { return .protectedExtension }
        guard source.pathExtension.lowercased() == "movpkg" || location.pathExtension.lowercased() == "movpkg" else {
            return .unflagged
        }
        if let cached = packages[source] { return cached }
        let protection = try probe(source)
        packages[source] = protection
        return protection
    }
}

private func readPackageProtection(_ url: URL) throws -> MediaProtection {
    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey]),
          values.isDirectory == true, values.isReadable == true else { return .unknown }
    return try readAssetProtection(url)
}

func readAssetProtection(_ url: URL) throws -> MediaProtection {
    let asset = AVURLAsset(url: url, options: [
        AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidLocalReferenceToRemote.rawValue
    ])
    let result = OSAllocatedUnfairLock(initialState: MediaProtection.unknown)
    let finished = DispatchSemaphore(value: 0)
    let task = Task.detached {
        defer { finished.signal() }
        if let protected = try? await asset.load(.hasProtectedContent) {
            result.withLock { $0 = protected ? .protected : .unflagged }
        }
    }
    // The CLI's synchronous planning loop also handles terminal cancellation.
    let deadline = DispatchTime.now() + .seconds(10)
    defer { task.cancel(); asset.cancelLoading() }
    while finished.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
        try cancellation.check()
        if DispatchTime.now() >= deadline { return .unknown }
    }
    return result.withLock { $0 }
}
