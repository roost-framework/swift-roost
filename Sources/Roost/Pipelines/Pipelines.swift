import Foundation
import Nexus
import NexusRouter

// MARK: - DSL: scope(prefix:pipelines:) { routes }

/// Creates a group of routes sharing a path prefix and one or more pipelines.
///
/// A pipeline is a plain value, so routers split across files share it by
/// name in Swift, and a typo is a compile error. Scopes run after the router
/// matches the method and path. Install `bodyParser()` and `roost_methodOverride()`
/// in the application's plugs so a form's `_method` affects that match.
///
/// ```swift
/// let browser = NamedPipeline {
///     flashPlug()
///     roost_csrfProtection()
/// }
/// let authenticated = NamedPipeline { requireAuth() }
///
/// @RouteBuilder func accountRoutes() -> [Route] {
///     scope("/", pipelines: [browser, authenticated]) {
///         GET("/dashboard", DashboardController.self, .index)
///         resources("/recipes", RecipeController.self)
///     }
/// }
/// ```
///
/// Pipelines run left to right: the first one in the array runs first.
///
/// - Parameters:
///   - prefix: Path prefix to prepend to all nested routes.
///   - pipelines: The pipelines to apply, in order.
///   - build: A `@RouteBuilder` closure that declares the routes in this scope.
/// - Returns: Routes with the prefix and pipeline plugs applied.
public func scope(
    _ prefix: String,
    pipelines: [NamedPipeline],
    @RouteBuilder _ build: () -> [Route]
) -> [Route] {
    scope(prefix, through: pipelines.map { $0.asPlug() }, build)
}

extension PlugPipeline {
    /// Accepts a list of plugs, such as `browserPlugs()`, inside a pipeline builder.
    public static func buildExpression(_ plugs: [Plug]) -> [Plug] {
        plugs
    }
}

// MARK: - DSL: scope(prefix:plugs:) { routes } — inline anonymous pipeline

/// Creates a group of routes sharing a path prefix and an inline list of plugs.
///
/// Use this for one-off middleware needs that don't warrant a named pipeline.
///
/// ```swift
/// scope("/admin", plugs: [requireRole("admin")]) {
///     GET("/users", AdminController.self, .users)
/// }
/// ```
///
/// - Parameters:
///   - prefix: Path prefix to prepend to all nested routes.
///   - plugs: Ordered list of plugs to apply before each route's handler.
///   - build: A `@RouteBuilder` closure that declares the routes in this scope.
/// - Returns: Routes with the prefix and plugs applied.
public func scope(
    _ prefix: String,
    plugs: [Plug],
    @RouteBuilder _ build: () -> [Route]
) -> [Route] {
    scope(prefix, through: plugs, build)
}
