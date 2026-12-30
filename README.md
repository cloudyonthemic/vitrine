<p align="center"><img src="docs/images/icon.png" width="128" alt="The Vitrine icon: a pointer cut from glass, turned until it reads as a V"></p>
<h1 align="center">Vitrine</h1>
<p align="center"><b>Record your screen, and get a video that already looks edited.</b><br>Free, open source, and everything stays on your Mac.</p>
<p align="center"><a href="https://cloudyonthemic.github.io/vitrine/">Website</a> · <a href="#install">Install</a> · <a href="docs/record.md">Docs</a> · <a href="docs/privacy.md">Privacy</a> · <a href="docs/architecture.md">How it works</a> · <a href="CONTRIBUTING.md">Contribute</a></p>

<img src="docs/images/editor.png" alt="The editor: the video in the middle, its look on the right, and the timeline as a strip of film below">

Vitrine zooms in where you click, smooths the pointer, and puts it all on a background. Then you change what you like. This is what comes out, with nothing drawn by hand:

<img src="docs/images/demo.gif" alt="A made-up gallery app being used. The picture zooms in on each click, captions follow the voice, and a camera sits in the corner.">

## What you get

**Zooms made for you.** Clicks and typing become zooms that follow the pointer. Move, resize or delete any of them, or point one at a fixed place.

**A pointer worth watching.** It's recorded apart from the picture, so you can resize it, smooth it or restyle it afterwards. It always lands exactly on its clicks.

**Your camera and voice.** The camera moves out of the pointer's way and shrinks during zooms. Fill the frame with it, put it beside the screen, or stand in front of the screen.

**Editing by words.** Turn speech into text on your Mac, then click a word to cut it. Remove every "um" in one go, shorten pauses, and add captions.

<img src="docs/images/words.png" alt="The Words page. The word um is struck out and gone from the video, and a caption follows the voice.">

**Twelve wallpapers named after pigments,** or your own colour or picture, in any shape from 16:9 to 9:16.

**MP4, HEVC, ProRes or GIF,** up to 4K at 60 frames a second.

<img src="docs/images/library.png" alt="The library: the newest recording large, in its own light, and the earlier ones below">

A *vitrine* is the glass case that a museum shows things in.

## Install

You need an Apple silicon Mac with **macOS 26** or later.

1. Download [**Vitrine.dmg**](https://github.com/cloudyonthemic/vitrine/releases/latest/download/Vitrine.dmg), open it, and drag Vitrine to Applications.
2. Open Vitrine. macOS says it can't check the app, because it isn't signed with an Apple Developer ID. Click **Done**, not Move to Trash.
3. Go to **System Settings › Privacy & Security**, scroll down to the message about Vitrine, and click **Open Anyway**.
4. Click **Allow** in Vitrine and turn it on in System Settings. Back in Vitrine, click **Reopen Vitrine**.

You do this once. After that, Vitrine [updates itself](docs/install.md#update) when you say so.

Or [build it yourself](docs/build.md).

## Use it

Press **⌃⌥R** anywhere, choose a display, window, area or iPhone, and press it again to stop. The editor opens with the zooms in place. Click **Export** when you like what you see.

<img src="docs/images/bar.png" alt="The recording bar: Display, Window, Area and iPhone, then the camera, microphone and sound">

No recording yet? **Try a sample** makes a short one to play with.

| | |
| --- | --- |
| [Install](docs/install.md) | Permissions, updating and removing |
| [Record](docs/record.md) | What you can record, and what goes with it |
| [Edit](docs/edit.md) | The timeline, zooms, background, pointer, camera and sound |
| [Edit by words](docs/words.md) | Cutting by transcript, and captions |
| [Export](docs/export.md) | Formats and sizes |
| [Keyboard shortcuts](docs/shortcuts.md) | |
| [Troubleshooting](docs/troubleshooting.md) | |
| [How it works](docs/architecture.md) | For anyone reading the code |
| [Build it yourself](docs/build.md) | |

## Where it stands

Vitrine is new. These parts are written but haven't been tried on real hardware yet, so expect rough edges:

- blurring or removing what's behind you on camera
- recording an iPhone or iPad

Reports are very welcome.

## Licence

[MIT](LICENSE). Updates are installed by [Sparkle](https://sparkle-project.org), which is under the MIT licence too. Vitrine isn't connected to Screen Studio or any other recorder.
