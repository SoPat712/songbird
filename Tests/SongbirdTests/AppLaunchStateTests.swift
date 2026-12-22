import SongbirdModels
import Testing

struct AppLaunchStateTests {
    @Test(arguments: [false, true], [false, true])
    func persistedStateMustFinishBeforeChoosingAScreen(databaseReady: Bool, accountsLoaded: Bool) {
        let destination = AppLaunchGate.destination(
            databaseReady: databaseReady, accountsLoaded: accountsLoaded, hasAccounts: false,
            reachability: .reachable, capabilitiesKnown: true
        )
        #expect(destination == (databaseReady && accountsLoaded ? .onboarding : .waiting))
    }

    @Test(arguments: [ServerReachability.unknown, .checking, .reachable, .unreachable], [false, true])
    func signedInLaunchRequiresAConnectionOutcomeAndCapabilities(
        reachability: ServerReachability, capabilitiesKnown: Bool
    ) {
        let destination = AppLaunchGate.destination(
            databaseReady: true, accountsLoaded: true, hasAccounts: true,
            reachability: reachability, capabilitiesKnown: capabilitiesKnown
        )
        #expect(destination == (reachability.isResolved && capabilitiesKnown ? .main : .waiting))
    }

    @Test func noAccountsCanShowOnboardingWithoutANetworkCheck() {
        let destination = AppLaunchGate.destination(
            databaseReady: true, accountsLoaded: true, hasAccounts: false,
            reachability: .unknown, capabilitiesKnown: false
        )
        #expect(destination == .onboarding)
    }

    @Test func cachedCapabilitiesAllowAnOfflineLaunch() {
        let destination = AppLaunchGate.destination(
            databaseReady: true, accountsLoaded: true, hasAccounts: true,
            reachability: .unreachable, capabilitiesKnown: true
        )
        #expect(destination == .main)
    }
}

struct ReachabilityStateTests {
    @Test func launchAndCheckingNeverImplyOffline() {
        var state = ReachabilityState()
        #expect(state.phase == .unknown)
        let probe = state.beginChecking()
        #expect(state.phase == .checking)
        #expect(!state.phase.isResolved)
        state.complete(true, probeID: probe)
        #expect(state.phase == .reachable)
    }

    @Test func failureAndTimeoutBecomeOfflineOnlyAfterCompletion() {
        var state = ReachabilityState()
        let probe = state.beginChecking()
        #expect(state.phase != .unreachable)
        state.complete(false, probeID: probe)
        #expect(state.phase == .unreachable)
    }

    @Test(arguments: [ServerReachability.unknown, .reachable, .unreachable])
    func cancellationRetainsThePreviousOutcome(previous: ServerReachability) {
        var state = ReachabilityState(phase: previous)
        let probe = state.beginChecking()
        state.complete(nil, probeID: probe)
        #expect(state.phase == previous)
    }

    @Test func aSupersededProbeCannotDeclareTheNewConnectionOffline() {
        var state = ReachabilityState()
        let oldProbe = state.beginChecking()
        let currentProbe = state.beginChecking()
        state.complete(false, probeID: oldProbe)
        #expect(state.phase == .checking)
        state.complete(true, probeID: currentProbe)
        #expect(state.phase == .reachable)
        state.complete(false, probeID: oldProbe)
        #expect(state.phase == .reachable)
    }

    @Test func retryHidesOfflineUntilItsOwnResultArrives() {
        var state = ReachabilityState(phase: .unreachable)
        let probe = state.beginChecking()
        #expect(state.phase == .checking)
        state.complete(true, probeID: probe)
        #expect(state.phase == .reachable)
    }

    /// Looking again for a server that is gone, every half a minute, must not end "offline" each time.
    @Test func aServerThatIsGoneStaysGoneWhileItIsLookedForAgain() {
        var state = ReachabilityState()
        let first = state.beginChecking()
        #expect(!state.isUnreachable)
        state.complete(false, probeID: first)
        #expect(state.isUnreachable)
        _ = state.beginChecking()
        let latest = state.beginChecking()
        #expect(state.isUnreachable)
        state.complete(false, probeID: latest)
        #expect(state.isUnreachable)
        let answered = state.beginChecking()
        state.complete(true, probeID: answered)
        #expect(!state.isUnreachable)
        _ = state.beginChecking()
        #expect(!state.isUnreachable)
    }

    @Test func adoptingLaunchReadinessDoesNotDiscardAnOngoingCheck() {
        var state = ReachabilityState()
        let probe = state.beginChecking()
        state.resolve(.reachable)
        #expect(state.phase == .reachable)
        state.complete(false, probeID: probe)
        #expect(state.phase == .unreachable)
    }
}
