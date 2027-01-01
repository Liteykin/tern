import Foundation
import TernCore
import Testing

struct ScrollGlideTests {
    @Test func singleNotchGlidesSmoothlyAcrossManyFramesAndConservesDistance() {
        var glide = ScrollGlide()
        glide.add(deltaX: 0, deltaY: -3, precise: false, at: 1.0)
        let expected = Int((-3.0 * ScrollGlide.pointsPerLine).rounded())

        var total = 0
        var frames = 0
        var movedFrames = 0
        let dt = 1.0 / 144.0
        while glide.isActive, frames < 200 {
            let step = glide.step(dt: dt)
            #expect(step.dx == 0)
            #expect(step.dy <= 0, "scrolling down must never oscillate upward")
            if step.dy != 0 { movedFrames += 1 }
            total += step.dy
            frames += 1
        }
        #expect(!glide.isActive)
        #expect(movedFrames >= 20, "a single notch should glide cleanly across dozens of 144 Hz frames")
        #expect(abs(total - expected) <= 1, "total scrolled pixels (\(total)) should match target (\(expected))")
    }

    @Test func reversingDirectionCancelsOppositeMomentumImmediately() {
        var glide = ScrollGlide()
        glide.add(deltaX: 0, deltaY: -5, precise: false, at: 1.0)
        _ = glide.step(dt: 1.0 / 144.0)
        #expect(glide.remainingY < 0)

        glide.add(deltaX: 0, deltaY: 2, precise: false, at: 1.03)
        #expect(glide.remainingY > 0)
        let step = glide.step(dt: 1.0 / 144.0)
        #expect(step.dy >= 0)
    }

    @Test func rapidFlicksBuildWeightedMomentumBeyondSingleNotches() {
        var slow = ScrollGlide()
        slow.add(deltaX: 0, deltaY: -2, precise: false, at: 1.0)
        slow.add(deltaX: 0, deltaY: -2, precise: false, at: 2.0)

        var fast = ScrollGlide()
        fast.add(deltaX: 0, deltaY: -2, precise: false, at: 1.0)
        fast.add(deltaX: 0, deltaY: -2, precise: false, at: 1.04)
        fast.add(deltaX: 0, deltaY: -2, precise: false, at: 1.08)

        #expect(abs(fast.remainingY) > 6.0 * ScrollGlide.pointsPerLine)
        #expect(abs(slow.remainingY) == 4.0 * ScrollGlide.pointsPerLine)
    }

    @Test func frameRateIndependenceBetween60HzAnd144Hz() {
        func distanceAfter(seconds: Double, hz: Double) -> Int {
            var glide = ScrollGlide()
            glide.add(deltaX: 0, deltaY: -4, precise: false, at: 0)
            var sum = 0
            let steps = Int((seconds * hz).rounded())
            for _ in 0..<steps { sum += glide.step(dt: 1.0 / hz).dy }
            return sum
        }
        let d60 = distanceAfter(seconds: 0.10, hz: 60)
        let d144 = distanceAfter(seconds: 0.10, hz: 144)
        #expect(abs(d60 - d144) <= 2, "60 Hz (\(d60)) and 144 Hz (\(d144)) should cover the same distance in equal wall time")
    }

    @Test func preciseHiResWheelAndHorizontalAxisGlideCleanly() {
        var glide = ScrollGlide()
        glide.add(deltaX: 24, deltaY: -36, precise: true, at: 0)
        var sumX = 0
        var sumY = 0
        for _ in 0..<180 where glide.isActive {
            let step = glide.step(dt: 1.0 / 144.0)
            #expect(step.dx >= 0 && step.dy <= 0)
            sumX += step.dx
            sumY += step.dy
        }
        #expect(!glide.isActive)
        #expect(abs(sumX - Int((24 * 1.15).rounded())) <= 1)
        #expect(abs(sumY - Int((-36 * 1.15).rounded())) <= 1)
    }

    @Test func resetStopsImmediately() {
        var glide = ScrollGlide()
        glide.add(deltaX: 10, deltaY: -10, precise: false, at: 0)
        #expect(glide.isActive)
        glide.reset()
        #expect(!glide.isActive)
        #expect(glide.step(dt: 1.0 / 144.0) == (0, 0))
    }
}
