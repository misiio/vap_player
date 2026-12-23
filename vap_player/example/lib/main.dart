import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_vap_player/flutter_vap_player.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  runApp(const VapExampleApp());
}

class VapExampleApp extends StatelessWidget {
  const VapExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'vap_player example',
      theme: ThemeData(colorSchemeSeed: Colors.deepPurple),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('vap_player example')),
      body: ListView(
        children: <Widget>[
          ListTile(
            title: const Text('Play a local file once'),
            onTap: () => _open(context, const OneShotPlaybackPage()),
          ),
          ListTile(
            title: const Text('Play a bundled asset once'),
            onTap: () => _open(context, const OneShotPlaybackPage.asset()),
          ),
          if (OneShotPlaybackPage.networkUrl != null)
            ListTile(
              title: const Text('Play a network source once'),
              onTap: () => _open(context, const OneShotPlaybackPage.network()),
            ),
          ListTile(
            title: const Text('Texture mode'),
            subtitle: Text(
              Platform.isIOS
                  ? 'Falls back to PlatformView on iOS'
                  : 'Renders into a Flutter Texture',
            ),
            onTap: () => _open(context, const PlayerPage.texture()),
          ),
          ListTile(
            title: const Text('PlatformView mode'),
            subtitle: const Text('Native view with scale-type switching'),
            onTap: () => _open(context, const PlayerPage.platformView()),
          ),
          ListTile(
            title: const Text('VAPX (mix resources)'),
            subtitle: const Text('Dynamic text and image injection'),
            onTap: () => _open(context, const VapxPage()),
          ),
        ],
      ),
    );
  }

  void _open(BuildContext context, Widget page) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (BuildContext context) => page));
  }
}

/// The demo animations. `test.mp4` has no `vapc` box (a VAP v1 file), so it
/// exercises the path where the animation's size can only come from the mp4
/// header; the others carry a config.
enum DemoSource {
  v1('test.mp4', 'V1'),
  v2('test2.mp4', 'V2'),
  demo('demo.mp4', 'Demo');

  const DemoSource(this.fileName, this.label);

  final String fileName;
  final String label;

  String get assetKey => 'assets/vap/$fileName';
}

enum _OneShotSource { file, asset, network }

class OneShotPlaybackPage extends StatefulWidget {
  const OneShotPlaybackPage({super.key}) : _source = _OneShotSource.file;
  const OneShotPlaybackPage.asset({super.key}) : _source = _OneShotSource.asset;
  const OneShotPlaybackPage.network({super.key})
    : _source = _OneShotSource.network;

  static final networkUrl = _exampleNetworkUrl();

  static Uri? _exampleNetworkUrl() {
    final uri = Uri.tryParse(const String.fromEnvironment('VAP_EXAMPLE_URL'));
    return uri != null &&
            uri.hasAuthority &&
            (uri.scheme == 'https' || uri.scheme == 'http')
        ? uri
        : null;
  }

  final _OneShotSource _source;

  @override
  State<OneShotPlaybackPage> createState() => _OneShotPlaybackPageState();
}

class _OneShotPlaybackPageState extends State<OneShotPlaybackPage> {
  Future<File>? _file;
  int _playCount = 0;
  String _status = 'Loading';
  bool _loop = false;
  bool _muted = false;

  @override
  void initState() {
    super.initState();
    if (widget._source == _OneShotSource.file) _file = _copyDemo();
  }

