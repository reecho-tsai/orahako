import AVFoundation
import BackgroundTasks
import Capacitor
import Compression
import CoreLocation
import CoreMotion
import EventKit
import Foundation
import JavaScriptCore
import Photos
import Security
import UIKit
import UserNotifications
import WidgetKit

private typealias OrahakoJSON = [String: Any]

private enum OrahakoCapabilityError: LocalizedError {
    case invalidArgument(String)
    case unknownCapability(String)
    case unknownMethod(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidArgument(let message), .unavailable(let message): return message
        case .unknownCapability(let id): return "Unknown native capability: \(id)"
        case .unknownMethod(let method): return "Unknown native capability method: \(method)"
        }
    }
}

private protocol OrahakoCapability: AnyObject {
    var id: String { get }
    var version: Int { get }
    var methods: [String] { get }
    var config: OrahakoJSON { get }
    func invoke(
        method: String,
        payload: OrahakoJSON,
        completion: @escaping (Result<OrahakoJSON, Error>) -> Void
    )
}

private final class OrahakoCapabilityRegistry {
    private struct Lease {
        let id: String
        var references: Int
    }

    private let capabilities: [String: OrahakoCapability]
    private var leases: [String: Lease] = [:]
    private var tokenCounter = 0
    private let lock = NSLock()

    init(capabilities: [OrahakoCapability]) {
        var map: [String: OrahakoCapability] = [:]
        for capability in capabilities {
            map[capability.id] = capability
        }
        self.capabilities = map
    }

    func describe() -> [OrahakoJSON] {
        capabilities.values
            .sorted { $0.id < $1.id }
            .map {
                [
                    "id": $0.id,
                    "version": $0.version,
                    "methods": $0.methods.sorted(),
                    "config": $0.config,
                ]
            }
    }

    func acquire(_ reference: String) throws -> OrahakoJSON {
        let id = try resolveId(reference)
        lock.lock()
        defer { lock.unlock() }
        tokenCounter += 1
        let token = "\(id)-\(tokenCounter)"
        if var lease = leases[token] {
            lease.references += 1
            leases[token] = lease
        } else {
            leases[token] = Lease(id: id, references: 1)
        }
        let capability = capabilities[id]!
        return [
            "token": token,
            "id": capability.id,
            "version": capability.version,
            "dependencies": [],
        ]
    }

    func release(_ token: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var lease = leases[token] else { return false }
        lease.references -= 1
        if lease.references <= 0 {
            leases.removeValue(forKey: token)
        } else {
            leases[token] = lease
        }
        return true
    }

    func invoke(
        id reference: String,
        method: String,
        payload: OrahakoJSON,
        completion: @escaping (Result<OrahakoJSON, Error>) -> Void
    ) {
        do {
            let id = try resolveId(reference)
            guard let capability = capabilities[id] else {
                throw OrahakoCapabilityError.unknownCapability(reference)
            }
            guard capability.methods.contains(method) else {
                throw OrahakoCapabilityError.unknownMethod("\(id).\(method)")
            }
            let lease = try acquire(id)["token"] as? String
            capability.invoke(method: method, payload: payload) { [weak self] result in
                if let lease { _ = self?.release(lease) }
                completion(result)
            }
        } catch {
            completion(.failure(error))
        }
    }

    private func resolveId(_ reference: String) throws -> String {
        let id = reference.split(separator: "@", maxSplits: 1).first.map(String.init) ?? reference
        guard let capability = capabilities[id] else {
            throw OrahakoCapabilityError.unknownCapability(reference)
        }
        if let at = reference.lastIndex(of: "@"), let version = Int(reference[reference.index(after: at)...]), version != capability.version {
            throw OrahakoCapabilityError.unknownCapability(reference)
        }
        return id
    }
}

private final class OrahakoSecureStorageCapability: OrahakoCapability {
    let id = "native.secure-storage"
    let version = 1
    let methods = ["getItem", "setItem", "removeItem"]
    let config: OrahakoJSON

    init(config: OrahakoJSON) { self.config = config }

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        do {
            guard let key = payload["key"] as? String, !key.isEmpty else {
                throw OrahakoCapabilityError.invalidArgument("Secure storage key must be a non-empty string")
            }
            switch method {
            case "getItem":
                completion(.success(["value": read(key) ?? NSNull()]))
            case "setItem":
                guard let value = payload["value"] as? String else {
                    throw OrahakoCapabilityError.invalidArgument("Secure storage value must be a string")
                }
                try write(key, value: value)
                completion(.success([:]))
            case "removeItem":
                remove(key)
                completion(.success([:]))
            default:
                throw OrahakoCapabilityError.unknownMethod(method)
            }
        } catch { completion(.failure(error)) }
    }

    private var service: String { "me.uwen.orahako.secure-storage" }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    private func read(_ key: String) -> String? {
        var item: CFTypeRef?
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func write(_ key: String, value: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var request = query(key)
            request[kSecValueData as String] = data
            let insertStatus = SecItemAdd(request as CFDictionary, nil)
            guard insertStatus == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(insertStatus)) }
        } else if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private func remove(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}

