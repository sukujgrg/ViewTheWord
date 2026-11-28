import AppKit
import Combine

nonisolated enum NetworkOutputState: Equatable, Sendable {
    case stopped, starting, publishing, sending(Int), stopping(String?), failed(String)
    var title: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting"
        case .stopping(let reason): reason.map { "Stopping · " + $0 } ?? "Stopping…"
        case .publishing: "Publishing · No receivers"
        case .sending(let count): "Sending · \(count) receiver\(count == 1 ? "" : "s")"
        case .failed(let reason): reason
        }
    }
    func title(for technology: NetworkOutputTechnology) -> String {
        if technology == .omt {
            if case .publishing = self { return "Publishing · No connections" }
            if case .sending(let count) = self { return "Sending · \(count) connection\(count == 1 ? "" : "s")" }
        }
        return title
    }
    var active: Bool {
        switch self { case .starting, .publishing, .sending: true; case .stopped, .stopping, .failed: false }
    }
    var failureReason: String? {
        switch self { case .failed(let reason): reason; case .stopping(let reason): reason; default: nil }
    }
    var canStart: Bool {
        switch self { case .stopped, .failed: true; default: false }
    }
}

@MainActor
protocol NetworkOutputDriving: AnyObject {
    var stateChanged: ((UUID, NetworkOutputState) -> Void)? { get set }
    var activeIDs: Set<UUID> { get }
    func state(_ id: UUID) -> NetworkOutputState
    func performanceNotice(_ id: UUID) -> String?
    func publicationWarning(_ id: UUID) -> String?
    func start(_ destination: OutputDestination) -> Bool
    func stop(_ id: UUID)
    func reconcile(_ destinations: [OutputDestination])
    func publish(_ snapshot: NetworkProjectionSnapshot, destinations: [OutputDestination], profiles: [NativeOutputProfile])
    func shutdown() async
}

extension NetworkOutputDriving {
    func performanceNotice(_ id: UUID) -> String? { nil }
    func publicationWarning(_ id: UUID) -> String? { nil }
    func shutdown() async {
        for id in activeIDs { stop(id) }
    }
}

nonisolated enum NetworkSenderEvent: Sendable {
    case ready(UUID)
    case status(UUID, NetworkHelperStatus)
    case failed(UUID, String)
    case exited(UUID)
}

nonisolated protocol NetworkSenderDriving: AnyObject, Sendable {
    func startSender(generation: UUID, configuration: NetworkHelperConfiguration)
    func selectContent(epoch: UInt64)
    func render(_ request: NetworkTextRenderRequest)
    func stop()
    func stopAndWait() async
}

#if !SWIFT_PACKAGE && !VTW_REVIEW
extension NetworkHelperSupervisor: NetworkSenderDriving {
    nonisolated func startSender(generation: UUID, configuration: NetworkHelperConfiguration) {
        start(generation: generation, configuration: configuration)
    }
}

private nonisolated func makeDefaultNetworkSender(_ handler: @escaping @Sendable (NetworkSenderEvent) -> Void) -> any NetworkSenderDriving {
    NetworkHelperSupervisor { event in
        switch event {
        case .ready(let generation): handler(.ready(generation))
        case .status(let generation, let status): handler(.status(generation, status))
        case .failed(let generation, let reason): handler(.failed(generation, reason))
        case .exited(let generation): handler(.exited(generation))
        case .frame, .rendered, .audio, .shutdown: break
        }
    }
}
#else
private nonisolated final class NoOpNetworkSenderDriver: NetworkSenderDriving, @unchecked Sendable {
    func startSender(generation: UUID, configuration: NetworkHelperConfiguration) {}
    func selectContent(epoch: UInt64) {}
    func render(_ request: NetworkTextRenderRequest) {}
    func stop() {}
    func stopAndWait() async {}
}

private nonisolated func makeDefaultNetworkSender(_ handler: @escaping @Sendable (NetworkSenderEvent) -> Void) -> any NetworkSenderDriving {
    NoOpNetworkSenderDriver()
}
#endif

