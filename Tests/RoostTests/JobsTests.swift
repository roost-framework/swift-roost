import Foundation
import Nexus
import NexusRouter
import Testing

@testable import Roost
@testable import RoostTest

// MARK: - Fixture: Shared recorder

/// Thread-safe execution recorder used by test jobs.
private final class JobRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _executed: [String] = []
    var failNextN: Int = 0

    func record(_ value: String) {
        lock.withLock { _executed.append(value) }
    }

    func shouldFail() -> Bool {
        lock.withLock {
            guard failNextN > 0 else { return false }
            failNextN -= 1
            return true
        }
    }

    var executed: [String] {
        lock.withLock { _executed }
    }
}

// MARK: - Fixture: Jobs

private struct RecordingJob: RoostJob {
    struct Parameters: Codable, Sendable {
        let value: String
    }

    init() {}

    func execute(parameters: Parameters, context: JobContext) async throws {
        let recorder = context.userInfo["recorder"] as! JobRecorder
        recorder.record(parameters.value)
    }
}

private struct RetryableJob: RoostJob {
    struct Parameters: Codable, Sendable {
        let value: String
    }

    static var retryStrategy: RetryStrategy { .exponentialJitter(maxAttempts: 3) }

    init() {}

    func execute(parameters: Parameters, context: JobContext) async throws {
        let recorder = context.userInfo["recorder"] as! JobRecorder
        if recorder.shouldFail() {
            throw JobError.simulatedFailure
        }
        recorder.record(parameters.value)
    }
}

private enum JobError: Error {
    case simulatedFailure
}

// MARK: - Fixture: DailyReportJob (for scheduled tests)

private struct DailyReportJob: RoostJob {
    struct Parameters: Codable, Sendable {}

    init() {}

    func execute(parameters: Parameters, context: JobContext) async throws {
        let recorder = context.userInfo["recorder"] as! JobRecorder
        recorder.record("daily_report")
    }
}

// MARK: - Fixture: DatabaseJob

/// Records whether the job's context has a database client.
private struct DatabaseJob: RoostJob {
    struct Parameters: Codable, Sendable {}

    init() {}

    func execute(parameters: Parameters, context: JobContext) async throws {
        let recorder = context.userInfo["recorder"] as! JobRecorder
        recorder.record(context.spectro == nil ? "no database" : "database")
    }
}

/// Records whether the job's repository is the one the test gave `TestApp`.
private struct RepositoryJob: RoostJob {
    struct Parameters: Codable, Sendable {}

    init() {}

    func execute(parameters: Parameters, context: JobContext) async throws {
        let recorder = context.userInfo["recorder"] as! JobRecorder
        let injected = context.userInfo["repository"] as! RecordingRepo
        recorder.record(context.repo() as? RecordingRepo === injected ? "the test's repository" : "another repository")
        recorder.record(context.spectro == nil ? "no client" : "client")
    }
}

/// An app with a database. `TestApp` creates its client without connecting.
private struct DatabaseApp: RoostApp {
    var database: Database? {
        Database(hostname: "127.0.0.1", port: 1, username: "postgres", password: "", database: "jobs_app")
    }
    var routes: [Route] { [] }
}

/// Tells the app what it did, on its PubSub and by mail.
private struct AnnouncingJob: RoostJob {
    struct Parameters: Codable, Sendable {
        let name: String
    }

    init() {}

    func execute(parameters: Parameters, context: JobContext) async throws {
        try await context.pubSub.broadcast("reports", event: "ready", payload: ["name": parameters.name])
        try await context.mailer.deliver(
            Email(to: "ada@example.com", from: "app@example.com", subject: parameters.name, body: "Ready"))
    }
}

// MARK: - Fixture: ListingApp

/// Pushes an `AnnouncingJob`, which `ListingApp` doesn't list.
private struct ChainingJob: RoostJob {
    struct Parameters: Codable, Sendable {}

    init() {}

    func execute(parameters: Parameters, context: JobContext) async throws {
        try await context.queue.push(AnnouncingJob.self, parameters: .init(name: "chained"))
    }
}

private enum Billing {
    struct Refresh: RoostJob {
        func execute(parameters: Int, context: JobContext) async throws {}
    }
}

private enum Inventory {
    struct Refresh: RoostJob {
        func execute(parameters: Int, context: JobContext) async throws {}
    }
}

private struct RenamedRefresh: RoostJob {
    static let name = "inventory.refresh"
    func execute(parameters: Int, context: JobContext) async throws {}
}

private struct JobNameApp: RoostApp {
    var jobs: (any RoostJobQueue)? { JobQueue.postgres(Billing.Refresh.self, RenamedRefresh.self) }
    var routes: [Route] { [] }
}

/// An app whose PostgreSQL queue lists two jobs and schedules a third.
/// `TestApp` never connects it.
private struct ListingApp: RoostApp {
    var jobs: (any RoostJobQueue)? { JobQueue.postgres(RecordingJob.self, ChainingJob.self) }