private final class OrahakoHapticsCapability: OrahakoCapability {
    let id = "native.haptics"
    let version = 1
    let methods = ["perform", "getCapabilities"]
    let config: OrahakoJSON = [:]

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        DispatchQueue.main.async {
            switch method {
            case "getCapabilities": completion(.success(["hasVibrator": true]))
            case "perform":
                guard let effect = payload["effect"] as? String else {
                    completion(.failure(OrahakoCapabilityError.invalidArgument("Haptic effect must be a string")))
                    return
                }
                let generator: UIImpactFeedbackGenerator
                switch effect {
                case "confirm", "toggleOn", "toggleOff", "segmentTick": generator = UIImpactFeedbackGenerator(style: .light)
                case "reject": generator = UIImpactFeedbackGenerator(style: .heavy)
                default: generator = UIImpactFeedbackGenerator(style: .medium)
                }
                generator.prepare()
                generator.impactOccurred()
                completion(.success(["performed": true]))
            default: completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
            }
        }
    }
}

private final class OrahakoFilesCapability: OrahakoCapability {
    let id = "native.files"
    let version = 1
    let methods = ["downloadApk", "installApk", "clearDirectory", "saveImageToGallery", "exportTextFile"]
    let config: OrahakoJSON = ["apkDirectory": "orahako_apk_update", "galleryDirectory": "Orahako", "fileNamePrefix": "orahako"]

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        if method == "clearDirectory" {
            let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("orahako_apk_update", isDirectory: true)
            try? FileManager.default.removeItem(at: directory)
            completion(.success(["cleared": true]))
            return
        }
        if method == "exportTextFile" {
            exportTextFile(payload, completion: completion)
            return
        }
        guard method == "saveImageToGallery" else {
            completion(.failure(OrahakoCapabilityError.unavailable("iOS files method is not available in the debug host: \(method)")))
            return
        }
        guard let base64 = payload["base64"] as? String, let data = Data(base64Encoded: base64), let image = UIImage(data: data) else {
            completion(.failure(OrahakoCapabilityError.invalidArgument("Invalid image payload")))
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(.failure(OrahakoCapabilityError.unavailable("Photo library permission denied")))
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetChangeRequest.creationRequestForAsset(from: image)
                request.creationDate = Date()
            }) { success, error in
                if let error { completion(.failure(error)) }
                else if success { completion(.success(["uri": "photos://saved"])) }
                else { completion(.failure(OrahakoCapabilityError.unavailable("Image was not saved"))) }
            }
        }
    }

    private func exportTextFile(_ payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        guard let content = payload["content"] as? String else { completion(.failure(OrahakoCapabilityError.invalidArgument("content must be a string"))); return }
        let fileName = (payload["fileName"] as? String)?.isEmpty == false ? payload["fileName"] as! String : "orahako-export.txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try Data(content.utf8).write(to: url, options: .atomic)
            guard let presenter = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController else {
                completion(.success(["fileName": fileName, "savedToDownloads": false, "shared": false])); return
            }
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let popover = activity.popoverPresentationController { popover.sourceView = presenter.view; popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1) }
            presenter.present(activity, animated: true)
            completion(.success(["fileName": fileName, "savedToDownloads": false, "shared": true]))
        } catch { completion(.failure(error)) }
    }
}

private final class OrahakoNotificationsCapability: OrahakoCapability {
    let id = "notifications.core"
    let version = 1
    let methods = ["checkPermissions", "requestPermissions", "checkExactAlarmPermission", "requestExactAlarmPermission", "checkBatteryOptimization", "requestIgnoreBatteryOptimization", "ensureChannel", "ensureChannels", "getChannelStatus", "openNotificationSettings", "post", "cancel"]
    let config: OrahakoJSON = [:]

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        let center = UNUserNotificationCenter.current()
        switch method {
        case "checkPermissions", "requestPermissions":
            if method == "requestPermissions" {
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                    if let error { completion(.failure(error)) } else { completion(.success(["granted": granted])) }
                }
            } else {
                center.getNotificationSettings { settings in
                    completion(.success(["granted": settings.authorizationStatus == .authorized]))
                }
            }
        case "checkExactAlarmPermission", "requestExactAlarmPermission": completion(.success(["granted": true]))
        case "checkBatteryOptimization", "requestIgnoreBatteryOptimization": completion(.success(["ignored": true]))
        case "ensureChannel", "ensureChannels", "getChannelStatus": completion(.success(["supported": false]))
        case "openNotificationSettings":
            DispatchQueue.main.async {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { completion(.success(["opened": false])); return }
                UIApplication.shared.open(url) { completion(.success(["opened": $0])) }
            }
        case "post":
            let content = UNMutableNotificationContent()
            content.title = payload["title"] as? String ?? "酸橙盒"
            content.body = payload["body"] as? String ?? ""
            content.sound = (payload["silent"] as? Bool == true) ? nil : .default
            let id = String(describing: payload["id"] ?? UUID().uuidString)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                if let error { completion(.failure(error)) } else { completion(.success(["id": Int(payload["id"] as? Int ?? 0), "posted": true])) }
            }
        case "cancel":
            if let id = payload["id"] { center.removePendingNotificationRequests(withIdentifiers: [String(describing: id)]) }
            completion(.success(["cancelled": 1]))
        default: completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
        }
    }
}

private final class OrahakoGeolocationCapability: NSObject, OrahakoCapability, CLLocationManagerDelegate {
    let id = "native.geolocation"
    let version = 1
    let methods = ["checkPermissions", "requestPermissions", "getCurrentPosition"]
    let config: OrahakoJSON = ["timeoutMillis": 15000, "maximumAgeMillis": 0]
    private let manager = CLLocationManager()
    private var pending: ((Result<OrahakoJSON, Error>) -> Void)?