/// App-owned; constructing/restoring this router creates no helper, SDK or
/// network source. A generation remains retained until its exact child exits.
@MainActor
final class NetworkOutputRouter: ObservableObject, NetworkOutputDriving {
    var stateChanged: ((UUID, NetworkOutputState) -> Void)?
    @Published private(set) var states: [UUID: NetworkOutputState] = [:]
    @Published private(set) var statistics: [UUID: NetworkHelperStatus] = [:]
    private final class Entry {
        let generation = UUID()
        let supervisor: any NetworkSenderDriving
        let technology: NetworkOutputTechnology
        var settings: NetworkOutputSettings
        var ready = false
        var retiring = false
        var showingClock = false
        let route = NetworkContentRoute()
        var revision: UInt64 = 0
        init(settings: NetworkOutputSettings, technology: NetworkOutputTechnology, supervisor: any NetworkSenderDriving) {
            self.settings = settings; self.technology = technology; self.supervisor = supervisor
        }
    }
    private var entries: [UUID: Entry] = [:]
    private var shuttingDown = false
    private var latest = NetworkProjectionSnapshot.empty
    private var latestDestinations: [OutputDestination] = []
    private var latestProfiles: [NativeOutputProfile] = []
    private var publicationWarnings: [UUID: String] = [:]
    private let senderFactory: @MainActor (@escaping @Sendable (NetworkSenderEvent) -> Void) -> any NetworkSenderDriving
    private let now: @Sendable () -> Date
    private var clockTask: Task<Void, Never>?
    private var clockObservers: [NSObjectProtocol] = []

