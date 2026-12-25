import Foundation
import ShizumiCore
import ShizumiDesign
import ShizumiStore
import SwiftUI
import Testing

@testable import ShizumiApp

@MainActor
@Suite("Reduced motion")
struct MotionTests {
    static let tokens = [Motion.feedback, Motion.micro, Motion.content, Motion.structural, Motion.manipulation]

    @Test(
        "the macOS setting and the in-app option add up: either one on reduces motion",
        arguments: [(false, false, false), (true, false, true), (false, true, true), (true, true, true)])
    func combination(system: Bool, app: Bool, reduced: Bool) {
        let isReduced = Motion.isReduced(system: system, app: app)
        #expect(isReduced == reduced)
        // Every token becomes the short fade, and the Home scene stops, whichever side asked for it.
        for token in Self.tokens {
            #expect(Motion.resolved(token, reduced: isReduced) == (reduced ? Motion.reduced : token))
        }
        #expect(
            SceneAnimation.isRunning(isVisible: true, reduceMotion: isReduced, lowPower: false, isFrozen: false)
                == !reduced)
    }

    @Test("the in-app option is off by default and survives a relaunch")
    func persistence() throws {
        let database = try AppDatabase.inMemory()
        let model = try AppModel(database: database, defaults: nil)
        #expect(!model.reducesMotion)
        model.reducesMotion = true
        #expect(try AppModel(database: database, defaults: nil).reducesMotion)
        model.reducesMotion = false
        #expect(try !AppModel(database: database, defaults: nil).reducesMotion)
        #expect(model.errorMessage == nil)
    }
}