    override init() { super.init(); manager.delegate = self }

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        DispatchQueue.main.async {
            switch method {
            case "checkPermissions": completion(.success(["granted": self.authorized]))
            case "requestPermissions":
                if self.authorized { completion(.success(["granted": true])) }
                else { self.pending = { result in completion(result.map { ["granted": ($0["granted"] as? Bool) == true] }) }; self.manager.requestWhenInUseAuthorization() }
            case "getCurrentPosition":
                guard self.authorized else { self.manager.requestWhenInUseAuthorization(); self.pending = completion; return }
                self.pending = completion
                self.manager.requestLocation()
            default: completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
            }
        }
    }

    private var authorized: Bool {
        manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard let pending, authorized else { return }
        self.pending = nil
        if manager.location != nil { pending(.success(["granted": true])) } else { manager.requestLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let pending, let location = locations.last else { return }
        self.pending = nil
        pending(.success([
            "coords": ["latitude": location.coordinate.latitude, "longitude": location.coordinate.longitude, "accuracy": location.horizontalAccuracy, "altitude": location.altitude, "heading": location.course, "speed": location.speed],
            "timestamp": Int(location.timestamp.timeIntervalSince1970 * 1000),
        ]))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        pending?(Result.failure(error)); pending = nil
    }
}

private final class OrahakoWebViewCapability: OrahakoCapability {
    let id = "native.webview"
    let version = 1
    let methods = ["check", "initSafeArea", "setSystemBarAppearance"]
    let config: OrahakoJSON = ["minimumVersion": 111, "fullVersion": 119]

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        switch method {
        case "check", "initSafeArea": completion(.success(["supported": true]))
        case "setSystemBarAppearance": completion(.success([:]))
        default: completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
        }
    }
}

private final class OrahakoMotionCapability: OrahakoCapability {
    let id = "native.motion"
    let version = 1
    let methods = ["getCapabilities", "start", "stop"]
    let config: OrahakoJSON
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let emit: (String, OrahakoJSON) -> Void
    private var runningSensors = Set<String>()
    private let lock = NSLock()

    init(config: OrahakoJSON, emit: @escaping (String, OrahakoJSON) -> Void) {
        self.config = config
        self.emit = emit
        queue.name = "me.uwen.orahako.motion"
        queue.maxConcurrentOperationCount = 1
    }

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        DispatchQueue.main.async {
            switch method {
            case "getCapabilities":
                completion(.success([
                    "hasGyroscope": self.manager.isGyroAvailable,
                    "hasAccelerometer": self.manager.isAccelerometerAvailable,
                    "hasGameRotationVector": self.manager.isDeviceMotionAvailable,
                    "minIntervalMs": 16,
                    "maxIntervalMs": 1000,
                    "defaultIntervalMs": (self.config["defaultIntervalMs"] as? NSNumber)?.intValue ?? 20,
                ]))
            case "start":
                self.start(payload: payload, completion: completion)
            case "stop":
                self.stop()
                completion(.success(["active": false]))
            default:
                completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
            }
        }
    }

    private func start(payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        let intervalMs = max(16, min(1000, (payload["intervalMs"] as? NSNumber)?.doubleValue ?? Double((config["defaultIntervalMs"] as? NSNumber)?.intValue ?? 20)))
        let requested = (payload["sensors"] as? [String]) ?? ["gyroscope"]
        let supported = requested.filter {
            ($0 == "gyroscope" && manager.isGyroAvailable) ||
            ($0 == "accelerometer" && manager.isAccelerometerAvailable) ||
            ($0 == "gameRotationVector" && manager.isDeviceMotionAvailable)
        }
        guard !supported.isEmpty else {
            completion(.failure(OrahakoCapabilityError.unavailable("Requested motion sensors are unavailable")))
            return
        }
        stop()
        lock.lock(); runningSensors = Set(supported); lock.unlock()
        let interval = intervalMs / 1000
        if supported.contains("gyroscope") {
            manager.gyroUpdateInterval = interval
            manager.startGyroUpdates(to: queue) { [weak self] data, error in
                guard let self, let data, error == nil else { return }
                self.lock.lock(); let active = self.runningSensors.contains("gyroscope"); self.lock.unlock()
                if active { self.emit("native.motion", ["sensor": "gyroscope", "x": data.rotationRate.x, "y": data.rotationRate.y, "z": data.rotationRate.z, "timestamp": data.timestamp * 1000]) }
            }
        }
        if supported.contains("accelerometer") {
            manager.accelerometerUpdateInterval = interval
            manager.startAccelerometerUpdates(to: queue) { [weak self] data, error in
                guard let self, let data, error == nil else { return }
                self.lock.lock(); let active = self.runningSensors.contains("accelerometer"); self.lock.unlock()
                if active { self.emit("native.motion", ["sensor": "accelerometer", "x": data.acceleration.x * 9.80665, "y": data.acceleration.y * 9.80665, "z": data.acceleration.z * 9.80665, "timestamp": data.timestamp * 1000]) }
            }
        }
        if supported.contains("gameRotationVector") {
            manager.deviceMotionUpdateInterval = interval
            manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] data, error in
                guard let self, let data, error == nil else { return }
                self.lock.lock(); let active = self.runningSensors.contains("gameRotationVector"); self.lock.unlock()
                if active {
                    let q = data.attitude.quaternion
                    self.emit("native.motion", ["sensor": "gameRotationVector", "x": q.x, "y": q.y, "z": q.z, "w": q.w, "azimuth": data.attitude.yaw, "pitch": data.attitude.pitch, "roll": data.attitude.roll, "timestamp": data.timestamp * 1000])
                }
            }
        }
        completion(.success(["active": true, "paused": false, "intervalMs": Int(intervalMs), "sensors": supported]))
    }

    private func stop() {
        manager.stopGyroUpdates()
        manager.stopAccelerometerUpdates()
        manager.stopDeviceMotionUpdates()
        lock.lock(); runningSensors.removeAll(); lock.unlock()
    }
}