    var scheduledJobs: [ScheduledJobEntry] {
        [schedule(DailyReportJob.self, parameters: .init(), cron: "0 8 * * 1-5")]
    }

    var routes: [Route] { [] }
}

// MARK: - Fixture: SimpleApp

private struct SimpleApp: RoostApp {
    var jobs: (any RoostJobQueue)? { JobQueue.inMemory() }

    var scheduledJobs: [ScheduledJobEntry] {
        [schedule(DailyReportJob.self, parameters: .init(), cron: "0 8 * * 1-5")]
    }

    @RouteBuilder var routes: [Route] {
        POST("/work") { conn in
            let value = (try? conn.decode(as: [String: String].self))?["value"] ?? "default"
            try await conn.jobs.push(RecordingJob.self, parameters: .init(value: value))
            return conn.text("queued")
        }
    }
}

// MARK: - Tests

@Suite("Jobs Integration", .serialized)
struct JobsTests {

    // MARK: Enqueue and Execute

    @Suite("Enqueue and Execute")
    struct EnqueueAndExecute {

        @Test("A job broadcasts on the app's PubSub and its mail reaches the mailbox")
        func jobUsesTheAppsPubSubAndMailer() async throws {
            let recorder = JobRecorder()
            let app = try await TestApp(SimpleApp.self)
            let pubSub = try #require(app.pubSub)
            pubSub.subscribe("reports") { message in
                recorder.record("\(message.event) \(message.payload["name"] as? String ?? "")")
            }

            try await app.jobs.push(AnnouncingJob.self, parameters: .init(name: "weekly"))

            #expect(recorder.executed == ["ready weekly"])
            #expect(await app.mailbox.sentEmails.map(\.subject) == ["weekly"])
        }


        @Test("Job executes inline when runJobsInline is true")
        func jobExecutesInline() async throws {
            let recorder = JobRecorder()
            let app = try await TestApp(SimpleApp.self)
            app.jobs.userInfo["recorder"] = recorder

            try await app.jobs.push(RecordingJob.self, parameters: .init(value: "hello"))

            #expect(recorder.executed == ["hello"])
        }

        @Test("Job stays pending when runJobsInline is false")
        func jobStaysPending() async throws {
            let app = try await TestApp(SimpleApp.self, runJobsInline: false)

            try await app.jobs.push(RecordingJob.self, parameters: .init(value: "queued"))

            let pending = app.jobs.pending(RecordingJob.self)
            #expect(pending.count == 1)
            #expect(pending[0].parameters.value == "queued")
        }

        @Test("Job is not executed when runJobsInline is false")
        func jobNotExecutedWhenNotInline() async throws {
            let recorder = JobRecorder()
            let app = try await TestApp(SimpleApp.self, runJobsInline: false)
            app.jobs.userInfo["recorder"] = recorder

            try await app.jobs.push(RecordingJob.self, parameters: .init(value: "nope"))

            #expect(recorder.executed.isEmpty)
        }

        @Test("Route handler can push a job via conn.jobs")
        func routePushesJob() async throws {
            let recorder = JobRecorder()
            let app = try await TestApp(SimpleApp.self)
            app.jobs.userInfo["recorder"] = recorder

            let response = try await app.post("/work", json: ["value": "from_route"])

            #expect(response.status == .ok)
            #expect(recorder.executed == ["from_route"])
        }
    }

    @Suite("Database")
    struct DatabaseTests {

        @Test("A job run through TestApp receives the app's database client")
        func jobReceivesDatabase() async throws {
            let recorder = JobRecorder()
            let app = try await TestApp(DatabaseApp.self)
            app.jobs.userInfo["recorder"] = recorder

            try await app.jobs.push(DatabaseJob.self, parameters: .init())
            await app.shutdown()

            #expect(recorder.executed == ["database"])
        }

        @Test("A job run through TestApp reads through the repository the test injected")
        func jobReceivesInjectedRepository() async throws {
            let recorder = JobRecorder()
            let repository = RecordingRepo()
            let app = try await TestApp(DatabaseApp.self, repository: repository)
            app.jobs.userInfo["recorder"] = recorder
            app.jobs.userInfo["repository"] = repository

            try await app.jobs.push(RepositoryJob.self, parameters: .init())
            await app.shutdown()

            #expect(recorder.executed == ["the test's repository", "no client"])
        }
    }

    // MARK: Listed jobs

    @Suite("Listed jobs")
    struct ListedJobTests {

