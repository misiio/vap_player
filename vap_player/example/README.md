# flutter_vap_player example

Demonstrates asset playback in Android texture and platform-view modes, the
iOS platform-view fallback, scale-type changes, repeat and mute controls, and
VAPX dynamic text/image resources.

Run it with `flutter run` from this directory. VAP rendering on iOS must be
verified on a physical device because the upstream renderer does not render on
the simulator.

On the VAPX page, choose a different recipient while the animation loops.
The new text and image appear on the next iOS pass. Tap **Replay** to start
playback with the new recipient on either platform.

The one-shot examples include a local file and a bundled asset. To show
the network example, launch with a reachable VAP MP4 URL.

```sh
flutter run --dart-define=VAP_EXAMPLE_URL=https://example.com/vap/demo.mp4
```