private final class OrahakoMediaPlaybackCapability: OrahakoCapability {
    let id = "native.media-playback"
    let version = 1
    let methods = ["setTrack", "setMetadata", "play", "pause", "seekTo", "setVolume", "setPlaybackRate", "setLoop", "getState", "stop"]
    let config: OrahakoJSON = [:]
    private var player: AVPlayer?
    private var track: OrahakoJSON = [:]
    private var loop = false
    private var muted = false
    private var volume = Float(1)
    private var playbackRate = Float(1)
    private var observer: NSObjectProtocol?

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        DispatchQueue.main.async {
            do {
                let state: OrahakoJSON
                switch method {
                case "setTrack": state = try self.setTrack(payload)
                case "setMetadata": self.track.merge(payload) { _, new in new }; state = self.state()
                case "play":
                    if let position = payload["positionMs"] as? NSNumber { self.seek(seconds: position.doubleValue / 1000) }
                    self.player?.playImmediately(atRate: self.playbackRate); state = self.state()
                case "pause": self.player?.pause(); state = self.state()
                case "seekTo":
                    guard let position = payload["positionMs"] as? NSNumber else { throw OrahakoCapabilityError.invalidArgument("positionMs is required") }
                    self.seek(seconds: position.doubleValue / 1000); state = self.state()
                case "setVolume":
                    if let value = payload["volume"] as? NSNumber { self.volume = max(0, min(1, value.floatValue)); self.player?.volume = self.muted ? 0 : self.volume }
                    if let value = payload["muted"] as? Bool { self.muted = value; self.player?.volume = value ? 0 : self.volume }
                    state = self.state()
                case "setPlaybackRate":
                    guard let value = payload["playbackRate"] as? NSNumber, value.doubleValue > 0 else { throw OrahakoCapabilityError.invalidArgument("playbackRate must be positive") }
                    self.playbackRate = max(0.25, min(4, value.floatValue)); if self.player?.timeControlStatus == .playing { self.player?.rate = self.playbackRate }; state = self.state()
                case "setLoop": self.loop = (payload["loop"] as? Bool) ?? false; state = self.state()
                case "getState": state = self.state()
                case "stop": self.player?.pause(); self.player = nil; self.track = [:]; state = self.state()
                default: throw OrahakoCapabilityError.unknownMethod(method)
                }
                completion(.success(state))
            } catch { completion(.failure(error)) }
        }
    }

    private func setTrack(_ payload: OrahakoJSON) throws -> OrahakoJSON {
        guard let rawUrl = payload["url"] as? String, let url = URL(string: rawUrl), ["http", "https"].contains(url.scheme?.lowercased()) else { throw OrahakoCapabilityError.invalidArgument("url must be an http(s) URL") }
        player?.pause()
        let headers = payload["headers"] as? [String: String]
        let asset = AVURLAsset(url: url, options: headers.map { ["AVURLAssetHTTPHeaderFieldsKey": $0] })
        let item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        track = payload
        loop = (payload["loop"] as? Bool) ?? false
        muted = (payload["muted"] as? Bool) ?? false
        volume = (payload["volume"] as? NSNumber)?.floatValue ?? 1
        playbackRate = (payload["playbackRate"] as? NSNumber)?.floatValue ?? 1
        player?.volume = muted ? 0 : volume
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.loop { self.player?.seek(to: .zero); self.player?.playImmediately(atRate: self.playbackRate) }
        }
        if (payload["playing"] as? Bool) ?? true { player?.playImmediately(atRate: playbackRate) }
        if let position = payload["positionMs"] as? NSNumber { seek(seconds: position.doubleValue / 1000) }
        return state()
    }

    private func seek(seconds: Double) { player?.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600)) }
    private func state() -> OrahakoJSON {
        let item = player?.currentItem
        let duration = item?.duration.seconds.isFinite == true ? item!.duration.seconds * 1000 : 0
        let position = player?.currentTime().seconds.isFinite == true ? player!.currentTime().seconds * 1000 : 0
        let status = player == nil ? "idle" : (player?.timeControlStatus == .playing ? "playing" : "paused")
        return ["status": status, "positionMs": Int(position), "durationMs": Int(duration), "playbackRate": Double(playbackRate), "volume": Double(volume), "muted": muted, "loop": loop, "updatedAtMs": Int(Date().timeIntervalSince1970 * 1000), "trackId": track["trackId"] ?? NSNull()]
    }
}

private final class OrahakoCalendarCapability: OrahakoCapability {
    let id = "calendar.sync"
    let version = 1
    let methods = ["checkPermissions", "requestPermissions", "sync", "upsert", "remove", "clear"]
    let config: OrahakoJSON
    private let store = EKEventStore()
    private let defaults = UserDefaults.standard
    private let prefix = "orahako.calendar."