        @Test func jobsWithTheSameShortNameHaveDistinctTypes() async throws {
            let memory = JobQueue.inMemory(runInline: false)
            try await memory.push(Billing.Refresh.self, parameters: 5)
            #expect(memory.pending(Inventory.Refresh.self).isEmpty)
            let entry = schedule(Inventory.Refresh.self, parameters: 1, cron: "0 0 * * *")
            #expect(!entry.isJob(Billing.Refresh.self))
            let database = Database(hostname: "localhost", port: 1, username: "test", password: "", database: "test")
            let queue = JobQueue.postgres(Billing.Refresh.self)
            await #expect(throws: RoostJobQueueError.self) {
                try await queue.prepare(database: database, schedule: [entry])
            }
            try await queue.prepare(database: database, schedule: [])
            await #expect(throws: RoostJobQueueError.self) {
                try await queue.push(Inventory.Refresh.self, parameters: 1)
            }
            let app = try await TestApp(JobNameApp.self, runJobsInline: false)
            #expect(app.jobs.acceptedJobs == ["Refresh", "inventory.refresh"])
            try await app.jobs.push(RenamedRefresh.self, parameters: 7)
            #expect(app.jobs.pending(RenamedRefresh.self).map(\.parameters) == [7])
            await #expect(throws: RoostJobQueueError.self) {
                try await app.jobs.push(Inventory.Refresh.self, parameters: 1)
            }
            await app.shutdown()
        }

        @Test("A test pushes only the jobs the app's PostgreSQL queue lists or schedules, as the server does")
        func unlistedJobs() async throws {
            let recorder = JobRecorder()
            let app = try await TestApp(ListingApp.self)
            app.jobs.userInfo["recorder"] = recorder

            try await app.jobs.push(RecordingJob.self, parameters: .init(value: "listed"))
            try await app.jobs.push(DailyReportJob.self, parameters: .init())
            #expect(recorder.executed == ["listed", "daily_report"])

            await #expect {
                try await app.jobs.push(AnnouncingJob.self, parameters: .init(name: "unlisted"))
            } throws: { error in
                (error as? RoostJobQueueError)?.description
                    == "PostgresJobQueue runs only the jobs it lists: JobQueue.postgres(AnnouncingJob.self, …)"
            }
            #expect(await app.mailbox.sentEmails.isEmpty)
        }

        @Test("A job that pushes an unlisted job fails the push that ran it, without a retry")
        func chainedUnlistedJob() async throws {
            let app = try await TestApp(ListingApp.self)

            await #expect(throws: RoostJobQueueError.self) {
                try await app.jobs.push(ChainingJob.self, parameters: .init())
            }
            #expect(app.jobs.failedAttempts(ChainingJob.self) == 0)
            #expect(app.jobs.discarded(ChainingJob.self).isEmpty)
        }

        @Test("An app whose queue is in memory pushes any job")
        func inMemoryQueue() async throws {
            let app = try await TestApp(SimpleApp.self)

            try await app.jobs.push(AnnouncingJob.self, parameters: .init(name: "any"))
            #expect(await app.mailbox.sentEmails.count == 1)
        }
    }

    // MARK: Retry

    @Suite("Retry")
    struct RetryTests {

        @Test("Failed job is retried up to maxAttempts and eventually succeeds")
        func failedJobRetried() async throws {
            let recorder = JobRecorder()
            recorder.failNextN = 2  // fail first 2 attempts, succeed on 3rd

            let app = try await TestApp(SimpleApp.self)
            app.jobs.userInfo["recorder"] = recorder

            try await app.jobs.push(RetryableJob.self, parameters: .init(value: "retried"))

            #expect(recorder.executed == ["retried"], "Job should succeed on 3rd attempt")
            #expect(app.jobs.failedAttempts(RetryableJob.self) == 2)
        }

        @Test("Job is discarded after all attempts exhausted")
        func jobDiscardedAfterMaxAttempts() async throws {
            let recorder = JobRecorder()
            recorder.failNextN = 99  // always fail

            let app = try await TestApp(SimpleApp.self)
            app.jobs.userInfo["recorder"] = recorder

            try await app.jobs.push(RetryableJob.self, parameters: .init(value: "doomed"))

            #expect(recorder.executed.isEmpty)
            #expect(app.jobs.discarded(RetryableJob.self).count == 1)
            #expect(app.jobs.failedAttempts(RetryableJob.self) == RetryableJob.retryStrategy.maxAttempts)
        }
    }

    // MARK: Scheduled Jobs

    @Suite("Scheduled Jobs")
    struct ScheduledJobTests {

        @Test("Scheduled job appears in the schedule list")
        func scheduledJobRegistered() async throws {
            let app = try await TestApp(SimpleApp.self)

            let entry = app.jobs.schedule.first { $0.isJob(DailyReportJob.self) }

            #expect(entry != nil)
            #expect(entry?.cron == "0 8 * * 1-5")
        }

        @Test("Manually triggering a scheduled job executes it")
        func manuallyTriggerScheduled() async throws {
            let recorder = JobRecorder()
            let app = try await TestApp(SimpleApp.self)
            app.jobs.userInfo["recorder"] = recorder

            try await app.jobs.triggerScheduled(DailyReportJob.self)

            #expect(recorder.executed == ["daily_report"])
        }
    }
}
