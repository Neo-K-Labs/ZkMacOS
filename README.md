# ZkMacOS

ZkMacOS brings the free strategy game [Zero-K](https://zero-k.info/) to Apple Silicon Macs. It adds Mac trackpad controls, sharp Retina text, and graphics that run on your Mac's GPU. You'll need **macOS 26 or newer**. Intel Macs aren't supported.

# ⚠️ READ BEFORE PLAYING ⚠️
> 1. **DO NOT send ZkMacOS bug reports to the official Zero-K developers. [File issues in this repository](https://github.com/Neo-K-Labs/ZkMacOS/issues) instead.**
> 2. **ZkMacOS is a third-party client. It is not endorsed by or officially supported by the Zero-K developers.**
> 3. **This port is built on experimental technology and has not been thoroughly tested. Bugs and breakage are to be expected. Understand that risk before putting Elo on the line in a ranked game. If you choose to play using ZkMacOS and your client crashes during a game, that is entirely your fault. You accept responsibility for the resulting loss or rating change.**

**[Download Zero-K for Mac](https://github.com/Neo-K-Labs/ZkMacOS/releases/latest)** · [Install guide](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Installation) · [Wiki](https://github.com/Neo-K-Labs/ZkMacOS/wiki) · [Discord](https://nk.smkt.ca)

## What this adds to Zero-K

You still get the familiar Zero-K lobby, online matches, spectating, and skirmishes against the AI. Here's what the [current download](https://github.com/Neo-K-Labs/ZkMacOS/releases/latest) adds:

| Feature | What it means for you |
| --- | --- |
| Runs natively on Apple Silicon | Download the app and play without Wine, Rosetta, or a separate .NET install. |
| GPU-accelerated graphics | The game uses your Mac's GPU to draw the world. The graphics support is still experimental. |
| Trackpad camera controls | Pan with two fingers, pinch to zoom, or hold Option and swipe with two fingers to tilt. You can adjust sensitivity and momentum or try three-finger tilt. |
| Retina display modes | Pick standard resolution, sharp text and menus, or full Retina if you want the whole game drawn at full resolution. |
| HDR on supported displays | Turn on HDR in Graphics settings for brighter highlights without making the menus brighter. |
| Frame rate controls | New setups start with a 60 FPS cap. You can change it, and updates keep your existing choice. The FPS display shows your frame rate and Retina mode. |
| Drag-to-install Mac app | Drag Zero-K into Applications. The app keeps your settings and downloaded game files separately. |
| Mac launcher | Change graphics and trackpad settings or manage downloaded files before you start the game. |
| Game, map and replay downloads | The app uses ZkLib for available downloads and falls back to Zero-K's usual sources. The lobby shows download progress. |
| Steam sign-in | Use the Steam app on your Mac to sign in, use a Zero-K account instead, or play offline. |
| Mac graphics and input fixes | The port adjusts things like water, reflections, window sizing, and trackpad behavior for macOS. |
| MetalFX upscaling | In the Retina mode that sharpens only text and menus, you can also sharpen the game world without drawing it at full resolution. |
| Neo renderer (experimental) | Called **GPU Resource Sharing** in 202612.12.1 and earlier. This optional graphics setting can cut down on work when drawing each frame. The app uses its standard graphics path if sharing isn't available. |
| DisplayLink | An experimental option that times frames to your display's refresh. It's off by default. |
| Fullscreen around the camera notch | You can use the space beside the notch in fullscreen. Regular fullscreen and windowed play are still available. |
| In-app updates | Automatic updates are on by default. The app waits until you're out of the game before installing an update. |
| Optional chat announcement | Announcing in all-chat that you're on a Mac is off by default. The shared “Playing on MacOS” marker at your commander's starting spot is on by default. |
| Crash and bug reporting | Choose what to send in the launcher settings. See [Privacy](#privacy) for the defaults. |

Some options may be missing from older releases. Optional graphics settings don't always improve performance; results depend on your Mac and display. If you're trying ZkMacOS for the first time, start with a skirmish before taking it into ranked play. See [known issues](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Known-Issues) for problems to watch for.

## Documentation

1. Download **Zero-K-macOS-arm64.dmg** from the [latest release](https://github.com/Neo-K-Labs/ZkMacOS/releases/latest).
2. Open the download, drag **Zero-K** into **Applications**, and open it from there. macOS may block it because the app isn't notarized. The [installation guide](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Installation) shows how to approve a copy you trust, and also covers Homebrew if you prefer it.
3. Click **Play** in the launcher. In the Zero-K lobby, sign in or choose offline play. The lobby downloads the game and maps as you need them, so you'll need internet access for the first setup.

### Playing offline

If the launcher can't reach the lobby or your build is out of date, click **Play Offline**. You can also right-click or hold **Play** and choose **Play Offline** at any time. This skips Steam and disables account sign-in and multiplayer for that session. To go online again, quit the game, click **Check Again** if needed, and launch with **Play**. If your build is incompatible, check for a newer release in Settings.

Campaign and AI skirmish work without internet when the game and maps are already installed. Download the maps you want before disconnecting and leave **Stream Maps** off to keep them. If you still have internet, the usual game and map downloads work without a lobby account.

In **Replays**, choose **Browse ZkLib** to download a replay in your browser. Choose **Open Replay…** to import a local `.sdfz` and start playback. The replay must match the bundled engine. Missing game or map files require internet access.

For help, see [known issues](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Known-Issues) or [get help](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Getting-Help).

- **Players:** [Change your settings](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Configuration), [troubleshoot a problem](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Troubleshooting), or [report a bug](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Reporting-Bugs).
- **Developers:** Start with the wiki's [development setup](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Development-Setup) and [contribution guide](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Contributing). The wiki covers building, testing, and how the port works.

## Privacy

Public GitHub releases use Sentry to estimate active installations, measure launch reliability and performance, and flag compatibility problems. **Automatic crash and error reports default to on.** The launcher respects saved preferences. Optional files default to off.

Quit the game and use **Settings → Telemetry → Completely disable telemetry** to stop all Sentry collection. Low Data Mode pauses telemetry automatically. It resumes on an unrestricted connection if you left telemetry enabled. Development and self-compiled builds never start Sentry. See the [telemetry guide](TELEMETRY.md) for details.

## AI disclosure

OpenAI Codex was used extensively to help write this port's code, build tools, and documentation. The port has been playtested in long sessions and multiplayer games, but it hasn't been tested on a wide range of Macs.

This disclosure is about ZkMacOS. It doesn't describe how the upstream Zero-K projects were made.

## Licensing and third-party projects

Unless a file says otherwise, original ZkMacOS code, scripts, documentation, configuration defaults, and artwork are licensed under the [GNU General Public License, version 2 or later](LICENSE) (`GPL-2.0-or-later`).

Upstream projects and bundled components keep their own copyrights and licenses, including the upstream launcher's GPL v3 license. See the [third-party notices](THIRD_PARTY.md) and [licensing and credits](https://github.com/Neo-K-Labs/ZkMacOS/wiki/Licensing-and-Credits). The app also includes notices under `Zero-K.app/Contents/Resources/licenses/` and records bundled dependencies and source revisions in `Contents/Resources/`.
