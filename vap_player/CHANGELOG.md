## Unreleased

## 2.3.1

- Fix Android edge artifacts on videos whose decoder pads the frame width or
  height. VAPX element masks can still be offset on such videos.
- Require version 2.2.1 of the Android package.

## 2.3.0

- Add `VapPlayback.file`, `VapPlayback.asset`, and `VapPlayback.network`
  to manage playback and select the renderer automatically.
- Share concurrent downloads for the same URI and effective headers. When
  header names differ only in case, the last value wins.
- Keep placeholders finite when a parent leaves an axis unbounded.
- Expose playback readiness, duration, and opt-in final-frame completion.
- Support a widget fit override and bitmap text for composed VAPX slots.
- Update active playback and later plays when the repeat count changes.
- Add `shouldUseVap` to check local files before choosing a renderer.
- Render single-frame VAP and VAPX clips in Flutter. Playback supports
  frame events, timing and repeats, pause and resume, and VAPX taps.
- Display legacy clips with one timed video sample as stills when
  `allowLegacyVap` is enabled.
- Add `refreshResources()` to update a single-frame clip's VAPX slots
  without restarting playback.
- Require version 2.2.0 of the platform interface and platform packages.

## 2.2.0

- Pass each VAPX slot's size from the `vapc` config to the resource
  delegate as `VapResource.width` and `VapResource.height`. On iOS, which
  identifies slots by tag only, a tag shared by slots of different sizes
  stays unsized.
- Require `vap_player_platform_interface` 2.1.0.

## 2.1.1

- Fix Android VAPX playback in texture mode by initializing the rendering
  context before resource shaders and textures are created.

## 2.1.0

- Make all scale types work consistently for platform-view and texture
  renderers, including VAP v1 files that carry no `vapc` config box.
- Read the animation's size, frame count and fps from the mp4 during
  `initialize()`, so `VapPlayerValue.size` and `aspectRatio` can be used for
  layout before playback starts and the animation is fitted correctly from
  its first frame.
- Only clip the renderer for `VapScaleType.centerCrop`, and size it in place
  for the other scale types, to keep cheap layouts off the platform-view
  clipping path.
- Preserve the renderer's identity while its metadata becomes available, so
  an active platform view is not recreated during layout.
- Use Flutter's Swift Package Manager integration exclusively in the iOS
  example project.

## 2.0.1

- Expose typed playback and interaction events through the controller's
  broadcast `events` stream.

## 2.0.0

- Breaking: replace `VapController` and play-scoped sources/options with
  source-bound `VapPlayerController` constructors, explicit `initialize()`,
  parameterless `play()`, and a per-player lifecycle.
- Breaking: expose playback through `VapPlayerValue` state and resource-click
  callbacks, and replace Flutter `BoxFit` configuration with `VapScaleType`.
- Breaking: remove `VapNetworkCache`; asset and network sources are now
  materialized to a Dart-managed local cache before native playback, with
  support for network request headers.
- Add selectable platform-view and texture rendering. Android supports both
  modes; iOS falls back to a platform view for texture requests.
- Add repeat-count and mute controls, detailed config/frame/error state, iOS
  pause/resume, and VAPX text/image resource delegates.

## 1.0.0

- Breaking: replace `VapView` with `VapPlayer`.
- Breaking: replace `playAsset`, `playFile`, and `playNetwork` with one `play(VapSource, options:)` entrypoint.
- Breaking: replace mutable playback setters and separate playback/click streams with play-scoped `VapPlaybackOptions` and one `events` stream.
- Breaking: replace `VapContentMode`/`contentMode` with Flutter `BoxFit` via `VapPlaybackOptions.fit`.
- Breaking: replace the network cache API with `info`, `setMaxBytes`, and `clear`.

## 0.2.0

- Add `VapController.pause()` and `VapController.resume()` playback controls.
- Support safe `VapView` controller handoff at runtime and cancel pending play requests on controller detach.
- Harden controller/view teardown with idempotent disposal and tolerant native view cleanup.
- Align iOS/Android resource fallback behavior and FPS request contract.
- Harden network playback path on Android and iOS with strict HTTP validation (`2xx`), redirect limits (`3`), bounded downloads, and MP4 signature checks before cache promotion.
- Document stable network playback failure codes surfaced through `VapPlaybackEvent.errorCode`.
- Clarify `VapNetworkCache.setAutoEvictionMaxBytes` now governs both cache eviction target and max single network download size (with a `10 MiB` floor).

## 0.1.0

- Initial public release of the federated Flutter VAP plugin.
- Provides `VapView` and `VapController` APIs for Android and iOS playback.
- Supports asset, file, and network VAP sources.
- Adds VAPX tag replacement and async image resolver support.
- Adds playback, click, and error event streams.
- Adds network cache APIs (`VapNetworkCache`) for size, clear, and pruning control.
