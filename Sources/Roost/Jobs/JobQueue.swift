import Foundation
import Jobs
import Nexus
import Spectro

// MARK: - Public inspection types (for tests)

/// A job that was enqueued but not yet executed.
public struct PendingJob<J: RoostJob>: Sendable {
    public let parameters: J.Parameters
    /// The priority and delay the job was pushed with.
    public let options: JobOptions
}

/// How urgently a pushed job runs, and how soon.
///
/// ```swift
/// try await conn.jobs.push(Reminder.self, parameters: reminder,
///                          options: JobOptions(priority: .higher, delay: .seconds(3600)))
/// ```
public struct JobOptions: Sendable, Equatable {
    /// Among the jobs waiting, a worker takes those of the highest priority first.
    public enum Priority: Int, Sendable, CaseIterable {
        case lowest, lower, normal, higher, highest
    }

    public var priority: Priority
    /// How long after the push the job may run; `.zero` runs it as soon as a worker is free.
    public var delay: Duration

    public init(priority: Priority = .normal, delay: Duration = .zero) {
        self.priority = priority
        self.delay = delay
    }
}

/// A job that was discarded after exhausting all retry attempts.
public struct DiscardedJob<J: RoostJob>: Sendable {
    public let parameters: J.Parameters
}

// MARK: - ScheduledJobEntry

/// A registered recurring job (cron or interval-based).
public struct ScheduledJobEntry: @unchecked Sendable {
    /// The persisted name of the job.
    public let jobTypeName: String
    /// Cron expression, e.g. `"0 8 * * 1-5"`.
    public let cron: String?
    /// Fixed interval between executions.
    public let interval: Duration?

    let execute: @Sendable (JobContext) async throws -> Void
    /// The job on a swift-jobs schedule, for ``PostgresJobQueue``.
    let element: @Sendable (Schedule) -> JobSchedule.Element

    /// A type-erased reference to the job's type, for test comparison.
    public var jobType: Any.Type { registeredType }
    let registeredType: any RoostJob.Type

    /// Returns `true` when this entry corresponds to `type`.
    public func isJob<J: RoostJob>(_ type: J.Type) -> Bool {
        registeredType == type
    }

    init<J: RoostJob>(_ type: J.Type, parameters: J.Parameters, cron: String?, interval: Duration?) {
        self.jobTypeName = J.name
        self.cron = cron
        self.interval = interval
        self.execute = { ctx in try await J().execute(parameters: parameters, context: ctx) }
        self.element = { JobSchedule.Element(JobName(J.name, parameters: J.Parameters.self), parameters: parameters, schedule: $0) }
        self.registeredType = J.self
    }
}

// MARK: - RoostJobQueue

/// The minimal protocol required of every job queue driver.
public protocol RoostJobQueue: Sendable {
    /// Enqueues a job for execution.
    func push<J: RoostJob>(_ jobType: J.Type, parameters: J.Parameters) async throws

    /// Enqueues a job with a priority, to run no sooner than `options.delay` from now.
    func push<J: RoostJob>(_ jobType: J.Type, parameters: J.Parameters, options: JobOptions) async throws
}

extension RoostJobQueue {
    /// Pushes the job as ``push(_:parameters:)`` does, for a queue that neither
    /// orders nor delays its jobs.
    public func push<J: RoostJob>(_ jobType: J.Type, parameters: J.Parameters, options: JobOptions) async throws {
        try await push(jobType, parameters: parameters)
    }
}

// MARK: - Internal type-erased storage

private struct AnyJobRecord: Sendable {
    let typeID: ObjectIdentifier
    let parametersData: Data
    let options: JobOptions
}

// MARK: - InMemoryJobQueue

/// In-process job queue for development and testing.
///
/// When `runInline` is `true` (the default in test mode) jobs execute
/// synchronously inside `push()`—no background workers needed.
/// When `false`, jobs are stored and can be inspected via `pending(_:)`.
public final class InMemoryJobQueue: RoostJobQueue, @unchecked Sendable {

    // MARK: - Configuration

