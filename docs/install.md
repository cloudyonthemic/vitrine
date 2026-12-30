# Install

You need a Mac with **Apple silicon** (M1 or later) and **macOS 26** or later. The download is about 6 MB.

1. Download [Vitrine.dmg](https://github.com/cloudyonthemic/vitrine/releases/latest/download/Vitrine.dmg).
2. Open it, and drag Vitrine onto the Applications folder.
3. Open Vitrine from Applications. macOS says it can't check the app. Click **Done**, not Move to Trash.
4. Go to **System Settings › Privacy & Security**, scroll down to the message about Vitrine, and click **Open Anyway**.

![The installer window: Vitrine on the left, the Applications folder on the right, and a glass arrow between them](images/installer.png)

## Why macOS warns you

Apple checks apps from developers who pay for a yearly membership. Vitrine is free and doesn't have one, so macOS can't say who made it and asks you to decide. You only do this once: updates that Vitrine installs by itself open without asking.

If you'd rather not trust a download, [build it yourself](build.md). To check that the download is the one we published, compare its fingerprint with `Vitrine.dmg.sha256` on the [release page](https://github.com/cloudyonthemic/vitrine/releases/latest):

```sh
shasum -a 256 ~/Downloads/Vitrine.dmg
```

## Let it record the screen

Click **Allow** in Vitrine, and turn on Vitrine in the settings window that opens. Back in Vitrine, click **Reopen Vitrine**: macOS applies the permission only when an app starts.

Everything else is asked for when you first use it, and works without the rest:

| Permission | What it's for |
| --- | --- |
| Screen & System Audio Recording | Recording. Vitrine can't do anything without it |
| Camera | Showing yourself in the video |
| Microphone | Your voice |
| Input Monitoring | Showing shortcuts such as ⌘S in the video |

## Update

Vitrine looks for a new version once a day. When there is one, a button appears at the top of the first page. It shows what's new, and **Update and reopen** installs it. To look now, choose **Check for Updates…** from the V in the menu bar or from the Vitrine menu.

![The update sheet over the library: the new version, what's new in it, and the buttons Skip this version, Later, and Update and reopen](images/update.png)

- Your recordings, edits and settings stay as they are.
- An update never interrupts a recording or an export. It waits until you've finished.
- Before installing, Vitrine checks that the download was signed with our key, and refuses it if it wasn't.
- To stop looking every day, turn off **Check for Updates Daily** in the same menu. [Privacy](privacy.md) says what the check sends.

### From version 0.2

Version 0.2 can't update itself. Quit it with **Quit Vitrine** in the menu bar, [download the new version](https://github.com/cloudyonthemic/vitrine/releases/latest/download/Vitrine.dmg), and drag it over the old one. macOS asks about it once more, and you have to allow screen recording again. If that doesn't work, see [Troubleshooting](troubleshooting.md).

## Remove

Drag Vitrine from Applications to the Trash. Your recordings stay in `~/Movies/Vitrine`. Delete that folder, and `~/Library/Application Support/Vitrine`, to remove everything.
