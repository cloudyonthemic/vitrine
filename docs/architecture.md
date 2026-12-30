# How it works

Vitrine is a small app in three parts, so the rules for editing can be tested without a screen, a camera or a Mac app around them.

| Folder | What | Language |
| --- | --- | --- |
| `core/` | The edit document and its rules: cuts, zooms, layouts, words, undo. No access to the system | Blood |
| `app/` | Windows and state | Blood |
| `engine/` | Recording, drawing, playback, export, speech | Swift and Metal |
| `engine/Updater/` | Updates, a library of its own | Swift, over Sparkle |

The app owns the edit document. After each change it sends the whole document to the engine as JSON, through the C functions in
`engine/Sources/Bridge.swift`. The engine answers with events through a pipe, and with pictures that the window
shows without copying them.

## A recording

Each source is a separate file that starts at the same moment: the screen without its pointer, the camera, the microphone and the Mac's
sound. The pointer's path, its shapes, clicks and shortcuts go into `events.json`. That's why all of them
can still be changed later.

## One way to draw

The preview and the export use the same compositor, so what you see is what you get. Before drawing, `Plan` in
`engine/Sources/Motion.swift` works out where everything is, 120 times for each second of video:

- **The pointer** is smoothed forwards and backwards, so it doesn't lag, and pinned to where it was at each click and drag.
- **The view** follows on a critically damped spring that starts a little early, so that a zoom has arrived when the click happens. It moves only when the pointer nears the edge.
- **The camera** leaves the corner that the pointer is heading for.

`engine/Sources/Shaders.swift` then draws each frame: background, shadow, screen, motion blur, camera and pointer.

## The light around the video

The window is grey glass, and the video lights it. For every frame shown, `Renderer.glow` blurs a small copy of it, and the app
lays that behind the frame. The film in the timeline is made from small frames, asked for only when they're in view.

## Updates

[Sparkle](https://sparkle-project.org) looks for a new version, checks it, puts it in place and opens it. `engine/Updater` is the thin layer over it, and
`app/update.blood` draws what it says in the app's own glass. The engine loads it only if it's in the app, so the tests and the command line
don't need it, and recording works without it.

The list of versions is `appcast.xml`, a file of the newest GitHub release. Both it and the download have to be signed with the key whose
public half is `SUPublicEDKey` in `assets/Info.plist`, so nobody else can send you an update, not even with access to the GitHub account.

To build it, run the tests or try the engine alone, see [Build it yourself](build.md).
