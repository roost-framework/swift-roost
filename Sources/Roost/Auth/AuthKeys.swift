import Nexus

/// How the current request's user authenticated.
public enum AuthContext: String, Sendable {
    /// A browser session, from ``Nexus/Connection/loginUser(_:remember:token:)``.
    case session
    /// A bearer token, from ``Nexus/Connection/setBearerUser(_:)``.
    case api
}

// MARK: - Typed keys

// Nexus 2 uses these short names for the assign keys apps saw before Roost 3.0.

// swiftlint:disable type_name
enum _roost_current_user: AssignKey { typealias Value = any Authenticatable }
enum _roost_current_user_id: AssignKey { typealias Value = String }
enum _roost_auth_context: AssignKey { typealias Value = String }
enum _roost_current_scope: AssignKey { typealias Value = any AuthScope }
// swiftlint:enable type_name

typealias CurrentUserKey = _roost_current_user
typealias CurrentUserIDKey = _roost_current_user_id
typealias AuthContextKey = _roost_auth_context
typealias CurrentScopeKey = _roost_current_scope

extension Connection {
    /// Stores `user` as the authenticated user.
    func roost_authenticate(_ user: some Authenticatable, context: AuthContext?) -> Connection {
        let conn = assign(CurrentUserKey.self, value: user)
            .assign(CurrentUserIDKey.self, value: user.authID)
        guard let context else { return conn }
        return conn.assign(AuthContextKey.self, value: context.rawValue)
    }

    /// Removes the authenticated user, how they authenticated, and the scope.
    func roost_clearAuthentication() -> Connection {
        var conn = self
        for key: any AssignKey.Type in [CurrentUserKey.self, CurrentUserIDKey.self, AuthContextKey.self, CurrentScopeKey.self] {
            // Nexus 2 uses the short type name, Nexus 3 the qualified name.
            conn.assigns.removeValue(forKey: String(describing: key))
            conn.assigns.removeValue(forKey: String(reflecting: key))
        }
        return conn
    }
}
