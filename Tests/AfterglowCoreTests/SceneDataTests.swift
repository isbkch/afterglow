import Testing
@testable import AfterglowCore

@Test func emptySceneHasOneValuePerSlotAndMinute() {
    #expect(SceneData.empty.values.count == Slots.count * Slots.bins)
}
