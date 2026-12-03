import Foundation

private final class FakeRequest: UpdateRequestTask {
    var resumed = false
    var cancelled = false
    func resume() { resumed = true }
    func cancel() { cancelled = true }
}

@main
struct UpdateTests {
    @MainActor static func main() {
        var count = 0
        var failures: [String] = []
        func expect(_ condition: Bool, _ name: String) {
            count += 1
            if !condition { failures.append(name) }
        }
        expect(AppVersion("1.2") == AppVersion("v1.2.0"), "equivalent padded versions compare equal")
        expect(AppVersion("1.10")! > AppVersion("1.9.9")!, "numeric comparison")
        expect(AppVersion(" V2.0 \n") == AppVersion("2"), "optional prefix and outer whitespace")
        for value in ["", "v", ".1", "1.", "1..0", "-1", "+1", "1.-2", "1.0-beta", "1.2.3.4", "1.a", "１.0", "999999999999999999999999"] {
            expect(AppVersion(value) == nil, "reject malformed version: \(value)")
        }
        func response(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: UpdateChecker.latestReleaseAPIURL, statusCode: status,
                            httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        func payload(_ tag: String, url: String = "https://github.com/makhnevvitalik/Wakecup/releases/tag/v1.0.0",
                     prerelease: Bool = false, draft: Bool = false) -> Data {
            try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "html_url": url,
                                                        "prerelease": prerelease, "draft": draft])
        }
        func evaluate(_ data: Data? = nil, status: Int = 200, current: String? = "0.2.7") -> UpdateCheckResult {
            UpdateChecker.evaluate(data: data, response: response(status), error: nil, currentVersion: current)
        }
        let releaseURL = URL(string: "https://github.com/makhnevvitalik/Wakecup/releases/tag/v1.0.0")!
        expect(evaluate(payload("v1.0.0")) == .updateAvailable(AvailableRelease(tag: "v1.0.0", url: releaseURL)), "new release")
        let manifest = #"{"name":"Wakecup-update.json","state":"uploaded","size":512}"#
        let diskImage = #"{"name":"Wakecup-1.0.0-universal.dmg","state":"uploaded","size":1024}"#
        let archive = #"{"name":"Wakecup-1.0.0-universal.zip","state":"uploaded","size":1024}"#
        func releasePayload(_ tag: String, assets: [String]) -> Data {
            Data(#"{"tag_name":"\#(tag)","assets":[\#(assets.joined(separator: ","))]}"#.utf8)
        }
        let signed = releasePayload("v1.0.0", assets: [manifest, diskImage])
        expect(evaluate(signed) == .updateAvailable(AvailableRelease(tag: "v1.0.0", url: releaseURL, canInstall: true)),
               "A matching uploaded manifest and DMG allow installation without the legacy ZIP")
        let incomplete = [
            ("manifest without DMG", [manifest, archive]),
            ("DMG without manifest", [diskImage]),
            ("DMG from another version", [manifest, diskImage.replacingOccurrences(of: "1.0.0", with: "2.0.0")]),
            ("DMG upload interrupted", [manifest, diskImage.replacingOccurrences(of: "uploaded", with: "starter")]),
            ("manifest upload interrupted", [manifest.replacingOccurrences(of: "uploaded", with: "starter"), diskImage]),
            ("empty DMG", [manifest, diskImage.replacingOccurrences(of: "1024", with: "0")]),
            ("missing asset status", [#"{"name":"Wakecup-update.json","size":512}"#, diskImage]),
        ]
        for (scenario, assets) in incomplete {
            expect(evaluate(releasePayload("v1.0.0", assets: assets))
                   == .updateAvailable(AvailableRelease(tag: "v1.0.0", url: releaseURL)),
                   "Show the release link without installation for \(scenario)")
        }
        for tag in ["v1.3", "1.3.0", "V1.3.0", "v1.3.0 ", "v1.3.0-beta"] {
            expect(evaluate(releasePayload(tag, assets: [manifest, diskImage])) == .failure(.invalidRelease),
                   "Release assets cannot make a noncanonical release installable: \(tag)")
        }
        expect(evaluate(payload("v0.2.7")) == .upToDate, "same release")
        expect(evaluate(payload("v0.1.0")) == .upToDate, "older release")
        expect(evaluate(status: 404) == .notPublished, "404 is not up-to-date")
        expect(evaluate(status: 429) == .failure(.rateLimited), "429 rate limit")
        expect(UpdateChecker.evaluate(data: nil, response: response(403, headers: ["X-RateLimit-Remaining": "0"]),
                                      error: nil, currentVersion: "1") == .failure(.rateLimited), "403 exhausted quota")
        expect(UpdateChecker.evaluate(data: nil, response: response(403, headers: ["Retry-After": "60"]),
                                      error: nil, currentVersion: "1") == .failure(.rateLimited), "403 secondary rate limit")
        expect(evaluate(status: 403) == .failure(.http(403)), "403 not automatically rate limit")
        expect(evaluate(status: 500) == .failure(.http(500)), "server error")
        expect(evaluate(status: 204) == .failure(.invalidRelease), "empty success")
        expect(evaluate(Data("{}".utf8)) == .failure(.invalidRelease), "missing tag")
        expect(evaluate(Data("not json".utf8)) == .failure(.invalidRelease), "malformed JSON")
        expect(evaluate(Data(repeating: 32, count: 1_048_577)) == .failure(.invalidRelease), "oversized response rejected")
        expect(evaluate(Data("{\"tag_name\":123}".utf8)) == .failure(.invalidRelease), "wrong tag type rejected")
        expect(evaluate(payload("nonsense")) == .failure(.invalidRelease), "invalid release version")
        expect(evaluate(payload("v1.0.0"), current: nil) == .failure(.currentVersion), "missing installed version")
        expect(evaluate(payload("v1.0.0"), current: "bad") == .failure(.currentVersion), "invalid installed version")
        expect(evaluate(payload("v1.0.0", prerelease: true)) == .failure(.invalidRelease), "unexpected prerelease")
        expect(evaluate(payload("v1.0.0", draft: true)) == .failure(.invalidRelease), "unexpected draft")
        expect(UpdateChecker.evaluate(data: nil, response: nil, error: URLError(.notConnectedToInternet), currentVersion: "1")
               == .failure(.network), "network failure")
        expect(UpdateChecker.evaluate(data: nil, response: nil, error: nil, currentVersion: "1")
               == .failure(.invalidResponse), "missing HTTP response")
        let knownRelease = AvailableRelease(tag: "v1.0.0", url: releaseURL)
        for url in ["https://evil.example/release", "https://github.com/makhnevvitalik/Wakecup/releases/tag/v2.0.0"] {
            expect(evaluate(payload("v1.0.0", url: url)) == .updateAvailable(knownRelease),
                   "The release always links to its own tag: \(url)")
        }
        var requests: [FakeRequest] = []
        var completions: [UpdateChecker.Completion] = []
        var captured: URLRequest?
        let checker = UpdateChecker(currentVersion: { "0.2.7" }) { request, completion in
            captured = request
            let task = FakeRequest()
            requests.append(task)
            completions.append(completion)
            return task
        }
        checker.check()
        expect(requests.count == 1 && requests[0].resumed, "starts a request")
        expect(captured?.url == UpdateChecker.latestReleaseAPIURL && captured?.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json", "expected endpoint and JSON accept header")
        var manualResult: UpdateCheckResult?
        checker.check { manualResult = $0 }
        expect(requests.count == 1 && manualResult == nil, "A manual check joins the current request")
        completions[0](payload("v1.0.0"), response(200), nil)
        drainMainQueue()
        expect(checker.availableRelease == knownRelease, "A newer release is available to the UI")
        expect(manualResult == .updateAvailable(knownRelease), "The joined requester receives the result")
        var refreshResult: UpdateCheckResult?
        checker.check { refreshResult = $0 }
        expect(checker.availableRelease == knownRelease, "Refreshing must keep the known update visible")
        completions[0](nil, response(404), nil)
        drainMainQueue()
        expect(refreshResult == nil && checker.availableRelease == knownRelease, "old callback cannot replace new request")
        completions[1](nil, response(500), nil)
        drainMainQueue()
        expect(refreshResult == .failure(.http(500)) && checker.availableRelease == knownRelease,
               "A temporary failure must leave a known update visible")
        var currentResults: [UpdateCheckResult] = []
        checker.check { currentResults.append($0) }
        completions[2](payload("v0.2.7"), response(200), nil)
        drainMainQueue()
        expect(currentResults == [.upToDate] && checker.availableRelease == nil, "current callback reports the result")
        completions[2](nil, response(404), nil)
        drainMainQueue()
        expect(currentResults == [.upToDate], "duplicate completed callback ignored")
        checker.check()
        expect(requests.count == 4 && checker.availableRelease == nil,
               "An up-to-date result clears the release and a later check can run")

        expect(UpdateChecker.automaticCheckInterval == .seconds(86_400), "Automatic checks are 24 hours apart")
        var automaticRequests = 0
        var latestAutomaticRequest: FakeRequest?
        var automaticCompletion: UpdateChecker.Completion?
        var automaticChecker: UpdateChecker? = UpdateChecker(transport: { _, completion in
            automaticRequests += 1
            automaticCompletion = completion
            let request = FakeRequest()
            latestAutomaticRequest = request
            return request
        })
        automaticChecker?.startAutomaticChecks(interval: .milliseconds(50))
        automaticChecker?.startAutomaticChecks(interval: .milliseconds(50))
        expect(automaticRequests == 1, "Automatic checks start immediately and are registered once")
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        expect(automaticRequests == 1, "Automatic checks must not overlap an unfinished request")
        automaticCompletion?(nil, response(404), nil)
        let timeout = Date().addingTimeInterval(2)
        while automaticRequests < 2 && Date() < timeout { drainMainQueue() }
        expect(automaticRequests == 2, "The next automatic check must run without reopening the app")
        automaticChecker = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        expect(latestAutomaticRequest?.cancelled == true && automaticRequests == 2, "Releasing the checker stops automatic checks")
        let cancelled = FakeRequest()
        var disposable: UpdateChecker? = UpdateChecker(transport: { _, _ in cancelled })
        disposable?.check()
        disposable = nil
        expect(cancelled.cancelled, "an in-flight request is cancelled when the checker is released")
        print("Update checks: \(count), failures: \(failures.count)")
        failures.forEach { print("FAIL: " + $0) }
        exit(failures.isEmpty ? 0 : 1)
    }

    @MainActor private static func drainMainQueue() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }
}
