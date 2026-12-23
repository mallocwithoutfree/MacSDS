import Testing
@testable import SDSCore

@Suite("Status push keeper")
struct StatusPushKeeperTests {
    let t0 = ContinuousClock.now

    func at(_ seconds: Double) -> ContinuousClock.Instant { t0 + .milliseconds(Int(seconds * 1000)) }

    @Test("Nothing is due before the pushes were first requested")
    func notStarted() {
        let keeper = StatusPushKeeper()
        #expect(keeper.due(at: at(1000)) == nil)
    }

    @Test("Steady pushes: only the schedule asks again")
    func steady() {
        var keeper = StatusPushKeeper(renewEvery: .seconds(60), quietLimit: .seconds(3))
        keeper.requested(at: at(0))
        var t = 0.04
        while t + 0.5 < 60 {
            keeper.pushed(at: at(t))
            #expect(keeper.due(at: at(t + 0.5)) == nil)
            t += 0.525
        }
        #expect(keeper.due(at: at(60)) == .renew)
        keeper.requested(at: at(60), for: .renew)
        #expect(keeper.due(at: at(60.5)) == nil)
        #expect(keeper.quietRequests == 0)
    }

    @Test("The SDS100's three-minute stop: asked again three seconds after the last push")
    func sds100Stop() {
        // As recorded on the test SDS100: pushes until 178 s, then nothing. (No schedule here, to show
        // the quiet rule on its own.)
        var keeper = StatusPushKeeper(renewEvery: .seconds(3600), quietLimit: .seconds(3))
        keeper.requested(at: at(0))
        var t = 0.04
        while t < 178 { keeper.pushed(at: at(t)); t += 0.525 }
        let last = t - 0.525
        #expect(keeper.due(at: at(last + 2.9)) == nil)
        #expect(keeper.due(at: at(last + 3.0)) == .quiet)
    }

    @Test("A quiet stretch gets one request per quiet limit, not one per tick")
    func noSpam() {
        var keeper = StatusPushKeeper(renewEvery: .seconds(60), quietLimit: .seconds(3))
        keeper.requested(at: at(0))
        keeper.pushed(at: at(1))
        var requests = 0
        var t = 1.0
        while t <= 20 {
            if let reason = keeper.due(at: at(t)) {
                keeper.requested(at: at(t), for: reason)
                requests += 1
            }
            t += 0.5
        }
        // Quiet from 1 s: asks at 4, 7, 10, 13, 16, 19.
        #expect(requests == 6)
        #expect(keeper.quietRequests == 6)
    }

    @Test("No pushes at all after the first request: asked again after the quiet limit")
    func neverPushed() {
        var keeper = StatusPushKeeper()
        keeper.requested(at: at(0))
        #expect(keeper.due(at: at(2.9)) == nil)
        #expect(keeper.due(at: at(3)) == .quiet)
    }

    @Test("Without a renew schedule, steady pushes are never re-requested")
    func noRenewSchedule() {
        var keeper = StatusPushKeeper(renewEvery: nil, quietLimit: .seconds(3))
        keeper.requested(at: at(0))
        var t = 0.04
        while t < 600 {
            keeper.pushed(at: at(t))
            #expect(keeper.due(at: at(t + 0.5)) == nil)
            t += 0.525
        }
        let last = t - 0.525
        #expect(keeper.due(at: at(last + 2.5)) == nil)
        #expect(keeper.due(at: at(last + 3.0)) == .quiet)
    }
}
