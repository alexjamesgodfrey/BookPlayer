//
//  MediaServerProgressTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import XCTest

@testable import BookPlayer
@testable import BookPlayerKit

/// Fork: reading AudiobookShelf progress back. The decision (`ExternalProgressReadback`) moves a book
/// only to a newer play from elsewhere, never while audio plays and never to this device's own push;
/// the reader asks `GET api/me/progress/{id}` with the connection's headers and gives nil for anything
/// but a usable answer.
final class MediaServerProgressTests: XCTestCase {
  private let serverURL = URL(string: "https://media.example.com/abs")!
  /// When this device last moved the book, in every decision test
  private let localPlayDate = Date(timeIntervalSince1970: 1_800_000_000)

  private func server(
    at time: TimeInterval,
    updatedAfterLocal seconds: TimeInterval,
    isFinished: Bool = false
  ) -> ExternalProgress {
    ExternalProgress(
      currentTime: time,
      lastUpdate: localPlayDate.addingTimeInterval(seconds),
      isFinished: isFinished
    )
  }

  private func decide(
    _ server: ExternalProgress,
    localTime: TimeInterval = 600,
    localLastPlayDate: Date?? = nil,
    duration: TimeInterval = 36_000,
    isPlaying: Bool = false
  ) -> TimeInterval? {
    ExternalProgressReadback.position(
      from: server,
      localTime: localTime,
      localLastPlayDate: localLastPlayDate ?? localPlayDate,
      duration: duration,
      isPlaying: isPlaying
    )
  }

  // MARK: - The decision

  /// Read on the Kindle since: the server's spot is newer and elsewhere, so the book moves there
  func testANewerSpotElsewhereMovesTheBook() {
    XCTAssertEqual(decide(server(at: 2_400, updatedAfterLocal: 3_600)), 2_400)
  }

  /// Backwards too: a newer play is newer wherever it is
  func testANewerSpotEarlierInTheBookMovesTheBook() {
    XCTAssertEqual(decide(server(at: 120, updatedAfterLocal: 60)), 120)
  }

  /// This device listened after the server last heard anything: the book stays
  func testAnOlderSpotLeavesTheBook() {
    XCTAssertNil(decide(server(at: 2_400, updatedAfterLocal: -3_600)))
  }

  /// This device's own push read back: the server keeps the play date it was sent, in milliseconds
  func testThisDevicesOwnPushReadBackLeavesTheBook() {
    XCTAssertNil(decide(server(at: 2_400, updatedAfterLocal: 0)))
    XCTAssertNil(decide(server(at: 2_400, updatedAfterLocal: -0.0004)), "cut to milliseconds")
    XCTAssertNil(decide(server(at: 2_400, updatedAfterLocal: ExternalProgressReadback.clockTolerance)))
  }

  /// Newer, but where the book already is: the first push of a book takes the server's clock, a few
  /// seconds after this device's play date, and moving to it would only skip a little
  func testANewerSpotWithinTheThresholdLeavesTheBook() {
    XCTAssertNil(decide(server(at: 604, updatedAfterLocal: 30)))
    XCTAssertNil(decide(server(at: 596, updatedAfterLocal: 30)))
    XCTAssertNil(decide(server(at: 600 + ExternalProgressReadback.minimumDistance, updatedAfterLocal: 30)))
    XCTAssertEqual(decide(server(at: 606, updatedAfterLocal: 30)), 606)
  }

  /// Never while audio plays, however new the server's spot
  func testAPlayingBookIsNeverMoved() {
    XCTAssertNil(decide(server(at: 2_400, updatedAfterLocal: 3_600), isPlaying: true))
  }

  /// A book never played here takes any spot the server has
  func testABookNeverPlayedHereTakesTheServersSpot() {
    XCTAssertEqual(decide(server(at: 2_400, updatedAfterLocal: -3_600), localTime: 0, localLastPlayDate: .some(nil)), 2_400)
  }

  /// Finished on the server: this device's spot stays, rather than jumping to the end or the start
  func testAFinishedEntryLeavesTheBook() {
    XCTAssertNil(decide(server(at: 35_990, updatedAfterLocal: 3_600, isFinished: true)))
  }

  /// An entry no audio was played into (an e-book read on the server only, or one marked not finished)
  /// sits at zero: that's not a spot to throw this device's away for
  func testAnEntryAtZeroLeavesTheBook() {
    XCTAssertNil(decide(server(at: 0, updatedAfterLocal: 3_600)))
  }

  /// Past this copy's end: the server's file isn't this one
  func testASpotPastTheBooksEndLeavesTheBook() {
    XCTAssertNil(decide(server(at: 40_000, updatedAfterLocal: 3_600)))
    XCTAssertEqual(decide(server(at: 40_000, updatedAfterLocal: 3_600), duration: 0), 40_000, "no length known here")
  }

  func testASpotThatIsntANumberLeavesTheBook() {
    XCTAssertNil(decide(server(at: .nan, updatedAfterLocal: 3_600)))
    XCTAssertNil(decide(server(at: .infinity, updatedAfterLocal: 3_600)))
  }

  // MARK: - ABS's answer

  private static func progressJSON(
    currentTime: String = "2400.5",
    lastUpdate: String = "1800003600123",
    isFinished: String = "false",
    episodeId: String = "null"
  ) -> String {
    """
    {"id":"mp_1","userId":"u_1","libraryItemId":"li_1","episodeId":\(episodeId),"mediaItemId":"b_1",
    "mediaItemType":"book","duration":36000,"progress":0.0667,"currentTime":\(currentTime),
    "isFinished":\(isFinished),"hideFromContinueListening":false,"ebookLocation":"epubcfi(/6/14)",
    "ebookProgress":0.07,"lastUpdate":\(lastUpdate),"startedAt":1700000000000,"finishedAt":null}
    """
  }

