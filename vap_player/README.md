# flutter_vap_player

A federated Flutter plugin for playing [Tencent VAP](https://github.com/Tencent/vap)
(Video Animation Player) alpha-video animations on **Android** and **iOS**,
including **VAPX** (mix/fusion) dynamic text and image injection.

## Play a VAP clip

Give `VapPlayback.file` a local VAP MP4 and the layout constraints you would
give an image. It owns playback and selects the renderer for both still
and animated VAP.

```dart
import 'package:flutter_vap_player/flutter_vap_player.dart';

VapPlayback.file(
  cachedFile,
  key: ValueKey(replayCount),
  onReady: (info) => showMediaSize(info.size),
  onCompleted: dismissEffect,
  onError: (failure) => showFallback(failure.kind),
);
```

For a widget created with `VapPlayback.file`, `widget.file` returns the
original `File`. Reading it on an asset or network widget throws `StateError`.

The default fit is `BoxFit.contain`. Set `muted: true` to silence audio.
Changing `muted` starts a new run with the new setting.
Set `loop: true` to repeat an animation or hold a still. A loop reports
readiness once and skips the success callback while repeating. Turning off
looping lets the active Android animation finish and starts a fresh one-shot
for native iOS playback. A still stays visible for a fresh authored frame
interval. Turning looping on after completion replays the clip.
Mounted iOS loops recover from native view detachment while the widget
remains mounted.
Use `allowLegacyVap: true` for a known legacy VAP file without a VAP
config. Change the key to replay the same source. A fit, size, or callback
change keeps the existing playback. Use `VapPlayerController` and
`VapPlayer` for imperative control.

For bundled or remote clips, use the same playback options with the
corresponding constructor.

```dart
VapPlayback.asset('assets/vap/demo.mp4');
VapPlayback.asset('assets/vap/demo.mp4', package: 'my_media_package');
VapPlayback.network(
  Uri.parse('https://example.com/vap/demo.mp4'),
  headers: {'X-Clip-Variant': 'intro'},
);
```

Network requests snapshot the supplied headers. Header name casing and map
order do not affect cache identity when effective values match. If a header
name appears with different casing, the last supplied value wins. Each URI
and header value combination
has its own download, and concurrent requests for that combination share it.
Use a versioned URI when the bytes at a remote location change.

### Fill VAPX slots

Keep the delegate on your widget's `State` and pass it to `VapPlayback`.
Reuse it across rebuilds until the slot content changes.

```dart
final welcomeSlots = VapResourceDelegate(
  resolveText: (slot) async => slot.tag == '[name]' ? 'Mina' : null,
  resolveImage: (slot) async => slot.tag == '[photo]' ? avatarPng : null,
);

VapPlayback.asset('assets/vap/welcome.mp4', resources: welcomeSlots);
```

You can pass `resources` to the file and network constructors too. Return
`null` to leave a slot empty. For a still, `resolveTextImage` can provide
encoded PNG or JPEG bytes in place of the default text rendering. Native
playback uses `resolveText` for text slots.

A new delegate updates a still in place and keeps its original deadline.
Native playback snapshots the delegate when it starts resolving slots. On
iOS this happens on each repeat. Change the widget key to request a replay
with the latest delegate on either platform.

## Packages

| Package | Role |
| --- | --- |
| [`flutter_vap_player`](./) | App-facing API (`VapPlayerController`, `VapPlayer` widget) |
| [`vap_player_platform_interface`](../vap_player_platform_interface/) | Shared platform interface |
| [`vap_player_android`](../vap_player_android/) | Android implementation (`io.github.tencent:vap:2.0.28`) |
| [`vap_player_ios`](../vap_player_ios/) | iOS implementation (CocoaPods/SPM `QGVAPlayer`) |

Platform communication uses [pigeon](https://pub.dev/packages/pigeon)
(`@HostApi` for commands, `@FlutterApi` for VAPX resource callbacks, and
`@EventChannelApi` for per-player event streams).

## Rendering modes

| | `VapViewType.textureView` | `VapViewType.platformView` |
| --- | --- | --- |
| Android | ✅ Flutter `Texture` (headless `IAnimView` feeding a `SurfaceTexture`) | ✅ native `AnimView` |
| iOS | ⚠️ falls back to platform view | ✅ native `QGVAPWrapView` |

The iOS VAP renderer draws directly into an on-screen `CAMetalLayer`, so a
true Flutter texture is not possible there without forking the renderer;
requesting `textureView` on iOS silently uses a platform view instead.

A clip whose `vapc` declares one frame uses a Flutter image on Android
and iOS. The plugin extracts the packed frame once per controller and
composes the transparent image and any VAPX slots in Flutter.

## Usage

```dart
import 'package:flutter_vap_player/flutter_vap_player.dart';

final controller = VapPlayerController.asset(
  'assets/vap/demo.mp4',
  options: const VapPlayerOptions(
    viewType: VapViewType.textureView, // Android texture; iOS platform view
    repeatCount: 0,                    // 0 = once, n = n+1 plays, -1 = loop
    scaleType: VapScaleType.fitCenter,
  ),
);
await controller.initialize();
// ...
VapPlayer(controller, fit: BoxFit.contain) // in your widget tree
// ...
await controller.play();
```

Sources: `VapPlayerController.asset`, `.file`, and `.networkUrl` (assets and
network URLs are materialized to a local cache file first — the native VAP
libraries only play local files).

`VapPlayer.fit` overrides the controller's `scaleType` for layout. Stills
support every `BoxFit` using the authored display size. Native renderers
map `fill` to stretch, `cover` to crop, and the other fits to contain.
When choosing a renderer for a local file, call the best-effort
`shouldUseVap(file, enableOldVersion: true)` probe. Pass the same
`enableOldVersion` value you intend to give the controller.

### Playback events

`VapPlayerController` exposes a broadcast `events` stream for one-shot
playback and interaction notifications. The stream does not replay earlier
events and closes when the controller is disposed. Use `controller.value` for
the current player state.

```dart
final subscription = controller.events.listen(
  (event) {
    switch (event) {
      case VapCompletedEvent():
        print('playback completed');
      case VapErrorEvent(:final kind, :final code, :final message):
        print('playback failed: $kind $code $message');
      default:
        break;
    }
  },
  onError: (Object error, StackTrace stackTrace) {
    print('event channel failed: $error');
  },
);
```

Read `controller.value.isReady` to learn when playback can be revealed.
Stills become ready on start. Native players with frame events enabled
wait for the start and a visible frame, with a 500 ms timeout from start.
With frame events disabled, native players become ready on start.

Set `enableFrameEvents` and `completeOnLastFrame` to receive a single
completion event when one-shot native playback reaches its known last
frame. Stills complete on their display timer and emit frame zero once
per `play()` when frame events are enabled. `VapErrorEvent.kind` identifies
platform, unsupported-format, and still decoding failures.

### VAPX (mix resources)

```dart
VapPlayerOptions(
  resourceDelegate: VapResourceDelegate(
    resolveText: (resource) async => 'text for ${resource.tag}',
    resolveImage: (resource) async => await loadPngBytes(resource.tag),
    resolveTextImage: (resource) async => await renderTextPng(resource),
  ),
  onResourceClick: (resource) => print('tapped ${resource.tag}'),
)
```

`resolveImage` and `resolveTextImage` return encoded PNG/JPEG bytes. For
stills, `resolveTextImage` takes precedence over `resolveText`, and the
original `resolveImage` fallback is available when neither text callback
is supplied. Native playback uses `resolveText` for text slots. A slow
or missing delegate leaves the slot empty. Call
`await controller.refreshResources()` to recompose a still after its
slot data changes. Native playback resolves resources when it starts.

## Platform notes

- Check `value.canPause` before calling `pause()` or `resume()`. They
  work for native iOS playback and single-frame clips on both platforms.
- Single-frame clips play silently and honor the FPS override and repeat
  count. A visible still gets its full interval from first paint.
  Offstage clips can also complete.
- `controller.duration` reports the duration of one play when timing is
  available. Stills preserve fractional frame intervals to microsecond
  precision. Native frame timing is rounded up to a millisecond.
- `setRepeatCount()` updates active and future playback. A repeat change
  during active native iOS playback restarts the animation.
- `play()` always restarts from the first frame (VAP has no prepare/seek
  step). `initialize()` reads the animation's size from the mp4, so
  `value.size` and `value.aspectRatio` are usable for layout before
  playback starts; the platform refines the rest (`frameCount`, `fps`)
  once it has parsed the file.
- VAP v1 files — plain alpha mp4s with no `vapc` box, played with
  `enableOldVersion: true` — are assumed to be split horizontally with the
  alpha channel on the left, which is what VAP's default video mode
  expects on both platforms. Their `frameCount` and `fps` stay 0 on iOS.
- Per-frame progress events are opt-in
  (`VapPlayerOptions.enableFrameEvents`) to limit channel traffic.
- Resource-click events work for single-frame clips and for multi-frame
  clips in platform-view mode.
- iOS mute changes apply at the next play/loop start.
- Test multi-frame VAP playback on an iOS device for native Metal rendering.

## Example

`example` demonstrates all three modes: Texture, PlatformView, and VAPX with
dynamic text/images. The Texture and PlatformView pages switch between scale
types and between a v1 and a v2 source file, and report the animation size
read from the mp4.

## Development

```sh
# Regenerate pigeon bindings after editing pigeons/messages.dart:
cd vap_player_android && dart run pigeon --input pigeons/messages.dart
cd vap_player_ios && dart run pigeon --input pigeons/messages.dart

# Run tests:
cd vap_player && flutter test
cd vap_player_android && flutter test
cd vap_player_ios && flutter test

# Build the example:
cd vap_player/example
flutter build apk --debug
flutter build ios --no-codesign --debug
```
