import Foundation
import SwiftUI
import Testing

@testable import Tinycast

extension UpdatesSuite.UpdatesTests {
    @Test @MainActor func updateTokenRemovalWaitsForConfirmation() throws {
        let scratch = try ScratchDirectory()
        let storedMarker = scratch.url.appending(path: "stored")
        try Data().write(to: storedMarker)
        let removal = UpdateTokenRemoval(
            isTokenStored: { FileManager.default.fileExists(atPath: storedMarker.path) },
            removeToken: { try FileManager.default.removeItem(at: storedMarker) })
        let mounted = MountedView(
            Form { UpdateTokenRow(removal: removal) }
                .formStyle(.grouped)
                .environment(SettingsNavigationState(tab: .general)),
            height: 180)
        removal.refresh()
        try #require(removal.isStored)

        removal.request()
        #expect(removal.isConfirming)
        #expect(FileManager.default.fileExists(atPath: storedMarker.path))
        removal.answer(confirmed: false)
        #expect(!removal.isConfirming && removal.isStored)
        #expect(FileManager.default.fileExists(atPath: storedMarker.path))

        removal.request()
        removal.answer(confirmed: true)
        #expect(!removal.isConfirming && !removal.isStored)
        #expect(!FileManager.default.fileExists(atPath: storedMarker.path))
        mounted.render()
    }

    @Test func guardsReleaseTriggers() {
        let now = Date(timeIntervalSince1970: 1000)
        func accepts(
            repository: String = "tehss1/tinycast", channel: ReleaseChannel = .stable,
            path: String = "/Applications/Tinycast.app", enabled: Bool = true,
            inFlight: Bool = false, lastAttempt: Date? = nil
        ) -> Bool {
            ReleaseUpdatePolicy.accepts(
                repository: repository, channel: channel, bundlePath: path, enabled: enabled,
                inFlight: inFlight, now: now, lastAttempt: lastAttempt)
        }
        #expect(accepts(), "fork installed release accepts trigger")
        #expect(!accepts(repository: "abue-ammar/tinycast"), "upstream ignores trigger")
        #expect(!accepts(channel: .development), "Dev ignores trigger")
        #expect(!accepts(channel: .beta), "beta ignores trigger")
        #expect(!accepts(path: "/tmp/Tinycast.app"), "other copies ignore trigger")
        #expect(!accepts(enabled: false), "opt out ignores trigger")
        #expect(!accepts(inFlight: true), "duplicate trigger ignored")
        #expect(!accepts(lastAttempt: now), "burst throttled")
        #expect(accepts(lastAttempt: now.addingTimeInterval(-60)), "later check allowed")
        func canInstall(
            running: AppVersion? = AppVersion("0.12.1-composer.23"),
            candidate: AppVersion? = AppVersion("0.12.1-composer.24"),
            activity: UpdateActivity = UpdateActivity(), busy: Bool = false, visible: Bool = false
        ) -> Bool {
            ReleaseUpdatePolicy.canInstall(
                running: running, candidate: candidate, activity: activity,
                quickActionBusy: busy, hasVisibleWindows: visible)
        }
        #expect(canInstall(), "newer release while idle")
        #expect(!canInstall(running: nil), "unknown running version refused")
        #expect(!canInstall(candidate: nil), "unknown candidate refused")
        #expect(!canInstall(candidate: AppVersion("0.12.1-composer.23")), "equal refused")
        #expect(!canInstall(candidate: AppVersion("0.12.1-composer.22")), "older refused")
        #expect(!canInstall(busy: true), "generation delivery and pending save defer")
        #expect(!canInstall(visible: true), "Composer Quick Action and other windows defer")
        let activities = [
            UpdateActivity(isExpandingSnippet: true),
            UpdateActivity(isUninstalling: true), UpdateActivity(isRecordingHotKey: true),
            UpdateActivity(isShowingDialog: true), UpdateActivity(isPaletteVisible: true)
        ]
        for activity in activities {
            #expect(!canInstall(activity: activity), "every tracked interruption defers")
        }
        #expect(canInstall(), "closing panels and completing work permits install")
    }