    init(config: OrahakoJSON) { self.config = config }

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        switch method {
        case "checkPermissions": completion(.success(["granted": accessGranted]))
        case "requestPermissions": requestAccess(completion)
        case "sync": perform(payload, deleteMissing: true, completion: completion)
        case "upsert": perform(payload, deleteMissing: false, completion: completion)
        case "remove": remove(payload, completion: completion)
        case "clear": clear(payload, completion: completion)
        default: completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
        }
    }

    private var accessGranted: Bool {
        if #available(iOS 17.0, *) { return EKEventStore.authorizationStatus(for: .event) == .fullAccess }
        return EKEventStore.authorizationStatus(for: .event) == .authorized
    }

    private func requestAccess(_ completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        if accessGranted { completion(.success(["granted": true])); return }
        if #available(iOS 17.0, *) {
            store.requestFullAccessToEvents { granted, error in
                if let error { completion(.failure(error)) } else { completion(.success(["granted": granted])) }
            }
        } else {
            store.requestAccess(to: .event) { granted, error in
                if let error { completion(.failure(error)) } else { completion(.success(["granted": granted])) }
            }
        }
    }

    private func perform(_ payload: OrahakoJSON, deleteMissing: Bool, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        guard accessGranted else { completion(.failure(OrahakoCapabilityError.unavailable("Calendar permission not granted"))); return }
        guard let namespace = normalizedNamespace(payload["namespace"] as? String), let events = payload["events"] as? [OrahakoJSON] else { completion(.failure(OrahakoCapabilityError.invalidArgument("namespace and events are required"))); return }
        DispatchQueue.main.async {
            do {
                let calendar = try self.ensureCalendar(name: payload["calendarName"] as? String)
                var map = self.loadMap(namespace)
                var created = 0, updated = 0
                let incomingIds = Set(events.compactMap { $0["uid"] as? String })
                for raw in events {
                    guard let uid = raw["uid"] as? String, let title = raw["title"] as? String, let start = raw["startAt"] as? NSNumber, let end = raw["endAt"] as? NSNumber else { continue }
                    let event = (map[uid].flatMap { self.store.event(withIdentifier: $0) }) ?? EKEvent(eventStore: self.store)
                    let isNew = event.eventIdentifier.isEmpty
                    event.calendar = calendar
                    event.title = title
                    event.location = raw["location"] as? String
                    event.notes = "\(self.prefix)\(namespace):\(uid)\n\(raw["description"] as? String ?? "")"
                    event.startDate = Date(timeIntervalSince1970: start.doubleValue / 1000)
                    event.endDate = Date(timeIntervalSince1970: end.doubleValue / 1000)
                    if let minutes = raw["remindMinutes"] as? NSNumber { event.alarms = [EKAlarm(relativeOffset: -minutes.doubleValue * 60)] } else { event.alarms = [] }
                    try self.store.save(event, span: .thisEvent, commit: false)
                    map[uid] = event.eventIdentifier
                    if isNew { created += 1 } else { updated += 1 }
                }
                var deleted = 0
                if deleteMissing {
                    for (uid, identifier) in map where !incomingIds.contains(uid) {
                        if let old = self.store.event(withIdentifier: identifier) { try self.store.remove(old, span: .thisEvent, commit: false); deleted += 1 }
                        map.removeValue(forKey: uid)
                    }
                }
                try self.store.commit()
                self.saveMap(namespace, map)
                completion(.success(["namespace": namespace, "synced": events.count, "created": created, "updated": updated, "deleted": deleted, "calendarId": calendar.calendarIdentifier, "dedicated": true]))
            } catch { completion(.failure(error)) }
        }
    }

    private func remove(_ payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        guard accessGranted, let namespace = normalizedNamespace(payload["namespace"] as? String), let uids = payload["uids"] as? [String] else { completion(.success(["deleted": 0])); return }
        var map = loadMap(namespace); var deleted = 0
        for uid in uids { if let id = map.removeValue(forKey: uid), let event = store.event(withIdentifier: id) { try? store.remove(event, span: .thisEvent, commit: false); deleted += 1 } }
        try? store.commit(); saveMap(namespace, map)
        completion(.success(["namespace": namespace, "deleted": deleted]))
    }

    private func clear(_ payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        guard let namespace = normalizedNamespace(payload["namespace"] as? String) else { completion(.success(["cleared": false])); return }
        let map = loadMap(namespace)
        for id in map.values { if let event = store.event(withIdentifier: id) { try? store.remove(event, span: .thisEvent, commit: false) } }
        try? store.commit(); defaults.removeObject(forKey: prefix + namespace)
        completion(.success(["cleared": true, "namespace": namespace]))
    }

    private func ensureCalendar(name: String?) throws -> EKCalendar {
        let title = name?.isEmpty == false ? name! : (config["calendarDisplayName"] as? String ?? "酸橙盒 · 日程")
        if let existing = store.calendars(for: .event).first(where: { $0.title == title && $0.calendarIdentifier.hasPrefix("orahako") }) { return existing }
        guard let source = store.sources.first(where: { $0.sourceType == .local }) ?? store.defaultCalendarForNewEvents?.source else { throw OrahakoCapabilityError.unavailable("No writable calendar source") }
        let calendar = EKCalendar(for: .event, eventStore: store); calendar.title = title; calendar.source = source; try store.saveCalendar(calendar, commit: true); return calendar
    }

    private func normalizedNamespace(_ raw: String?) -> String? { let value = (raw ?? "default").trimmingCharacters(in: .whitespacesAndNewlines); return value.isEmpty ? "default" : value.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression) }
    private func loadMap(_ namespace: String) -> [String: String] { defaults.dictionary(forKey: prefix + namespace) as? [String: String] ?? [:] }
    private func saveMap(_ namespace: String, _ map: [String: String]) { defaults.set(map, forKey: prefix + namespace) }
}