  func testAReadAsksForTheUsersProgressWithTheConnectionsHeaders() async throws {
    let http = ReadbackHTTPStub(status: 200, body: Self.progressJSON())
    let sut = AudiobookShelfProgressReader(httpClient: http)

    let progress = await sut.progress(
      ofItem: "li_1",
      on: serverURL,
      headers: ["Authorization": "Bearer t", "CF-Access-Client-Id": "abc"],
      timeout: 2
    )

    XCTAssertEqual(
      progress,
      ExternalProgress(
        currentTime: 2400.5,
        lastUpdate: Date(timeIntervalSince1970: 1_800_003_600.123),
        isFinished: false
      )
    )
    let request = try XCTUnwrap(http.requests.first)
    XCTAssertEqual(request.httpMethod, "GET")
    XCTAssertEqual(request.url?.absoluteString, "https://media.example.com/abs/api/me/progress/li_1")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
    XCTAssertEqual(request.value(forHTTPHeaderField: "CF-Access-Client-Id"), "abc")
    XCTAssertNil(request.url?.query, "the token rides the header, never the URL")
  }

  func testAFinishedEntryReadsAsFinished() async {
    let progress = await AudiobookShelfProgressReader(
      httpClient: ReadbackHTTPStub(status: 200, body: Self.progressJSON(isFinished: "true"))
    ).progress(ofItem: "li_1", on: serverURL, headers: [:], timeout: 2)

    XCTAssertEqual(progress?.isFinished, true)
  }

  /// Asked without an episode, ABS answers a podcast with some episode's entry: not this item's spot
  func testAnEpisodesEntryIsntTheItemsSpot() async {
    let progress = await AudiobookShelfProgressReader(
      httpClient: ReadbackHTTPStub(status: 200, body: Self.progressJSON(episodeId: "\"ep_1\""))
    ).progress(ofItem: "li_1", on: serverURL, headers: [:], timeout: 2)

    XCTAssertNil(progress)
  }

  func testAnEntryWithoutATimeOrADateIsNoSpot() async {
    for body in [Self.progressJSON(currentTime: "null"), Self.progressJSON(lastUpdate: "null"), "{}"] {
      let progress = await AudiobookShelfProgressReader(httpClient: ReadbackHTTPStub(status: 200, body: body))
        .progress(ofItem: "li_1", on: serverURL, headers: [:], timeout: 2)
      XCTAssertNil(progress, body)
    }
  }

  /// 404: nobody has listened on the server yet. 401/403/5xx, a proxy's login page and an unreachable
  /// server all leave the book where it is
  func testAnythingButAProgressAnswerReadsAsNothing() async {
    for stub in [
      ReadbackHTTPStub(status: 404),
      ReadbackHTTPStub(status: 401),
      ReadbackHTTPStub(status: 403),
      ReadbackHTTPStub(status: 500),
      ReadbackHTTPStub(status: 200, body: "<html>Sign in</html>"),
      ReadbackHTTPStub(error: URLError(.cannotConnectToHost)),
    ] {
      let progress = await AudiobookShelfProgressReader(httpClient: stub)
        .progress(ofItem: "li_1", on: serverURL, headers: [:], timeout: 2)
      XCTAssertNil(progress)
    }
  }

  /// A play waits for the server only so long
  func testAReadGivesUpAfterItsTimeout() async {
    let started = Date()
    let progress = await AudiobookShelfProgressReader(
      httpClient: ReadbackHTTPStub(status: 200, body: Self.progressJSON(), delay: 10)
    ).progress(ofItem: "li_1", on: serverURL, headers: [:], timeout: 0.2)

    XCTAssertNil(progress)
    XCTAssertLessThan(Date().timeIntervalSince(started), 5)
  }
}

/// `@unchecked Sendable`: a test double whose knobs are set before use; the reader calls it from one
/// task at a time.
private final class ReadbackHTTPStub: IntegrationHTTPClient, @unchecked Sendable {
  private let status: Int
  private let body: String
  private let error: Error?
  private let delay: TimeInterval
  private(set) var requests = [URLRequest]()

  init(status: Int = 200, body: String = "", error: Error? = nil, delay: TimeInterval = 0) {
    self.status = status
    self.body = body
    self.error = error
    self.delay = delay
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    if delay > 0 {
      try await Task.sleep(for: .seconds(delay))
    }
    if let error {
      throw error
    }

    return (
      Data(body.utf8),
      HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    )
  }

  func redirectLocation(for request: URLRequest) async throws -> URL {
    throw URLError(.unsupportedURL)
  }
}

/// Answers every progress read the same way, counting them. Players under test that stream from
/// AudiobookShelf get one answering nil, so none of them reaches the network.
final class ProgressReadbackStub: ExternalProgressReading, @unchecked Sendable {
  var answer: ExternalProgress?
  private(set) var calls = 0
  private(set) var itemIds = [String]()
  private(set) var timeouts = [TimeInterval]()

  init(answer: ExternalProgress? = nil) {
    self.answer = answer
  }

  func progress(
    ofItem itemId: String,
    on serverURL: URL,
    headers: [String: String],
    timeout: TimeInterval
  ) async -> ExternalProgress? {
    calls += 1
    itemIds.append(itemId)
    timeouts.append(timeout)
    return answer
  }
}