  Future<File> _copyDemo() async {
    final bytes = await rootBundle.load(DemoSource.v2.assetKey);
    final directory = await Directory.systemTemp.createTemp('vap-example-');
    try {
      return await File('${directory.path}/test2.mp4').writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  @override
  void dispose() {
    _file?.then<void>(
      (file) async => file.parent.delete(recursive: true),
      onError: (Object _, StackTrace _) {},
    );
    super.dispose();
  }

  void _ready(VapPlaybackInfo info) => setState(() => _status = 'Playing');

  void _completed() => setState(() => _status = 'Completed');

  void _failed(VapPlaybackFailure failure) =>
      setState(() => _status = 'Failed (${failure.kind.name})');

  @override
  Widget build(BuildContext context) {
    final key = ValueKey(_playCount);
    final playback = switch (widget._source) {
      _OneShotSource.file => FutureBuilder<File>(
        future: _file,
        builder: (context, snapshot) {
          final file = snapshot.data;
          if (file == null) {
            return Center(child: Text(snapshot.error?.toString() ?? _status));
          }
          return VapPlayback.file(
            file,
            key: key,
            loop: _loop,
            muted: _muted,
            onReady: _ready,
            onCompleted: _completed,
            onError: _failed,
          );
        },
      ),
      _OneShotSource.asset => VapPlayback.asset(
        DemoSource.v2.assetKey,
        key: key,
        loop: _loop,
        muted: _muted,
        onReady: _ready,
        onCompleted: _completed,
        onError: _failed,
      ),
      _OneShotSource.network => VapPlayback.network(
        OneShotPlaybackPage.networkUrl!,
        key: key,
        loop: _loop,
        muted: _muted,
        onReady: _ready,
        onCompleted: _completed,
        onError: _failed,
      ),
    };
    return Scaffold(
      appBar: AppBar(title: Text('VAP playback (${widget._source.name})')),
      body: Column(
        children: [
          Expanded(child: playback),
          Text(_status),
          SwitchListTile(
            title: const Text('Loop'),
            value: _loop,
            onChanged: (value) => setState(() {
              if (value && _status == 'Completed') _status = 'Loading';
              _loop = value;
            }),
          ),
          SwitchListTile(
            title: const Text('Mute'),
            value: _muted,
            onChanged: (value) => setState(() {
              _muted = value;
              _status = 'Loading';
            }),
          ),
          TextButton(
            onPressed: () => setState(() {
              _playCount++;
              _status = 'Loading';
            }),
            child: const Text('Replay'),
          ),
        ],
      ),
    );
  }
}

class PlayerPage extends StatefulWidget {
  const PlayerPage.texture({super.key}) : viewType = VapViewType.textureView;
  const PlayerPage.platformView({super.key})
    : viewType = VapViewType.platformView;

  final VapViewType viewType;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  VapPlayerController? _controller;
  VapScaleType _scaleType = VapScaleType.fitCenter;
  DemoSource _source = DemoSource.v1;

  @override
  void initState() {
    super.initState();
    _createController();
  }

  Future<void> _createController() async {
    final VapPlayerController controller = VapPlayerController.asset(
      _source.assetKey,
      options: VapPlayerOptions(
        viewType: widget.viewType,
        repeatCount: -1,
        scaleType: _scaleType,
        enableOldVersion: true,
      ),
    );
    setState(() {
      _controller = controller;
    });
    await controller.initialize();
    if (!mounted) {
      await controller.dispose();
      return;
    }
    setState(() {});
    await controller.play();
  }

  /// Options are fixed for a controller's lifetime, so changing one means
  /// tearing the player down and building a new one.
  Future<void> _restart() async {
    final VapPlayerController? old = _controller;
    _controller = null;
    setState(() {});
    await old?.dispose();
    await _createController();
  }

  Future<void> _switchScaleType(VapScaleType scaleType) async {
    _scaleType = scaleType;
    await _restart();
  }

  Future<void> _switchSource(DemoSource source) async {
    _source = source;
    await _restart();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final VapPlayerController? controller = _controller;
    final bool isPlatformView = widget.viewType == VapViewType.platformView;
    return Scaffold(
      appBar: AppBar(
        title: Text(isPlatformView ? 'PlatformView mode' : 'Texture mode'),
      ),
      // A gradient background proves the animation's alpha channel works.
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF16222A), Color(0xFF3A6073)],
          ),
        ),
        child: Column(
          children: <Widget>[
            Expanded(
              child: controller == null || !controller.value.isInitialized
                  ? const Center(child: CircularProgressIndicator())
                  : VapPlayer(controller),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    // The size is read from the mp4 during initialize(), so it
                    // is already correct before the first frame renders.
                    if (controller != null)
                      ValueListenableBuilder<VapPlayerValue>(
                        valueListenable: controller,
                        builder: (BuildContext context, VapPlayerValue value, _) {
                          final Size size = value.size;
                          final Size video = value.videoSize;
                          return Text(
                            'size ${size.width.toInt()}×${size.height.toInt()}'
                            '   video ${video.width.toInt()}'
                            '×${video.height.toInt()}'
                            '   ${value.frameCount} frames @ ${value.fps}fps',
                            style: const TextStyle(color: Colors.white70),
                          );
                        },
                      ),
                    const SizedBox(height: 8),
                    SegmentedButton<DemoSource>(
                      segments: <ButtonSegment<DemoSource>>[
                        for (final DemoSource source in DemoSource.values)
                          ButtonSegment<DemoSource>(
                            value: source,
                            label: Text(source.label),
                          ),
                      ],
                      selected: <DemoSource>{_source},
                      onSelectionChanged: (Set<DemoSource> selection) {
                        _switchSource(selection.first);
                      },
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<VapScaleType>(
                      segments: const <ButtonSegment<VapScaleType>>[
                        ButtonSegment<VapScaleType>(
                          value: VapScaleType.fitXY,
                          label: Text('fitXY'),
                        ),
                        ButtonSegment<VapScaleType>(
                          value: VapScaleType.fitCenter,
                          label: Text('fitCenter'),
                        ),
                        ButtonSegment<VapScaleType>(
                          value: VapScaleType.centerCrop,
                          label: Text('centerCrop'),
                        ),
                      ],
                      selected: <VapScaleType>{_scaleType},
                      onSelectionChanged: (Set<VapScaleType> selection) {
                        _switchScaleType(selection.first);
                      },
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        FilledButton(
                          onPressed: () => controller?.play(),
                          child: const Text('Play'),
                        ),
                        FilledButton(
                          onPressed: () => controller?.stop(),
                          child: const Text('Stop'),
                        ),
                        FilledButton(
                          onPressed: (controller?.value.canPause ?? false)
                              ? () => controller?.pause()
                              : null,
                          child: const Text('Pause'),
                        ),
                        FilledButton(
                          onPressed: (controller?.value.canPause ?? false)
                              ? () => controller?.resume()
                              : null,
                          child: const Text('Resume'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class VapxPage extends StatefulWidget {
  const VapxPage({super.key});

  @override
  State<VapxPage> createState() => _VapxPageState();
}

class _VapxPageState extends State<VapxPage> {
  var _recipient = 1;
  var _replay = 0;
  late VapResourceDelegate _resources = _delegateFor(_recipient);

  VapResourceDelegate _delegateFor(int recipient) => VapResourceDelegate(
    resolveText: (_) async => 'Congrats to No.$recipient for winning!',
    resolveImage: (_) async {
      final data = await rootBundle.load('assets/img/head$recipient.png');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    },
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('VAPX (mix resources)')),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF2C003E), Color(0xFF8E2DE2)],
          ),
        ),
        child: Column(
          children: [
            Expanded(
              child: VapPlayback.asset(
                'assets/vap/vapx.mp4',
                key: ValueKey(_replay),
                loop: true,
                resources: _resources,
              ),
            ),
            SafeArea(
              top: false,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FilledButton(
                    onPressed: () => setState(() {
                      _recipient = 3 - _recipient;
                      _resources = _delegateFor(_recipient);
                    }),
                    child: Text('Use recipient ${3 - _recipient}'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: () => setState(() => _replay++),
                    child: const Text('Replay'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