private final class OrahakoRemindersCapability: OrahakoCapability {
    let id = "reminders.classes"
    let version = 1
    let methods = ["schedule", "cancel", "checkLiveUpdateSupport", "debug"]
    let config: OrahakoJSON = [:]
    private let center = UNUserNotificationCenter.current()

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        switch method {
        case "checkLiveUpdateSupport": completion(.success(["supported": false, "sdkInt": 0]))
        case "schedule": schedule(payload, completion: completion)
        case "cancel":
            if let namespace = payload["namespace"] as? String { center.getPendingNotificationRequests { requests in let ids = requests.map(\.identifier).filter { $0.hasPrefix("orahako.reminder.(namespace):") }; self.center.removePendingNotificationRequests(withIdentifiers: ids); completion(.success(["cancelled": true, "namespace": namespace])) } }
            else { center.removeAllPendingNotificationRequests(); completion(.success(["cancelled": true])) }
        case "debug": completion(.success(["scheduled": false, "supported": false]))
        default: completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
        }
    }

    private func schedule(_ payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        guard let alarms = payload["alarms"] as? [OrahakoJSON] else { completion(.failure(OrahakoCapabilityError.invalidArgument("Missing alarms"))); return }
        let namespace = payload["namespace"] as? String ?? "default"
        let requests = alarms.compactMap { alarm -> UNNotificationRequest? in
            guard let time = alarm["alarmTime"] as? NSNumber, time.doubleValue > Date().timeIntervalSince1970 * 1000 else { return nil }
            let content = UNMutableNotificationContent(); content.title = alarm["courseName"] as? String ?? "课程提醒"; content.body = alarm["classroom"] as? String ?? ""; content.sound = .default
            let date = Date(timeIntervalSince1970: time.doubleValue / 1000); let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            let id = "orahako.reminder.\(namespace):\(alarm["alarmId"] as? String ?? UUID().uuidString)"
            return UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
        }
        for request in requests { center.add(request) }
        completion(.success(["scheduled": requests.count, "namespace": namespace]))
    }
}

private final class OrahakoBackgroundTasksCapability: OrahakoCapability {
    let id = "background.tasks"
    let version = 1
    let methods = ["register", "unregister", "pause", "resume", "runNow", "status", "inspect", "clearPlugin"]
    let config: OrahakoJSON = ["minimumIntervalMinutes": 15, "defaultIntervalMinutes": 60]
    private let defaults = UserDefaults.standard
    private let key = "orahako.background.tasks"

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        do {
            var records = defaults.array(forKey: key) as? [OrahakoJSON] ?? []
            let pluginId = payload["pluginId"] as? String
            let taskId = payload["taskId"] as? String
            switch method {
            case "register":
                guard let pluginId, let taskId, let script = payload["script"] as? String, !pluginId.isEmpty, !taskId.isEmpty else { throw OrahakoCapabilityError.invalidArgument("taskId, pluginId, and script are required") }
                let interval = max(15, (payload["intervalMinutes"] as? NSNumber)?.intValue ?? 60)
                records.removeAll { ($0["pluginId"] as? String) == pluginId && ($0["taskId"] as? String) == taskId }
                records.append(["pluginId": pluginId, "taskId": taskId, "script": script, "intervalMinutes": interval, "enabled": true, "requiresNetwork": payload["requiresNetwork"] as? Bool ?? true, "timeoutMs": payload["timeoutMs"] as? NSNumber ?? 30000, "payload": payload["payload"] ?? [:], "updatedAt": Date().timeIntervalSince1970])
                save(records); scheduleBackgroundRefresh()
                completion(.success(["taskId": taskId, "pluginId": pluginId, "intervalMinutes": interval, "scheduled": true]))
            case "unregister":
                guard let pluginId else { throw OrahakoCapabilityError.invalidArgument("Missing pluginId") }
                let removed = records.filter { ($0["pluginId"] as? String) == pluginId && (taskId == nil || ($0["taskId"] as? String) == taskId) }.compactMap { $0["taskId"] as? String }
                records.removeAll { ($0["pluginId"] as? String) == pluginId && (taskId == nil || ($0["taskId"] as? String) == taskId) }; save(records)
                completion(.success(["unregistered": removed]))
            case "pause", "resume":
                guard let pluginId, let taskId, let index = records.firstIndex(where: { ($0["pluginId"] as? String) == pluginId && ($0["taskId"] as? String) == taskId }) else { throw OrahakoCapabilityError.unavailable("No background task registered") }
                records[index]["enabled"] = method == "resume"; save(records); completion(.success(["pluginId": pluginId, "taskId": taskId, "enabled": method == "resume", "intervalMinutes": records[index]["intervalMinutes"] ?? 60]))
            case "runNow":
                guard let pluginId, let taskId, let record = records.first(where: { ($0["pluginId"] as? String) == pluginId && ($0["taskId"] as? String) == taskId }) else { throw OrahakoCapabilityError.unavailable("No background task registered") }
                execute(record: record) { completion($0 ? .success(["queued": true]) : .failure(OrahakoCapabilityError.unavailable("Background script failed"))) }
            case "status": completion(.success(["tasks": records]))
            case "inspect":
                completion(.success(["state": records.first(where: { ($0["pluginId"] as? String) == pluginId && ($0["taskId"] as? String) == taskId }) ?? NSNull()]))
            case "clearPlugin":
                guard let pluginId else { throw OrahakoCapabilityError.invalidArgument("Missing pluginId") }
                let cleared = records.filter { ($0["pluginId"] as? String) == pluginId }.compactMap { $0["taskId"] as? String }; records.removeAll { ($0["pluginId"] as? String) == pluginId }; save(records); completion(.success(["clearedTasks": cleared]))
            default: throw OrahakoCapabilityError.unknownMethod(method)
            }
        } catch { completion(.failure(error)) }
    }

    private func save(_ records: [OrahakoJSON]) { defaults.set(records, forKey: key) }
    private func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: "me.uwen.orahako.background.refresh"); request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60); try? BGTaskScheduler.shared.submit(request)
    }
    private func execute(record: OrahakoJSON, completion: @escaping (Bool) -> Void) {
        guard let script = record["script"] as? String else { completion(false); return }
        let context = JSContext(); context?.exceptionHandler = { _, _ in completion(false) }
        context?.evaluateScript("var globalThis = this;\n\(script)")
        guard let handler = context?.objectForKeyedSubscript("__orahakoBackgroundTask"), !handler.isUndefined else { completion(false); return }
        let taskContext: [String: Any] = ["pluginId": record["pluginId"] ?? "", "taskId": record["taskId"] ?? ""]
        let result = handler.call(withArguments: [taskContext, record["payload"] ?? [:]])
        if let promise = result, promise.hasProperty("then") { _ = promise.invokeMethod("then", withArguments: [{ (_: JavaScriptCore.JSValue?) in completion(true) }]) } else { completion(true) }
    }

    static func handleBackgroundTask(_ task: BGTask) {
        let capability = OrahakoBackgroundTasksCapability()
        let records = UserDefaults.standard.array(forKey: "orahako.background.tasks") as? [OrahakoJSON] ?? []
        let enabled = records.filter { ($0["enabled"] as? Bool) != false }
        guard !enabled.isEmpty else { task.setTaskCompleted(success: true); return }
        var remaining = enabled.count
        var succeeded = true
        task.expirationHandler = { task.setTaskCompleted(success: false) }
        for record in enabled {
            capability.execute(record: record) { success in
                succeeded = succeeded && success
                remaining -= 1
                if remaining == 0 { task.setTaskCompleted(success: succeeded); capability.scheduleBackgroundRefresh() }
            }
        }
    }
}

