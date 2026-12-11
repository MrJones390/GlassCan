# Glass Can

Bring back an old school trash can that sits in the lower right or wherever you want on your Mac's screen, so you can drag items into it without needing the dock. 

- **Drop files or folders on it** to move them to the Trash. "Put Back" still works.
- **Drop a disk on it** to eject it, just like the Dock.
- **Click it** to open the Trash. **Drag it** anywhere; it remembers the spot.
- **Liquid Glass look** on macOS 26 and later (turn it off from the right-click menu).
- **Hides itself** while a video or app is full screen.
- **Right-click** for Empty Trash, display choice, Open at Login and more.

Free and open source. If it saves you time, you can [buy me a coffee on Ko-fi](https://ko-fi.com/MrJones390).

## Install

1. Download `GlassCan-1.0.0.zip` from the [latest release](https://github.com/MrJones390/GlassCan/releases/latest) and double-click it.
2. Drag **Glass Can** into your **Applications** folder.
3. Open it. Because Glass Can isn't signed with a paid Apple developer certificate yet, macOS will say it can't verify the app:
   - Click **Done** (or **OK**).
   - Open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** next to the Glass Can message.
   - Confirm with your password or Touch ID. You only have to do this once.
4. When asked whether Glass Can may control **Finder**, click **Allow**. That's what keeps "Put Back" working.

The can appears in the bottom-right corner of your screen and starts automatically when you log in. Turn that off with right-click › **Open at Login**.

Requires macOS 14 Sonoma or later. Works on Apple Silicon and Intel Macs.

## Uninstall

Right-click the can › **Quit Glass Can**, then delete **Glass Can** from Applications and this file if it exists:
`~/Library/LaunchAgents/io.github.glasscan.GlassCan.plist`

## Privacy

Glass Can has no network access, no analytics and no tracking. It only talks to Finder, to move the things you drop on it to the Trash. You can read every line of it in [`main.swift`](main.swift).

## Build it yourself

You need Xcode or the Command Line Tools (`xcode-select --install`).

```
./build.sh            # builds build/Glass Can.app and a release zip
./build.sh --install  # also installs it to ~/Applications and starts it
```

## License

MIT. See [LICENSE](LICENSE).
