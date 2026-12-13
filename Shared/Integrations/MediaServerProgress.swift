//
//  MediaServerProgress.swift
//  BookPlayer
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import Foundation

/// Where a media server last heard an item was listened to: this device's own push read back, or a
/// newer spot from another app, or from a service that writes an e-reader's position to the server.
///
/// Fork-only (alexjamesgodfrey/BookPlayer): upstream only pushes progress to a media server and never
/// reads it back (see `FORK.md`).
public struct ExternalProgress: Equatable, Sendable {
  /// Seconds into the item
  public let currentTime: TimeInterval
  /// When the server recorded that position
  public let lastUpdate: Date
  public let isFinished: Bool

  public init(currentTime: TimeInterval, lastUpdate: Date, isFinished: Bool) {
    self.currentTime = currentTime
    self.lastUpdate = lastUpdate
    self.isFinished = isFinished
  }
}

/// Asks a media server where an item was last listened to.
public protocol ExternalProgressReading: Sendable {
  /// - Returns: nil when the server has no progress for the item, doesn't answer within `timeout`,
  ///   or answers with an error. The caller then leaves the book where it is.
  func progress(
    ofItem itemId: String,
    on serverURL: URL,
    headers: [String: String],
    timeout: TimeInterval
  ) async -> ExternalProgress?
}

/// AudiobookShelf: `GET api/me/progress/{libraryItemId}`, the signed-in user's progress on the item,
/// relative to the saved URL with the connection's headers (custom headers, then `Authorization`), as
/// `PlayableChapter.StreamLookup` carries them.
public struct AudiobookShelfProgressReader: ExternalProgressReading, BPLogger {
  private let httpClient: IntegrationHTTPClient

  public init(httpClient: IntegrationHTTPClient = IntegrationURLSessionClient()) {
    self.httpClient = httpClient
  }

  public func progress(
    ofItem itemId: String,
    on serverURL: URL,
    headers: [String: String],
    timeout: TimeInterval
  ) async -> ExternalProgress? {
    let url = serverURL
      .appendingPathComponent("api")
      .appendingPathComponent("me")
      .appendingPathComponent("progress")
      .appendingPathComponent(itemId)

    var request = URLRequest(url: url)
    request.timeoutInterval = timeout
    for (field, value) in headers {
      request.setValue(value, forHTTPHeaderField: field)
    }

    let response: (Data, HTTPURLResponse)
    do {
      guard let answer = try await AudiobookShelfStreamLookup.withTimeout(timeout, operation: { [httpClient, request] in
        try await httpClient.data(for: request)
      }) else {
        Self.logger.warning("Timed out reading the progress of \(itemId)")
        return nil
      }
      response = answer
    } catch {
      if !(error is CancellationError) {
        Self.logger.warning("Couldn't read the progress of \(itemId): \(error.localizedDescription)")
      }
      return nil
    }

    let (data, http) = response
    // 404: nobody has listened to it on this server yet. A 401 is an expired session, which the
    // stream and the push already report: here it only means there's nothing to read.
    guard (200...299).contains(http.statusCode) else {
      if http.statusCode != 404 {
        Self.logger.warning("The server answered the progress of \(itemId) with \(http.statusCode)")
      }
      return nil
    }

    guard let answer = try? JSONDecoder().decode(AudiobookShelfMediaProgress.self, from: data) else {
      Self.logger.warning("The server answered the progress of \(itemId) with something that isn't one")
      return nil
    }

    return answer.externalProgress
  }
}

/// The fields of ABS's `MediaProgress` JSON (`getOldMediaProgress()`) the read-back uses. Every one is
/// optional: a field this never reads, or one a server version leaves out, must not fail the read.
struct AudiobookShelfMediaProgress: Decodable {
  let currentTime: Double?
  /// Epoch milliseconds: the entry's `updatedAt`, which a push's own `lastUpdate` overwrites
  let lastUpdate: Double?
  let isFinished: Bool?
  /// Set on a podcast episode's progress. Asked without an episode, ABS answers with the first entry
  /// of the item, which for a podcast is some episode's position, not this item's
  let episodeId: String?

  var externalProgress: ExternalProgress? {
    guard
      episodeId == nil,
      let currentTime, currentTime.isFinite,
      let lastUpdate, lastUpdate.isFinite, lastUpdate > 0
    else { return nil }

    return ExternalProgress(
      currentTime: currentTime,
      lastUpdate: Date(timeIntervalSince1970: lastUpdate / 1000),
      isFinished: isFinished ?? false
    )
  }
}

/// Whether a media server's progress moves the book: only to a newer play from elsewhere, never while
/// audio plays, and never to what this device pushed itself.
public enum ExternalProgressReadback {
  /// Spots closer than this are the same one: this device's own push read back, or a few seconds of drift
  public static let minimumDistance: TimeInterval = 5
  /// This device pushes its play date as `lastUpdate`, which the server keeps in milliseconds: an entry
  /// within this of the book's play date is this device's own push, not a newer play
  public static let clockTolerance: TimeInterval = 1
  /// How long a play waits for the server, like the cloud's play-time check (`LibraryAPI.item`)
  public static let playTimeout: TimeInterval = 2
  /// How long the check of a paused book waits: nobody is waiting on it
  public static let pausedTimeout: TimeInterval = 10

  /// Where to move the book, or nil to leave it where it is.
  /// - Parameters:
  ///   - localTime: where the book is on this device
  ///   - localLastPlayDate: when this device last moved it (`PlayableItem.lastPlayDate`, stamped by every
  ///     tick, seek and play). Nil for a book never played here: any spot the server has is newer
  ///   - duration: the book's length here, 0 when unknown
  ///   - isPlaying: audio is playing on this device right now
  public static func position(
    from server: ExternalProgress,
    localTime: TimeInterval,
    localLastPlayDate: Date?,
    duration: TimeInterval,
    isPlaying: Bool
  ) -> TimeInterval? {
    /// Don't fight the listener
    guard !isPlaying else { return nil }
    /// A finished book stays where it is here: finishing isn't a spot to listen from
    guard !server.isFinished else { return nil }
    /// Zero is where an entry starts that no audio was ever played into (an e-book read on the server
    /// only, or a book marked not finished): moving there would throw away this device's spot
    guard server.currentTime.isFinite, server.currentTime > 0 else { return nil }
    /// Past this copy's end: the server's file isn't the one here
    guard duration <= 0 || server.currentTime <= duration else { return nil }

    if let localLastPlayDate,
      server.lastUpdate.timeIntervalSince(localLastPlayDate) <= clockTolerance
    {
      return nil
    }

    guard abs(server.currentTime - localTime) > minimumDistance else { return nil }

    return server.currentTime
  }
}