private final class OrahakoWidgetCapability: OrahakoCapability {
    let id: String
    let version = 1
    let methods: [String]
    let config: OrahakoJSON = [:]
    private let defaults = UserDefaults(suiteName: "group.me.uwen.orahako") ?? .standard

    init(id: String, methods: [String]) { self.id = id; self.methods = methods }

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        switch method {
        case "list":
            completion(.success(["widgets": [
                ["id": "schedule", "provider": "OrahakoWidget", "capability": "widgets.schedule"],
                ["id": "tomorrow", "provider": "OrahakoWidget", "capability": "widgets.schedule"],
                ["id": "exam", "provider": "OrahakoWidget", "capability": "widgets.exam"],
                ["id": "exam-compact", "provider": "OrahakoWidget", "capability": "widgets.exam"],
            ]]))
        case "pin": completion(.success(["added": false]))
        case "update", "sync":
            if let widget = payload["widget"] as? String { defaults.set(payload, forKey: "widget.\(widget)") }
            if let snapshot = payload["snapshot"] { defaults.set(snapshot, forKey: "widget.snapshot.\(payload["widget"] as? String ?? id)") }
            defaults.synchronize(); WidgetCenter.shared.reloadAllTimelines(); completion(.success([:]))
        case "settings":
            if let settings = payload["settings"] { defaults.set(settings, forKey: "widget.settings.\(payload["widget"] as? String ?? id)") }; WidgetCenter.shared.reloadAllTimelines(); completion(.success([:]))
        case "clear":
            let widgets: [String] = (payload["widget"] as? String).map { [$0] }
                ?? ["schedule", "tomorrow", "exam", "exam-compact", "widgets.generic", "widgets.schedule", "widgets.exam"]
            for widget in widgets {
                defaults.removeObject(forKey: "widget.\(widget)")
                defaults.removeObject(forKey: "widget.snapshot.\(widget)")
                defaults.removeObject(forKey: "widget.settings.\(widget)")
            }
            WidgetCenter.shared.reloadAllTimelines()
            completion(.success([:]))
        case "reconcile": WidgetCenter.shared.reloadAllTimelines(); completion(.success([:]))
        default: completion(.failure(OrahakoCapabilityError.unknownMethod(method)))
        }
    }
}

