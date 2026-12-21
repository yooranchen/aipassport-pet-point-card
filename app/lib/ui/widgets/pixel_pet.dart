import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../models/pet_package.dart';
import '../../services/pet_assets.dart';

/// 把内置 `.pet` 资源解码成像素宠物，并循环播放前 4 帧待机动画。
class PixelPet extends StatefulWidget {
  const PixelPet({
    super.key,
    required this.element,
    required this.stage,
    this.size = 120,
    this.animate = true,
  });

  final int element;
  final int stage;
  final double size;
  final bool animate;

  @override
  State<PixelPet> createState() => _PixelPetState();
}

class _PixelPetState extends State<PixelPet> {
  static final Map<String, List<ui.Image>> _cache = <String, List<ui.Image>>{};

  List<ui.Image>? _frames;
  Timer? _timer;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PixelPet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.element != widget.element ||
        oldWidget.stage != widget.stage) {
      _frames = null;
      _load();
    }
  }

  Future<void> _load() async {
    final pet = BuiltInPet.byElement(widget.element) ?? BuiltInPet.all.first;
    final key = '${pet.petId}:${widget.stage}';
    var frames = _cache[key];
    if (frames == null) {
      try {
        final bytes = await pet.load();
        final package = PetPackage.parse(bytes);
        final form = package.form(widget.stage);
        final decoded = <ui.Image>[];
        for (var i = 0; i < form.frameCount; i++) {
          final completer = Completer<ui.Image>();
          ui.decodeImageFromPixels(
            package.rgbaFrame(widget.stage, i),
            form.width,
            form.height,
            ui.PixelFormat.rgba8888,
            completer.complete,
          );
          decoded.add(await completer.future);
        }
        frames = decoded;
        _cache[key] = decoded;
      } on Object catch (error) {
        debugPrint('pet decode failed: $error');
        return;
      }
    }
    if (!mounted) return;
    setState(() => _frames = frames);
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    final frames = _frames;
    if (!widget.animate || frames == null || frames.length < 2) return;
    final idleCount = frames.length >= 4 ? 4 : frames.length;
    _timer = Timer.periodic(const Duration(milliseconds: 320), (_) {
      if (!mounted) return;
      setState(() => _index = (_index + 1) % idleCount);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frames = _frames;
    if (frames == null || frames.isEmpty) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: RawImage(
        image: frames[_index % frames.length],
        fit: BoxFit.contain,
        filterQuality: FilterQuality.none,
      ),
    );
  }
}