    @MainActor
    @Test func manualTakeover() async {
        var ownerFinished = false
        let pending = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(3600)) } catch {}
            ownerFinished = true
        }
        await UpdateManualOwnership.takeOver(from: pending)
        #expect(pending.isCancelled && ownerFinished, "manual control cancels and awaits unattended owner")
        await UpdateManualOwnership.takeOver(from: nil)
        #expect(!ReleaseUpdatePolicy.accepts(repository: "tehss1/tinycast", channel: .stable,
            bundlePath: "/Applications/Tinycast.app", enabled: true,
            inFlight: true, now: Date(), lastAttempt: nil),
            "second notification cannot restage an update already under way")
        for kind in UpdateWindowKind.allCases {
            #expect(UpdateWindowKind.blocksUpdate([kind]) == (kind == .work),
                "only explicit work windows block")
        }
        #expect(!UpdateWindowKind.blocksUpdate([.statusItemHost, .passiveHUD]),
            "status hosts and passive HUDs allow idle update")
        #expect(UpdateWindowKind.blocksUpdate([.statusItemHost, .work, .passiveHUD]),
            "nonactivating work panel still blocks among passive windows")
    }

    @Test func resolvesReleaseRepositories() {
        #expect(
            ReleaseFeed.repository(in: nil) == ReleaseFeed.fallbackRepository,
            "a build without a stamp keeps the fork release feed")
        #expect(
            ReleaseFeed.repository(
                in: [ReleaseFeed.repositoryInfoKey: "example-fork/tinycast"])
                == "example-fork/tinycast",
            "a custom release can stamp its own repository into the app")
        #expect(
            ReleaseFeed.repository(
                in: [ReleaseFeed.repositoryInfoKey: "  example-fork/tinycast  "])
                == "example-fork/tinycast",
            "surrounding whitespace is ignored")
        #expect(
            ReleaseFeed.repository(
                in: [ReleaseFeed.repositoryInfoKey: "https://example.invalid/releases"])
                == ReleaseFeed.fallbackRepository,
            "a URL cannot escape the GitHub repository path")
        #expect(
            ReleaseFeed.repository(
                in: [ReleaseFeed.repositoryInfoKey: "owner/repo/extra"])
                == ReleaseFeed.fallbackRepository,
            "only an owner and repository pair is accepted")
        #expect(
            ReleaseFeed.repository(
                in: [ReleaseFeed.repositoryInfoKey: "$(TINYCAST_UPDATE_REPOSITORY)"])
                == ReleaseFeed.fallbackRepository,
            "an unresolved build setting keeps the fork feed")
        #expect(
            ReleaseFeed.endpoint(for: "example-fork/tinycast").absoluteString
                == "https://api.github.com/repos/example-fork/tinycast/releases?per_page=20",
            "the selected repository owns the GitHub Releases endpoint")
    }

    @Test func rejectsRepositoryChanges() {
        let fork = "tehss1/tinycast"
        #expect(
            ReleaseFeed.acceptsRepository(in: [ReleaseFeed.repositoryInfoKey: fork], expected: fork),
            "the fork installs an app that keeps its update repository")
        #expect(
            !ReleaseFeed.acceptsRepository(
                in: [ReleaseFeed.repositoryInfoKey: ReleaseFeed.officialRepository], expected: fork),
            "an otherwise matching stock app cannot redirect the fork to upstream")
        #expect(
            !ReleaseFeed.acceptsRepository(in: nil, expected: fork),
            "a fork refuses a downloaded app missing its repository stamp")
        #expect(
            !ReleaseFeed.acceptsRepository(
                in: [ReleaseFeed.repositoryInfoKey: "$(TINYCAST_UPDATE_REPOSITORY)"], expected: fork),
            "a fork refuses an unresolved repository build setting")
        #expect(
            ReleaseFeed.acceptsRepository(in: nil, expected: ReleaseFeed.officialRepository),
            "an official app still accepts historical official builds without a stamp")
    }

    @Test func validatesCachedReleaseIdentity() throws {
        let version = try #require(AppVersion("0.11.19-composer.12"))
        let assetURL = try #require(URL(string: "https://api.github.com/repos/tehss1/tinycast/releases/assets/12"))
        let release = AvailableRelease(
            version: version, tag: "v\(version)", assetURL: assetURL,
            assetSize: 1, signatureURL: nil, publishedAt: nil)
        let encoded = try JSONEncoder().encode(release)
        var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(
            (try? JSONDecoder().decode(AvailableRelease.self, from: encoded)) == release,
            "valid cached release identity survives a round trip")
        for tag in ["../../victim", "v0.11.19-composer.13", "unrecognized"] {
            object["tag"] = tag
            let tampered = try JSONSerialization.data(withJSONObject: object)
            #expect(
                (try? JSONDecoder().decode(AvailableRelease.self, from: tampered)) == nil,
                "a cached tag cannot traverse paths or disagree with its validated version")
        }
    }

    @Test func tellsARefusalFromAnOutage() {
        let body = Data("[]".utf8)
        func response(_ status: Int, authorized: Bool = false) -> ReleaseFeed.Response {
            ReleaseFeed.Response(status: status, data: body, authorized: authorized)
        }
        #expect(response(200) == .body(body), "200 carries the feed")
        #expect(response(401, authorized: true) == .refused, "a bad token is a refusal")
        #expect(
            response(404, authorized: true) == .refused,
            "a repository hidden from the stored token is a refusal")
        #expect(response(404) == .missing, "without a token a 404 never blames one")
        #expect(response(403, authorized: true) == .refused, "a forbidden token is an access refusal")
        #expect(response(403) == .refused, "403 alone does not prove a rate limit")
        #expect(
            ReleaseFeed.Response(status: 403, data: body, authorized: true, rateLimitRemaining: "0")
                == .limited,
            "an exhausted primary quota is a rate limit")
        #expect(
            ReleaseFeed.Response(status: 403, data: body, authorized: true,
                rateLimitRemaining: "10", retryAfter: "60") == .limited,
            "Retry-After identifies a secondary rate limit with quota remaining")
        #expect(
            ReleaseFeed.Response(status: 403, data: body, authorized: true, rateLimitRemaining: "10")
                == .refused,
            "a permission failure with quota remaining is an access refusal")
        #expect(response(429, authorized: true) == .limited, "a secondary rate limit reads the same")
        #expect(response(503) == .unreachable, "a server error is an outage")
        #expect(
            ReleaseFeed.repository(in: [ReleaseFeed.repositoryInfoKey: "../tinycast"])
                == ReleaseFeed.fallbackRepository,
            "a path-traversing repository is ignored")
        #expect(
            ReleaseFeed.repository(in: [ReleaseFeed.repositoryInfoKey: "owné/tinycast"])
                == ReleaseFeed.fallbackRepository,
            "a repository outside GitHub's ASCII names is ignored")
    }

    @Test func sendsTheTokenOnlyToGitHub() {
        let asset = URL(string: "https://api.github.com/repos/o/r/releases/assets/1")!
        #expect(ReleaseFeed.acceptsToken(asset), "the API's asset address may carry the token")
        #expect(
            !ReleaseFeed.acceptsToken(URL(string: "http://api.github.com/repos/o/r/releases/assets/1")!),
            "a cleartext address never carries the token")
        #expect(
            !ReleaseFeed.acceptsToken(URL(string: "https://api.github.com.example.invalid/a.zip")!),
            "a host merely starting with GitHub's never carries the token")
        #expect(
            !ReleaseFeed.acceptsToken(URL(string: "https://example.invalid/a.zip")!),
            "another host never carries the token")
        func redirected(_ url: String) -> URLRequest {
            var request = URLRequest(url: URL(string: url)!)
            request.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
            return ReleaseFeed.redirectedRequest(request, from: asset)
        }
        #expect(
            redirected("https://api.github.com/repos/new/repo/releases")
                .value(forHTTPHeaderField: "Authorization") == "Bearer fixture",
            "a same-host HTTPS feed redirect retains authentication")
        #expect(
            redirected("https://objects.githubusercontent.com/signed.zip")
                .value(forHTTPHeaderField: "Authorization") == nil,
            "feed and download redirects to signed storage remove authentication")
        #expect(
            redirected("http://api.github.com/repos/o/r/releases")
                .value(forHTTPHeaderField: "Authorization") == nil,
            "an HTTPS downgrade removes authentication even on the original host")
    }
}