    init(senderFactory: @escaping @MainActor (@escaping @Sendable (NetworkSenderEvent) -> Void) -> any NetworkSenderDriving = { makeDefaultNetworkSender($0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.senderFactory = senderFactory
        self.now = now
    }
    var activeIDs: Set<UUID> { Set(entries.keys.filter { states[$0]?.active == true && entries[$0]?.retiring == false }) }
    func state(_ id: UUID) -> NetworkOutputState { states[id] ?? .stopped }
    func performanceNotice(_ id: UUID) -> String? { state(id).active ? statistics[id]?.performanceNotice : nil }
    func publicationWarning(_ id: UUID) -> String? { publicationWarnings[id] }
    func start(_ destination: OutputDestination) -> Bool {
        guard !shuttingDown, destination.enabled, let assignment = destination.network,
              let technology = destination.networkTechnology, assignment.settings.isValid else { return false }
        if let entry = entries[destination.id] {
            return !entry.retiring && state(destination.id).active && entry.technology == technology
                && !assignment.settings.requiresRestart(comparedTo: entry.settings)
        }
        let id = destination.id
        let supervisor = senderFactory { [weak self] event in
            Task { @MainActor [weak self] in self?.receive(event, id: id) }
        }
        let entry = Entry(settings: assignment.settings, technology: technology, supervisor: supervisor)
        entries[id] = entry; statistics[id] = nil; setState(.starting, for: id)
        supervisor.startSender(generation: entry.generation,
                               configuration: .init(purpose: .sender, sourceName: assignment.settings.sourceName, technology: technology))
        return true
    }
    func stop(_ id: UUID) {
        guard let entry = entries[id], !entry.retiring else { return }
        entry.retiring = true; entry.showingClock = false; entry.route.invalidate(); entry.supervisor.stop()
        publicationWarnings[id] = nil
        updateClockScheduling()
        setState(.stopping(nil), for: id)
    }
    func shutdown() async {
        shuttingDown = true
        cancelClockScheduling()
        let retiring = entries
        for id in retiring.keys { stop(id) }
        // Each supervisor's stopAndWait() enforces its own 2-second SIGKILL
        // deadline, so awaiting all of them concurrently bounds total quit time
        // while giving every active helper its clean flush window.
        await withTaskGroup(of: Void.self) { group in
            for supervisor in retiring.values.map(\.supervisor) {
                group.addTask { await supervisor.stopAndWait() }
            }
        }
        for (id, entry) in retiring { finishRetirement(id, entry: entry) }
        publicationWarnings.removeAll()
    }
    func reconcile(_ destinations: [OutputDestination]) {
        for (id, entry) in entries {
            guard let destination = destinations.first(where: { $0.id == id && $0.enabled }),
                  let assignment = destination.network else { stop(id); continue }
            if destination.networkTechnology != entry.technology
                || assignment.settings.requiresRestart(comparedTo: entry.settings) {
                stop(id)
            } else {
                entry.settings = assignment.settings
            }
        }
    }
    func publish(_ snapshot: NetworkProjectionSnapshot, destinations: [OutputDestination], profiles: [NativeOutputProfile]) {
        latest = snapshot
        latestDestinations = destinations
        latestProfiles = profiles
        let currentDate = now()
        for entry in entries.values { entry.showingClock = false }
        for destination in destinations where activeIDs.contains(destination.id) {
            guard let entry = entries[destination.id], entry.ready, !entry.retiring,
                  let assignment = destination.network,
                  let profile = profiles.first(where: { $0.id == assignment.profileID }) else { continue }
            let lease = entry.route.select()
            if lease.changed { entry.supervisor.selectContent(epoch: lease.epoch) }
            // Oversized scripture must not tear down a live source mid-service.
            // Keep the last good frame and surface a recoverable warning instead.
            if let problem = NetworkRenderAdmission.problem(content: snapshot.content, profile: profile) {
                if publicationWarnings[destination.id] != problem {
                    publicationWarnings[destination.id] = problem
                    stateChanged?(destination.id, state(destination.id))
                }
                continue
            }
            if publicationWarnings[destination.id] != nil {
                publicationWarnings[destination.id] = nil
                stateChanged?(destination.id, state(destination.id))
            }
            entry.revision &+= 1
            let standbyClock = (snapshot.blanked || snapshot.content.isEmpty) && profile.standby == .clock
            entry.showingClock = standbyClock
            // Transparent Alpha keys live scripture and empty frames transparent.
            // Standby clocks honor profile.transparent so opaque Confidence keeps its backdrop.
            let transparent = assignment.settings.keyMode == .alpha && (!standbyClock || profile.transparent)
            var renderProfile = profile
            if assignment.settings.keyMode == .chroma {
                renderProfile.background = assignment.settings.chromaColor
            }
            let clockText = standbyClock ? OutputStandbyClock.formattedTime(for: currentDate) : nil
            let request = NetworkTextRenderRequest(
                generation: entry.generation, revision: entry.revision, contentEpoch: lease.epoch,
                content: standbyClock || snapshot.blanked ? .empty : snapshot.content,
                profile: renderProfile, transparent: transparent, standbyClock: standbyClock,
                standbyClockText: clockText,
                producedAtNanoseconds: DispatchTime.now().uptimeNanoseconds)
            entry.supervisor.render(request)
        }
        updateClockScheduling()
    }
    private func updateClockScheduling() {
        let needsClock = !shuttingDown && entries.values.contains { $0.ready && !$0.retiring && $0.showingClock }
        guard needsClock else { cancelClockScheduling(); return }
        if clockObservers.isEmpty {
            let names: [Notification.Name] = [.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged]
            clockObservers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.publish(self.latest, destinations: self.latestDestinations, profiles: self.latestProfiles)
                    }
                }
            }
        }
        clockTask?.cancel()
        let remainder = now().timeIntervalSince1970.truncatingRemainder(dividingBy: 60.0)
        let elapsed = remainder < 0 ? remainder + 60.0 : remainder
        let secondsUntilNextMinute = max(0.25, 60.0 - elapsed)
        let delay = UInt64((secondsUntilNextMinute * 1_000_000_000).rounded(.up))
        clockTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            self.clockTask = nil
            self.publish(self.latest, destinations: self.latestDestinations, profiles: self.latestProfiles)
        }
    }
    private func cancelClockScheduling() {
        clockTask?.cancel(); clockTask = nil
        for observer in clockObservers { NotificationCenter.default.removeObserver(observer) }
        clockObservers.removeAll()
    }
    private func receive(_ event: NetworkSenderEvent, id: UUID) {
        guard let entry = entries[id] else { return }
        switch event {
        case .ready(let generation):
            guard generation == entry.generation, !entry.retiring else { return }
            entry.ready = true; setState(.publishing, for: id)
            publish(latest, destinations: latestDestinations, profiles: latestProfiles)
        case .status(let generation, let status):
            guard generation == entry.generation, !entry.retiring else { return }
            let previousNotice = performanceNotice(id), previousState = state(id)
            statistics[id] = status
            if entry.ready { setState(status.connections > 0 ? .sending(status.connections) : .publishing, for: id) }
            if previousState == state(id), previousNotice != performanceNotice(id) { stateChanged?(id, state(id)) }
        case .failed(let generation, let reason):
            guard generation == entry.generation, !entry.retiring else { return }
            fail(id, reason)
        case .exited(let generation):
            guard generation == entry.generation else { return }
            finishRetirement(id, entry: entry)
        }
    }
    private func finishRetirement(_ id: UUID, entry: Entry) {
        guard entries[id] === entry else { return }
        entries[id] = nil
        publicationWarnings[id] = nil
        updateClockScheduling()
        if case .stopping(let reason) = state(id) { setState(reason.map(NetworkOutputState.failed) ?? .stopped, for: id) }
        else if state(id).active {
            setState(.failed("\(entry.technology.title) output stopped unexpectedly. Choose Retry or Start Output."), for: id)
        }
    }
    private func fail(_ id: UUID, _ reason: String) {
        if let entry = entries[id] {
            entry.retiring = true; entry.showingClock = false; entry.route.invalidate(); entry.supervisor.stop()
        }
        publicationWarnings[id] = nil
        updateClockScheduling()
        setState(.stopping(reason), for: id)
    }
    private func setState(_ state: NetworkOutputState, for id: UUID) {
        guard states[id] != state else { return }
        states[id] = state
        stateChanged?(id, state)
    }
    isolated deinit {
        clockTask?.cancel()
        for observer in clockObservers { NotificationCenter.default.removeObserver(observer) }
        let entries = entries
        for entry in entries.values { entry.supervisor.stop() }
    }
}