    public var runInline: Bool
    public var spectro: SpectroClient?
    /// A repository for ``JobContext/repo()`` to return in place of the client's.
    /// `TestApp` sets it to the repository a test gave it.
    public var repository: (any Repo)?
    /// The app's PubSub, for ``JobContext/pubSub``. `main()` and `TestApp` set it.
    public var pubSub: (any RoostPubSub)?
    /// The app's mailer, for ``JobContext/mailer``. `main()` and `TestApp` set it.
    public var mailer: (any MailDelivery)?
    /// Arbitrary test fixtures passed into `JobContext.userInfo` for every execution.
    public var userInfo: [String: any Sendable] = [:]
    /// The names of the job types the queue accepts, or `nil` to accept any.
    ///
    /// `TestApp` sets it when ``RoostApp/jobs`` is a ``PostgresJobQueue``, to the
    /// types it lists or ``RoostApp/scheduledJobs`` schedules. Pushing another
    /// type then throws, as on the server.
    public var acceptedJobs: Set<String>? {
        didSet { registeredJobs = nil }
    }
    private var registeredJobs: [String: any RoostJob.Type]?

    package func accept(_ types: [String: any RoostJob.Type]) {
        acceptedJobs = Set(types.keys)
        registeredJobs = types
    }

    // MARK: - State

    private let lock = NSLock()
    private var pendingJobs: [AnyJobRecord] = []
    private var discardedJobs: [ObjectIdentifier: [Data]] = [:]
    private var _failedAttempts: [ObjectIdentifier: Int] = [:]
    private var _scheduledEntries: [ScheduledJobEntry] = []

    // MARK: - Init

    public init(runInline: Bool) {
        self.runInline = runInline
    }

    // MARK: - RoostJobQueue

    public func push<J: RoostJob>(_ jobType: J.Type, parameters: J.Parameters) async throws {
        try await push(jobType, parameters: parameters, options: JobOptions())
    }

    /// Runs the job inside `push` when ``runInline`` is `true`, whatever its options;
    /// otherwise keeps it, with its options, in ``pending(_:)``.
    ///
    /// - Throws: ``RoostJobQueueError`` for a type ``acceptedJobs`` leaves out,
    ///   including when a job running inline pushes one: that is the app's
    ///   configuration, so the job isn't retried.
    public func push<J: RoostJob>(_ jobType: J.Type, parameters: J.Parameters, options: JobOptions) async throws {
        if let registeredJobs, registeredJobs[J.name] != J.self {
            throw PostgresJobQueue.unlisted(J.name)
        }
        if let acceptedJobs, !acceptedJobs.contains(J.name) {
            throw PostgresJobQueue.unlisted(J.name)
        }
        let typeID = ObjectIdentifier(J.self)
        let data     = try JSONEncoder().encode(parameters)
        let ctx      = makeContext()

        if runInline {
            let job         = J()
            let maxAttempts = J.retryStrategy.maxAttempts

            for attempt in 1...maxAttempts {
                do {
                    try await job.execute(parameters: parameters, context: ctx)
                    return
                } catch let error as RoostJobQueueError {
                    throw error
                } catch {
                    lock.withLock { _failedAttempts[typeID, default: 0] += 1 }
                    if attempt == maxAttempts {
                        lock.withLock { discardedJobs[typeID, default: []].append(data) }
                    }
                }
            }
        } else {
            lock.withLock { pendingJobs.append(AnyJobRecord(typeID: typeID, parametersData: data, options: options)) }
        }
    }

    // MARK: - Inspection

    /// Returns all pending (not-yet-executed) jobs of the given type.
    public func pending<J: RoostJob>(_ jobType: J.Type) -> [PendingJob<J>] {
        let typeID = ObjectIdentifier(J.self)
        return lock.withLock {
            pendingJobs
                .filter { $0.typeID == typeID }
                .compactMap { record in
                    guard let params = try? JSONDecoder().decode(J.Parameters.self, from: record.parametersData)
                    else { return nil }
                    return PendingJob(parameters: params, options: record.options)
                }
        }
    }

    /// Returns all discarded jobs (exhausted retries) of the given type.
    public func discarded<J: RoostJob>(_ jobType: J.Type) -> [DiscardedJob<J>] {
        let typeID = ObjectIdentifier(J.self)
        return lock.withLock {
            (discardedJobs[typeID] ?? []).compactMap { data in
                guard let params = try? JSONDecoder().decode(J.Parameters.self, from: data)
                else { return nil }
                return DiscardedJob(parameters: params)
            }
        }
    }

