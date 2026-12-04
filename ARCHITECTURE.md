# Metal architecture

The iOS application and widget are Xcode targets. `Metal/Modules` is a local Swift package. The app links the feature products. The widget links Bridge. The two Xcode targets use the package access name `modules`, so cross-target implementation APIs can use Swift's `package` access without publishing them to other packages.

```text
Metal/
  App/                  AppDelegate, SceneDelegate, Container, PlaybackEvents, Route
  Modules/
    Audio/              DSP/, Models/, Analysis, Decode, Features, Fragments
    Bridge/             Widget snapshots and playback requests
    Core/               AudioFiles, DetailTargets, Files, ListeningEvent, QueueSnapshot
    Design/             Artwork, Burst, Icons, Palette, Shaders
    Index/              Background, Catalog, Checkpoint, Encode, Policy, Progress, Queue, Stages, Worker
    Library/            Artwork, Collections, Metadata, Store, Track, UI/Cell
    Lyrics/             Align, Document, Language, Formats/, Providers/, Recognition, Service, Session, Store, UI/
    Match/              Candidate, Engine, Flow, History, Notification, Ranking, Session, Settings, Taste
    MatchUI/            Customize, Wave
    Player/             Engine, Motion, Queue, Sleep, Transition
    PlayerUI/           TimerSheet
  Resources/            Assets, Data, Fonts, Licenses, Models
  ViewController*.swift UIKit adapters for the storyboard and existing screens
MetalWidgets/            WidgetKit extension
Tests/                  Swift fixtures, simulator checks, Architecture/
Tools/                  Model and dataset tooling
Metal.xcodeproj/         Native target wiring
```

| Target | Depends on | Owner |
| --- | --- | --- |
| Core | — | File operations and persisted event and queue types |
| Design | — | Shared artwork presentation, icons and shader views |
| Bridge | — | App Group snapshot and playback request format |
| Audio | Core | PCM preparation, Core ML adapters, audio features and similarity |
| Library | Core, Design | Library files and in-memory inventory, metadata, playlists and favorites |
| Player | Core | Active audio player, preparation, session, queue, sleep timer and DJ transition |
| PlayerUI | Design | Sleep-timer sheet |
| Match | Core, Audio | Settings, listening history, recommendation session, ranking, taste and invitations |
| Index | Core, Audio | Single analysis worker, cached analyses, stages, checkpoints and background grants |
| Lyrics | Audio, Core | Lookup, parsing, cache, on-device alignment and lookup session |
| MatchUI | Core, Design, Match, Audio | Customize and the Your Vibe wave |

## Source moves

| From | To |
| --- | --- |
| Local file routines in the library controller | `Library/Store.swift`, `Core/AudioFiles.swift`, `Core/Files.swift` |
| Audio player, queue and preparation properties on the controller | `Player/Engine.swift`, `Player/Queue.swift` |
| DJ transition engine | `Player/Transition.swift` |
| Daily Mix candidate and audio profile types | `Match/Candidate.swift`, `Audio/Features.swift` |
| Main Metal Intelligence ranking and preference types | `Match/Engine.swift`, `Match/Ranking.swift`, `Match/Taste.swift` |
| Indexer and app-side analysis dictionaries | `Index/Worker.swift`, `Index/Catalog.swift`, `Index/Checkpoint.swift`, `Index/Stages.swift` |
| Embedded MERT tensor preparation and model prediction | `Audio/Decode.swift`, `Audio/Models/MERT.swift` |
| LyricsCore and controller lookup state | `Lyrics/Document.swift`, `Lyrics/Formats/Timed.swift`, `Lyrics/Parse.swift`, `Lyrics/Session.swift`, `Lyrics/Store.swift` |
| YandexWaveView | `MatchUI/Wave.swift` |

Bundle resource names and their lookup locations are preserved. Existing file names, checkpoint formats, preference keys and incoming routes remain compatible. The legacy names in persisted playback source values and defaults keys are intentional.

## Remaining seams

App.Container creates the feature owners. The storyboard root connects them to UIKit. Player owns audio and queue storage. UIKit still sequences some player actions, including next-track orchestration and playback presentation. Match owns ranking inputs and session state. The app still decides when to request a continuation and how to apply the returned track IDs. Library owns playlists and inventory. App-wide settings still use their shared document, including the favorites and queue snapshot entries.

Index has a single serial worker and a separate background lifecycle. Queue selects the next job. Worker still owns scheduling mechanics and several analysis operations. Library filters, most player presentation, and Lyrics options remain in UIKit adapters. Those areas still have further source separation work.
