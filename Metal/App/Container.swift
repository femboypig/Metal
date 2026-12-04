import Index
import Library
import Lyrics
import Match
import Player

@MainActor
struct Container {
    let library = Library.Store()
    let player = Player.Engine<Track>()
    let match = Match.Engine()
    let index = Index.Catalog()
    let lyrics = Lyrics.Session()
    let history: Match.History

    init() {
        history = Match.History(root: library.metalRootDirectoryURL)
    }
}