private final class OrahakoOtaCapability: OrahakoCapability {
    let id = "native.ota"
    let version = 1
    let methods = ["download", "setNext", "reload", "notifyAppReady", "reset", "current"]
    let config: OrahakoJSON
    private let defaults = UserDefaults.standard
    private let root: URL
    init(config: OrahakoJSON) { self.config = config; root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(config["directory"] as? String ?? "orahako_ota", isDirectory: true); try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        do {
            switch method {
            case "download":
                guard let urlString = payload["url"] as? String, let url = URL(string: urlString), let version = payload["version"] as? String else { throw OrahakoCapabilityError.invalidArgument("url and version are required") }
                let id = version; let target = root.appendingPathComponent("\(id).zip"); let data = try Data(contentsOf: url); try data.write(to: target, options: .atomic); completion(.success(["id": id, "version": version, "builtin": false]))
            case "setNext":
                guard let id = payload["id"] as? String else { throw OrahakoCapabilityError.invalidArgument("Missing id") }; defaults.set(id, forKey: "orahako.ota.pending"); completion(.success(current()))
            case "reload": completion(.success(["reloaded": false, "reason": "iOS OTA requires an unpacked bundle path and is disabled for App Store-safe builds"]))
            case "notifyAppReady": completion(.success(current()))
            case "reset": defaults.removeObject(forKey: "orahako.ota.pending"); completion(.success(["id": "builtin", "version": NSNull(), "builtin": true]))
            case "current": completion(.success(current()))
            default: throw OrahakoCapabilityError.unknownMethod(method)
            }
        } catch { completion(.failure(error)) }
    }
    private func current() -> OrahakoJSON { ["id": defaults.string(forKey: "orahako.ota.pending") ?? "builtin", "version": defaults.string(forKey: "orahako.ota.version") ?? NSNull(), "builtin": defaults.string(forKey: "orahako.ota.pending") == nil] }
}

private final class OrahakoUnavailableCapability: OrahakoCapability {
    let id: String
    let version = 1
    let methods: [String]
    let config: OrahakoJSON

    init(id: String, methods: [String], config: OrahakoJSON = [:]) {
        self.id = id; self.methods = methods; self.config = config
    }

    func invoke(method: String, payload: OrahakoJSON, completion: @escaping (Result<OrahakoJSON, Error>) -> Void) {
        completion(.failure(OrahakoCapabilityError.unavailable("iOS capability \(id).\(method) is not implemented yet")))
    }
}

@objc(OrahakoNativePlugin)
public final class OrahakoNativePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "OrahakoNativePlugin"
    public let jsName = "OrahakoNative"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "getSupportedAbis", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "describe", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "acquire", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "release", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "invoke", returnType: CAPPluginReturnPromise),
    ]

    public static func handleBackgroundTask(_ task: BGTask) {
        OrahakoBackgroundTasksCapability.handleBackgroundTask(task)
    }

    private lazy var registry: OrahakoCapabilityRegistry = {
        OrahakoCapabilityRegistry(capabilities: [
            OrahakoWebViewCapability(),
            OrahakoFilesCapability(),
            OrahakoSecureStorageCapability(config: ["preferencesName": "orahako_secure_storage"]),
            OrahakoHapticsCapability(),
            OrahakoGeolocationCapability(),
            OrahakoNotificationsCapability(),
            OrahakoMotionCapability(config: ["defaultIntervalMs": 20, "minIntervalMs": 16, "maxIntervalMs": 1000], emit: { [weak self] capabilityId, data in
                self?.emitCapabilityEvent(capabilityId: capabilityId, event: "sample", data: data)
            }),
            OrahakoMediaPlaybackCapability(),
            OrahakoCalendarCapability(config: ["accountName": "Orahako", "calendarDisplayName": "酸橙盒 · 日程"]),
            OrahakoRemindersCapability(),
            OrahakoBackgroundTasksCapability(),
            OrahakoWidgetCapability(id: "widgets.generic", methods: ["clear", "list", "pin", "reconcile", "settings", "update"]),
            OrahakoWidgetCapability(id: "widgets.schedule", methods: ["clear", "settings", "sync"]),
            OrahakoWidgetCapability(id: "widgets.exam", methods: ["clear", "settings", "sync"]),
            OrahakoOtaCapability(config: ["directory": "orahako_ota", "appReadyTimeoutMs": 15000]),
        ])
    }()

    private func emitCapabilityEvent(capabilityId: String, event: String, data: OrahakoJSON) {
        notifyListeners("capabilityEvent", data: ["capabilityId": capabilityId, "event": event, "data": data])
    }

    @objc public func getSupportedAbis(_ call: CAPPluginCall) {
        call.resolve(["supportedAbis": ["arm64"]])
    }

    @objc public func describe(_ call: CAPPluginCall) {
        call.resolve(["capabilities": registry.describe()])
    }

    @objc public func acquire(_ call: CAPPluginCall) {
        guard let id = call.getString("id") else { call.reject("Missing capability id", "INVALID_ARGUMENT"); return }
        do { call.resolve(try registry.acquire(id)) } catch { call.reject(error.localizedDescription, "UNKNOWN_CAPABILITY") }
    }

    @objc public func release(_ call: CAPPluginCall) {
        guard let token = call.getString("token") else { call.reject("Missing lease token", "INVALID_ARGUMENT"); return }
        call.resolve(["released": registry.release(token)])
    }

    @objc public func invoke(_ call: CAPPluginCall) {
        guard let id = call.getString("id"), let method = call.getString("method") else {
            call.reject("Missing capability id or method", "INVALID_ARGUMENT"); return
        }
        let payload: OrahakoJSON = call.getObject("payload") ?? [:]
        registry.invoke(id: id, method: method, payload: payload) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let value): call.resolve(value)
                case .failure(let error): call.reject(error.localizedDescription, "CAPABILITY_ERROR")
                }
            }
        }
    }
}
