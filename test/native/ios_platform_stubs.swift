import Foundation
import Darwin

// Platform boundaries only. State persistence, coordination and reporting are
// compiled from the production source by test_ios_live_tracking.py.
enum Accuracy: Equatable { case medium, high }
struct LocationConfig: Equatable {
  var accuracy: Accuracy
  var distanceMeters: Int32
  var intervalSeconds: Int
  var angleDegrees: Int
  var stopDetection: Bool
  var stopTimeoutSeconds: Int
  var stationaryRadiusMeters: Int
  var heartbeatIntervalSeconds: Int
}
struct NotificationConfig: Equatable { var text: String }
struct Config: Equatable {
  var serverUrl: String
  var deviceId: String
  var location: LocationConfig
  var wakeLock: Bool
  var buffer: Bool
  var preferPlatformProviders: Bool
  var notification: NotificationConfig
}
enum AuthorizationStatus { case notDetermined, authorizedAlways }
let kCLLocationAccuracyHundredMeters = 100.0
protocol CLLocationManagerDelegate: AnyObject {}
final class CLLocationManager {
  var authorizationStatus = AuthorizationStatus.authorizedAlways
  weak var delegate: CLLocationManagerDelegate?
  var desiredAccuracy = 0.0
  func requestLocation() {}
}
struct CLLocation {
  let coordinate: (latitude: Double, longitude: Double)
  let timestamp: Date
  let horizontalAccuracy: Double
  let verticalAccuracy = 10.0
  let altitude = 5.0
  let speed = 2.0
  let course = 90.0

  init(
    latitude: Double = 40.0,
    longitude: Double = -74.0,
    timestamp: Date = Date(),
    horizontalAccuracy: Double = 20.0
  ) {
    self.coordinate = (latitude: latitude, longitude: longitude)
    self.timestamp = timestamp
    self.horizontalAccuracy = horizontalAccuracy
  }
}
final class UIDevice {
  static let current = UIDevice()
  enum BatteryState { case charging, full, unplugged, unknown }
  var isBatteryMonitoringEnabled = false
  let batteryLevel: Float = 0.75
  let batteryState = BatteryState.unplugged
}
final class CLServiceSession {
  enum Authorization { case always }
  init(authorization: Authorization) {}
}
final class CLBackgroundActivitySession {}
struct CLLocationUpdate {
  let location: CLLocation?
  static func liveUpdates() -> AsyncThrowingStream<Self, Error> {
    NativeTestRuntime.beforeFix?()
    if !NativeTestRuntime.pushFixes.isEmpty {
      var index = 0
      let fixes = NativeTestRuntime.pushFixes
      return AsyncThrowingStream {
        guard index < fixes.count else { return nil }
        let entry = fixes[index]
        if index > 0 {
          NativeTestRuntime.uptime += entry.advanceSeconds
          NativeTestRuntime.wallTime += entry.advanceSeconds
        }
        index += 1
        return Self(location: entry.location)
      }
    }
    return AsyncThrowingStream { continuation in
      if let fix = NativeTestRuntime.pushFix {
        continuation.yield(Self(location: fix))
      }
      continuation.finish()
    }
  }
}

final class Tracker {
  var config: Config
  init(config: Config) { self.config = config }
  func stop() async throws {}
  func updateConfig(newConfig: Config) async throws -> Tracker {
    NativeTestRuntime.profiles.append(newConfig)
    let replacement = Tracker(config: newConfig)
    TrackerKt.tracker = replacement
    return replacement
  }
}
enum TrackerKt {
  static var tracker: Tracker?
  static func sharedTracker() async throws -> Tracker? { tracker }
  // SDK 1.0.11's sharedTracker(config) returns the cached instance unchanged.
  // Its contract is verified separately against the pinned Kotlin source.
  static func sharedTracker(config: Config) async throws -> Tracker {
    if let tracker { return tracker }
    let created = Tracker(config: config)
    tracker = created
    return created
  }
}

struct Date {
  let fixedTime: Double?
  init(_ fixedTime: Double? = nil) { self.fixedTime = fixedTime }
  var timeIntervalSince1970: Double { fixedTime ?? NativeTestRuntime.wallTime }
}
enum NativeTestRuntime {
  static var directory: URL { URL(fileURLWithPath: CommandLine.arguments[2]) }
  static var wallTime: Double = 1_000
  static var uptime: Double = 0
  static var continuousTicks: UInt64 {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    return UInt64(uptime * 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer))
  }
  static var uploads: [URLRequest] = []
  static var saverReports: [URLRequest] = []
  static var saverReply = ""
  static var pushFix: CLLocation?
  static var pushFixes: [(advanceSeconds: Double, location: CLLocation)] = []
  static var uploadFailuresRemaining = 0
  static var beforeFix: (() -> Void)?
  static var profiles: [Config] = []
  static var beforeReply: (() async throws -> Void)?
  static var beforeLock: (() -> Void)?
  static func openLock(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
    // A competing process may finish a write just before this process obtains
    // the file lock. Inject that ordering at the platform boundary.
    if let hook = beforeLock {
      beforeLock = nil
      hook()
    }
    return Darwin.open(path, flags, mode)
  }
  static var virtualSleep = false
  static var wallAdjustment: Double = 0
  static var networkAvailable = true
  static var continuedAfterDeadline = false
  static var suspension: Double = 0
  static var virtualLimit: Double = 40
  static func sleep(nanoseconds: UInt64) async throws {
    guard virtualSleep else {
      try await Task.sleep(nanoseconds: nanoseconds)
      return
    }
    if uptime >= 30 { continuedAfterDeadline = true }
    let seconds = Double(nanoseconds) / 1_000_000_000 + suspension
    suspension = 0
    uptime += seconds
    wallTime += seconds
    wallTime += wallAdjustment
    wallAdjustment = 0
    networkAvailable = false
    // Stop a broken coordinator deterministically instead of waiting an hour.
    if uptime >= virtualLimit { throw Failure.message("virtual time limit") }
    await Task.yield()
  }
}

// Authenticated sidecar replies; no coordinates or real network requests.
final class URLSession {
  static let shared = URLSession()
  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    if request.httpMethod == "PUT" {
      NativeTestRuntime.saverReports.append(request)
      return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200,
                                      httpVersion: nil, headerFields: nil)!)
    }
    if request.httpMethod == "POST" {
      NativeTestRuntime.uploads.append(request)
      if NativeTestRuntime.uploadFailuresRemaining > 0 {
        NativeTestRuntime.uploadFailuresRemaining -= 1
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 503,
                                        httpVersion: nil, headerFields: nil)!)
      }
      return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200,
                                      httpVersion: nil, headerFields: nil)!)
    }
    if let hook = NativeTestRuntime.beforeReply {
      NativeTestRuntime.beforeReply = nil
      try await hook()
    }
    guard NativeTestRuntime.networkAvailable else { throw URLError(.notConnectedToInternet) }
    let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                  httpVersion: nil, headerFields: nil)!
    return (Data("{\"expiresAt\":1030000,\"serverTime\":1000000\(NativeTestRuntime.saverReply)}".utf8), response)
  }
}
