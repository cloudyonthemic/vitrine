# Troubleshooting

What to do when something doesn't work. If your problem isn't here, [open an issue](https://github.com/cloudyonthemic/vitrine/issues).

## You allowed screen recording, but Vitrine can't record yet

macOS applies the permission the next time Vitrine opens. Click **Reopen Vitrine**, or choose Quit Vitrine in the menu bar and open it again. Closing the window isn't enough.

## It asks for screen recording again after an update

This is expected once, when you go from version 0.2 to a later one. In **System Settings › Privacy & Security › Screen & System Audio Recording**, select Vitrine and click **−**. Then open Vitrine and allow it again. Later versions share one signature, so macOS should keep the permission.

## Vitrine couldn't update

- Check that Vitrine is in your Applications folder. It can't replace itself while it runs from the disk image or from Downloads.
- Check that you're online, and try **Check for Updates…** again.
- Click **Download it yourself**, and drag the new version over the old one. Quit Vitrine first.

If it says that the update is improperly signed, don't install it, and [tell us](https://github.com/cloudyonthemic/vitrine/issues/new/choose).

## macOS won't open the app

Vitrine isn't signed with an Apple Developer ID. Open it once, click **Done**, and then click **Open Anyway** in **System Settings › Privacy & Security**. [Install](install.md) has every step.

## Shortcuts aren't shown in the video

Allow Vitrine in **System Settings › Privacy & Security › Input Monitoring**, and turn on **Record keyboard shortcuts** in the bar's options. Then record again: shortcuts that weren't recorded can't be added later.

## ⌃⌥R does nothing

Another app may be using it. Start from the V in the menu bar instead.

## An iPhone doesn't appear

Connect it with a cable, unlock it, and tap **Trust**. It can take a few seconds to appear in the bar.

## Something else

[Report it on GitHub](https://github.com/cloudyonthemic/vitrine/issues/new/choose). Say which version of macOS you have and what you did just before.
