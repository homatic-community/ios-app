import ActivityKit
import Foundation
import Observation

/// Live Activities for entities ("Follow in a Live Activity" in more-info). Updated from the app's socket while it
/// runs (`WidgetSync`); without push they freeze in the background and the system ends them after a few hours.
@Observable
@MainActor
final class LiveActivities {
    static let shared = LiveActivities()

    /// Entities with a running activity.
    private(set) var following: Set<String> = []

    private init() { refresh() }

    var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    private var activities: [Activity<EntityActivityAttributes>] {
        Activity<EntityActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    private func refresh() { following = Set(activities.map(\.attributes.entityID)) }

    func start(_ e: EntityModel) {
        guard !following.contains(e.id) else { return }
        let content = ActivityContent(state: EntityActivityAttributes.ContentState(e), staleDate: nil)
        do {
            _ = try Activity.request(attributes: EntityActivityAttributes(entityID: e.id, name: e.name), content: content)
        } catch {
            AppLog.actions.error("Live Activity start failed: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    func stop(_ entityID: String) {
        let ending = activities.filter { $0.attributes.entityID == entityID }
        following.remove(entityID)
        Task {
            for a in ending { await a.end(nil, dismissalPolicy: .immediate) }
            refresh()
        }
    }

    /// A followed entity changed: new content, if it looks different.
    func update(_ e: EntityModel) {
        guard following.contains(e.id) else { return }
        let state = EntityActivityAttributes.ContentState(e)
        for a in activities where a.attributes.entityID == e.id && a.content.state != state {
            Task { await a.update(ActivityContent(state: state, staleDate: nil)) }
        }
    }

    /// Sign out: nothing of the old account stays on the lock screen.
    func stopAll() {
        let all = activities
        following = []
        Task { for a in all { await a.end(nil, dismissalPolicy: .immediate) } }
    }
}