    /// Total number of failed (retried) execution attempts for the given type.
    public func failedAttempts<J: RoostJob>(_ jobType: J.Type) -> Int {
        let typeID = ObjectIdentifier(J.self)
        return lock.withLock { _failedAttempts[typeID] ?? 0 }
    }

    // MARK: - Scheduled jobs

    /// The registered recurring schedule for this queue.
    public var schedule: [ScheduledJobEntry] {
        lock.withLock { _scheduledEntries }
    }

    /// Immediately executes the scheduled job of the given type.
    public func triggerScheduled<J: RoostJob>(_ jobType: J.Type) async throws {
        let entry = lock.withLock { _scheduledEntries.first { $0.isJob(jobType) } }
        guard let entry else { return }
        try await entry.execute(makeContext())
    }

    // MARK: - Internal

    public func registerSchedule(_ entries: [ScheduledJobEntry]) {
        lock.withLock { _scheduledEntries = entries }
    }

    func reset() {
        lock.withLock {
            pendingJobs      = []
            discardedJobs    = [:]
            _failedAttempts  = [:]
        }
    }

    private func makeContext() -> JobContext {
        JobContext(
            spectro: spectro, repository: repository, queue: self, pubSub: pubSub, mailer: mailer, userInfo: userInfo)
    }
}

// MARK: - Factory

/// Namespace for job queue factory methods.
public enum JobQueue {
    /// Creates an in-process queue. `runInline: true` executes jobs immediately (default for tests).
    public static func inMemory(runInline: Bool = true) -> InMemoryJobQueue {
        InMemoryJobQueue(runInline: runInline)
    }

    /// A queue in the app's PostgreSQL database that runs `jobs` in the
    /// background. See ``PostgresJobQueue``.
    public static func postgres(_ jobs: any RoostJob.Type...) -> PostgresJobQueue {
        PostgresJobQueue(jobs: jobs)
    }
}

// MARK: - Scheduled Job DSL

/// Schedules a job to run on a cron expression (e.g. `"0 8 * * 1-5"`).
public func schedule<J: RoostJob>(
    _ type: J.Type,
    parameters: J.Parameters,
    cron: String
) -> ScheduledJobEntry {
    ScheduledJobEntry(type, parameters: parameters, cron: cron, interval: nil)
}

/// Schedules a job to run at a fixed interval (e.g. `.seconds(7 * 24 * 3600)`).
public func schedule<J: RoostJob>(
    _ type: J.Type,
    parameters: J.Parameters,
    every interval: Duration
) -> ScheduledJobEntry {
    ScheduledJobEntry(type, parameters: parameters, cron: nil, interval: interval)
}

// MARK: - Connection injection

public enum JobQueueKey: AssignKey {
    public typealias Value = any RoostJobQueue
}

extension Connection {
    /// The job queue injected into this connection's pipeline.
    ///
    /// Without one, such as on a connection a test builds by hand, pushing a job
    /// throws ``JobQueueNotConfigured`` instead of stopping the process.
    /// `self[JobQueueKey.self]` returns `nil` in that case.
    public var jobs: any RoostJobQueue {
        self[JobQueueKey.self] ?? UnconfiguredJobQueue()
    }
}

/// The error a job push throws when the connection carries no job queue.
public struct JobQueueNotConfigured: Error, CustomStringConvertible {
    /// The name of the job that couldn't be pushed.
    public let job: String

    public var description: String {
        "No job queue configured to push \(job). Set `jobs` in your RoostApp, or inject one with JobQueueKey."
    }
}

private struct UnconfiguredJobQueue: RoostJobQueue {
    func push<J: RoostJob>(_ jobType: J.Type, parameters: J.Parameters) async throws {
        throw JobQueueNotConfigured(job: String(describing: jobType))
    }

    func push<J: RoostJob>(_ jobType: J.Type, parameters: J.Parameters, options: JobOptions) async throws {
        throw JobQueueNotConfigured(job: String(describing: jobType))
    }
}
