import Foundation
import Spectro

// MARK: - RetryStrategy

/// Determines how many times a failing job is retried before being discarded.
public enum RetryStrategy: Sendable {
    /// No retries — the job runs once and is discarded on failure.
    case none
    /// Retry with exponential back-off (in-memory driver retries inline in tests).
    case exponentialJitter(maxAttempts: Int)

    /// How many times the job runs at most, its first run included.
    public var maxAttempts: Int {
        switch self {
        case .none:                        return 1
        case .exponentialJitter(let n):    return n
        }
    }
}

// MARK: - JobContext

/// Passed to every executing job. Provides access to framework services.
public struct JobContext: Sendable {
    /// Database client, or `nil` when running without a database.
    public let spectro: SpectroClient?
    /// A repository to use in place of the client's, which ``repo()`` returns: the
    /// transaction a test gave `TestApp`.
    public let repository: (any Repo)?
    /// The job queue — use this to enqueue follow-up jobs from within a job.
    public let queue: any RoostJobQueue
    /// The app's PubSub, the one requests get as `conn.pubSub`: a job broadcasts on it to
    /// tell live pages and channels what it did.
    public let pubSub: any RoostPubSub
    /// Where the app's emails go, as `conn.mailer` in a request. In a `TestApp` it's the
    /// app's mailbox.
    public let mailer: any MailDelivery
    /// App-specific services for test fixtures and middleware (e.g. mock mailer).
    public let userInfo: [String: any Sendable]

    /// Creates a context by hand, as a test that runs a job itself does. Without `pubSub`,
    /// the context gets one of its own, which nothing listens to. Without `mailer`, it
    /// uses ``Mailer/delivery``.
    public init(
        spectro: SpectroClient? = nil,
        repository: (any Repo)? = nil,
        queue: any RoostJobQueue,
        pubSub: (any RoostPubSub)? = nil,
        mailer: (any MailDelivery)? = nil,
        userInfo: [String: any Sendable] = [:]
    ) {
        self.spectro = spectro
        self.repository = repository
        self.queue = queue
        self.pubSub = pubSub ?? InMemoryPubSub()
        self.mailer = mailer ?? Mailer.delivery
        self.userInfo = userInfo
    }
}

extension JobContext {
    /// The repository the job reads and writes through, as `conn.repo()` in a request:
    /// the injected ``repository``, or one from ``spectro``.
    ///
    /// In a `TestApp` created with a repository, it is that repository, so the job sees
    /// the rows of the test's transaction and its writes roll back with it.
    public func repo() -> any Repo {
        if let repository { return repository }
        guard let spectro else {
            fatalError("No database configured. Set `database` in your RoostApp.")
        }
        return spectro.repository()
    }
}

// MARK: - RoostJob

/// A unit of background work with typed, Codable parameters.
///
/// ```swift
/// struct WelcomeEmailJob: RoostJob {
///     struct Parameters: Codable, Sendable {
///         let userID: UUID
///         let email: String
///     }
///
///     static var retryStrategy: RetryStrategy { .exponentialJitter(maxAttempts: 3) }
///
///     func execute(parameters: Parameters, context: JobContext) async throws {
///         // send email…
///     }
/// }
/// ```
public protocol RoostJob: Sendable {
    associatedtype Parameters: Codable & Sendable

    init()

    /// The persisted worker name. Defaults to the unqualified Swift type name.
    /// Keep it stable while jobs are queued. Give distinct types distinct names.
    static var name: String { get }

    /// How many times the job is retried before being discarded. Default: `.none`.
    static var retryStrategy: RetryStrategy { get }

    /// Per-execution timeout. Default: 30 seconds.
    static var timeout: Duration { get }

    func execute(parameters: Parameters, context: JobContext) async throws
}

public extension RoostJob {
    static var retryStrategy: RetryStrategy { .none }
    static var timeout: Duration { .seconds(30) }
    static var name: String { String(describing: Self.self) }
}
