import Foundation
import FotonCore

extension ShowController {
    /// Opens the demo show (FotonCore `Show.demo()`) and plays its first cue.
    func loadDemo() {
        startEmptyShow()
        show = Show.demo()
        selectedListID = show.cueLists.first?.id
        if let list = show.cueLists.first { fire(list: list.id, index: 0, fadeOverride: 0) }
        selection = []
        markClean()
        isDemo = true
    }
}
