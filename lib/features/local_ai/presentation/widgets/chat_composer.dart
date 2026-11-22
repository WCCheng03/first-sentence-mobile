import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../application/voice_input_controller.dart';

/// Mutually exclusive composer modes: typed text or press-and-hold voice.
enum ChatComposerMode { text, voice }

enum _RecordingZone { cancel, voice, text }

/// Bottom input area for the local chat: a text field with a send button or a
/// full-width hold-to-talk button, plus a full-screen recording overlay whose
/// left/center/right zones map to cancel / voice delivery / convert-to-text.
class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.textController,
    required this.focusNode,
    required this.enabled,
    required this.busy,
    required this.recording,
    this.maximumReached = false,
    required this.hintText,
    required this.onSend,
    required this.onStartRecording,
    required this.onFinishRecording,
    required this.onCancelRecording,
    this.initialMode = ChatComposerMode.text,
  });

  final TextEditingController textController;
  final FocusNode focusNode;

  /// Unified availability: canCompose, voice idle and not generating.
  final bool enabled;

  /// Voice pipeline activity (permission request / ASR) shown on the hold
  /// button; it also blocks starting a new press.
  final bool busy;

  /// Whether the voice controller is really recording. The recording overlay
  /// only renders while this is true, so the permission request never shows
  /// it and an already-ended recording collapses it while still pressing.
  final bool recording;

  /// True only after the capture stopped at the configured maximum duration.
  final bool maximumReached;
  final String hintText;
  final ValueChanged<String> onSend;
  final VoidCallback onStartRecording;
  final ValueChanged<VoiceInputDelivery> onFinishRecording;
  final VoidCallback onCancelRecording;
  final ChatComposerMode initialMode;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  late ChatComposerMode _mode = widget.initialMode;
  bool _pressing = false;
  _RecordingZone? _activeZone;
  final GlobalKey _cancelZoneKey = GlobalKey();
  final GlobalKey _voiceZoneKey = GlobalKey();
  final GlobalKey _textZoneKey = GlobalKey();
  final OverlayPortalController _overlayController = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    widget.textController.addListener(_handleTextChanged);
  }

  @override
  void didUpdateWidget(covariant ChatComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.textController, widget.textController)) {
      oldWidget.textController.removeListener(_handleTextChanged);
      widget.textController.addListener(_handleTextChanged);
    }
  }

  @override
  void dispose() {
    widget.textController.removeListener(_handleTextChanged);
    super.dispose();
  }

  void _handleTextChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _setMode(ChatComposerMode mode) {
    if (mode == _mode) {
      return;
    }
    setState(() => _mode = mode);
    if (mode == ChatComposerMode.voice) {
      // Voice mode must never keep the soft keyboard up over the hold button.
      widget.focusNode.unfocus();
    }
  }

  void _handlePressStart(PointerDownEvent event) {
    if (_pressing) {
      return;
    }
    _startRecordingSession();
  }

  void _startRecordingSession() {
    setState(() {
      _pressing = true;
      _activeZone = _RecordingZone.voice;
    });
    _overlayController.show();
    widget.onStartRecording();
  }

  void _handlePressMove(PointerMoveEvent event) {
    if (!_pressing) {
      return;
    }
    final zone = _resolveZone(event.position);
    if (zone != _activeZone) {
      setState(() => _activeZone = zone);
    }
  }

  void _handlePressEnd(PointerUpEvent event) {
    if (!_pressing) {
      return;
    }
    _completePress(_resolveZone(event.position));
  }

  void _handlePressCancel(PointerCancelEvent event) {
    if (!_pressing) {
      return;
    }
    // An interrupted pointer must behave like the cancel zone: no ASR, no
    // message, no assistant turn.
    _completePress(_RecordingZone.cancel);
  }

  void _completePress(_RecordingZone zone) {
    setState(() {
      _pressing = false;
      _activeZone = null;
    });
    _overlayController.hide();
    switch (zone) {
      case _RecordingZone.cancel:
        widget.onCancelRecording();
      case _RecordingZone.voice:
        widget.onFinishRecording(VoiceInputDelivery.voice);
      case _RecordingZone.text:
        widget.onFinishRecording(VoiceInputDelivery.text);
    }
  }

  /// Maps the global pointer position onto the explicit hit rectangles of the
  /// overlay zones; anything else (including a still-building overlay) falls
  /// back to the default voice delivery.
  _RecordingZone _resolveZone(Offset globalPosition) {
    final cancelRect = _rectFor(_cancelZoneKey);
    if (cancelRect != null && cancelRect.contains(globalPosition)) {
      return _RecordingZone.cancel;
    }
    final textRect = _rectFor(_textZoneKey);
    if (textRect != null && textRect.contains(globalPosition)) {
      return _RecordingZone.text;
    }
    final voiceRect = _rectFor(_voiceZoneKey);
    if (voiceRect != null && voiceRect.contains(globalPosition)) {
      return _RecordingZone.voice;
    }
    return _RecordingZone.voice;
  }

  Rect? _rectFor(GlobalKey key) {
    final zoneContext = key.currentContext;
    if (zoneContext == null) {
      return null;
    }
    final box = zoneContext.findRenderObject();
    if (box is! RenderBox || !box.attached) {
      return null;
    }
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal(
      controller: _overlayController,
      overlayChildBuilder: _buildRecordingOverlay,
      child: _buildComposer(context),
    );
  }

  Widget _buildComposer(BuildContext context) {
    final tokens = context.tokens;
    final text = widget.textController.text.trim();
    final canSend = widget.enabled && text.isNotEmpty;
    final holdEnabled = widget.enabled && !widget.busy;
    final textMode = _mode == ChatComposerMode.text;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        IconButton(
          key: const Key('chat-mode-toggle'),
          tooltip: textMode ? '切换到语音' : '切换到文字',
          onPressed: widget.enabled
              ? () => _setMode(
                  textMode ? ChatComposerMode.voice : ChatComposerMode.text,
                )
              : null,
          icon: Icon(
            textMode ? Icons.mic_none_outlined : Icons.keyboard_alt_outlined,
            color: tokens.primary,
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        if (textMode)
          Expanded(
            child: TextField(
              key: const Key('chat-text-input'),
              controller: widget.textController,
              focusNode: widget.focusNode,
              minLines: 1,
              maxLines: 4,
              enabled: widget.enabled,
              decoration: InputDecoration(hintText: widget.hintText),
              onSubmitted: (_) {
                if (canSend) {
                  widget.onSend(text);
                }
              },
            ),
          )
        else
          Expanded(child: _buildHoldButton(holdEnabled: holdEnabled)),
        if (textMode) ...[
          const SizedBox(width: AppSpacing.xs),
          IconButton.filled(
            key: const Key('chat-send'),
            tooltip: '发送',
            onPressed: canSend ? () => widget.onSend(text) : null,
            icon: const Icon(Icons.send),
          ),
        ],
      ],
    );
  }

  Widget _buildHoldButton({required bool holdEnabled}) {
    final tokens = context.tokens;
    final recording = widget.recording;
    return Opacity(
      opacity: holdEnabled || recording ? 1 : 0.45,
      child: Semantics(
        key: const Key('hold-to-talk-semantics'),
        button: true,
        enabled: holdEnabled || recording,
        label: recording ? '录音中' : '按住说话',
        hint: recording
            ? '从录音浮层选择取消、发送语音或转为文字'
            : '双击开始录音。录音后可从浮层选择取消、发送语音或转为文字',
        onTap: holdEnabled ? _startRecordingSession : null,
        excludeSemantics: true,
        child: Tooltip(
          key: const Key('hold-to-talk'),
          message: '按住说话',
          child: Listener(
            behavior: HitTestBehavior.opaque,
            // Move/up/cancel are registered unconditionally on purpose: a
            // down+up pair can both arrive before the post-down rebuild, and a
            // conditionally registered up handler drops the release, leaves
            // _pressing stuck and keeps the overlay open (soft-lock).
            onPointerDown: holdEnabled ? _handlePressStart : null,
            onPointerMove: _handlePressMove,
            onPointerUp: _handlePressEnd,
            onPointerCancel: _handlePressCancel,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              height: 48,
              decoration: BoxDecoration(
                color: recording ? tokens.red : tokens.paperMuted,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: recording ? tokens.red : tokens.line),
              ),
              alignment: Alignment.center,
              child: widget.busy && !recording
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: tokens.primary,
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          recording ? Icons.mic : Icons.mic_none_outlined,
                          size: 18,
                          color: recording ? tokens.onRed : tokens.primary,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          recording ? '松开结束' : '按住说话',
                          style: AppType.body.copyWith(
                            color: recording ? tokens.onRed : tokens.inkSoft,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecordingOverlay(BuildContext context) {
    if (!widget.recording) {
      // Permission request (or a recording that already ended): render
      // nothing so the overlay can never flash or trap a release.
      return const SizedBox.shrink();
    }
    final zone = _activeZone ?? _RecordingZone.voice;
    return Material(
      type: MaterialType.transparency,
      child: Semantics(
        key: const Key('recording-overlay-semantics'),
        liveRegion: true,
        container: true,
        label: '录音中，松开发送，左侧取消，右侧转文字',
        child: ColoredBox(
          key: const Key('recording-overlay'),
          color: Colors.black.withValues(alpha: 0.58),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: Column(
                children: [
                  const Spacer(flex: 5),
                  _RecordingBubble(
                    zone: zone,
                    maximumReached: widget.maximumReached,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: _buildZonePanel(
                          context,
                          _RecordingZone.cancel,
                          key: _cancelZoneKey,
                          zoneKey: const Key('recording-cancel-zone'),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: _buildZonePanel(
                          context,
                          _RecordingZone.voice,
                          key: _voiceZoneKey,
                          zoneKey: const Key('recording-voice-zone'),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: _buildZonePanel(
                          context,
                          _RecordingZone.text,
                          key: _textZoneKey,
                          zoneKey: const Key('recording-text-zone'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    _bottomHintFor(zone),
                    textAlign: TextAlign.center,
                    style: AppType.headline.copyWith(color: Colors.white),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildZonePanel(
    BuildContext context,
    _RecordingZone zone, {
    required Key key,
    required Key zoneKey,
  }) {
    final tokens = context.tokens;
    final selected = _activeZone == zone;
    final visible = zone != _RecordingZone.voice;
    final accent = zone == _RecordingZone.cancel ? tokens.red : tokens.primary;
    final label = switch (zone) {
      _RecordingZone.cancel => '取消',
      _RecordingZone.text => '滑到这里 转文字',
      _RecordingZone.voice => '松开发送',
    };

    return Semantics(
      key: key,
      button: true,
      selected: selected,
      label: switch (zone) {
        _RecordingZone.cancel => '松开取消',
        _RecordingZone.voice => '松开发送',
        _RecordingZone.text => '松开转文字',
      },
      onTap: () => _completePress(zone),
      excludeSemantics: true,
      child: Container(
        key: zoneKey,
        height: 112,
        decoration: BoxDecoration(
          color: !visible
              ? Colors.transparent
              : selected
              ? accent.withValues(alpha: 0.28)
              : Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(56),
          border: visible && selected
              ? Border.all(color: accent.withValues(alpha: 0.6))
              : null,
        ),
        alignment: Alignment.center,
        child: visible
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    zone == _RecordingZone.cancel ? Icons.close : Icons.subject,
                    size: 22,
                    color: selected ? accent : Colors.white,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    label,
                    style: AppType.caption.copyWith(
                      color: selected ? accent : Colors.white,
                    ),
                  ),
                ],
              )
            : const SizedBox.shrink(),
      ),
    );
  }

  String _bottomHintFor(_RecordingZone zone) {
    return switch (zone) {
      _RecordingZone.cancel => '松开取消',
      _RecordingZone.text => '松开转文字',
      _RecordingZone.voice => '松开 发送',
    };
  }
}

class _RecordingBubble extends StatelessWidget {
  const _RecordingBubble({required this.zone, required this.maximumReached});

  final _RecordingZone zone;
  final bool maximumReached;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final canceling = zone == _RecordingZone.cancel;
    final color = canceling ? tokens.red : tokens.primary;
    final foreground = canceling ? tokens.onRed : tokens.onPrimary;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 320,
          height: 152,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(28),
          ),
          alignment: Alignment.center,
          child: maximumReached
              ? Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Text(
                    '已达最长录音时长，松开手指后按所选区域处理',
                    textAlign: TextAlign.center,
                    style: AppType.body.copyWith(color: foreground),
                  ),
                )
              : switch (zone) {
                  _RecordingZone.cancel => Icon(
                    Icons.close,
                    size: 40,
                    color: foreground,
                  ),
                  _RecordingZone.text => Icon(
                    Icons.subject,
                    size: 40,
                    color: foreground,
                  ),
                  _RecordingZone.voice => const _RecordingWaveform(),
                },
        ),
        // A downward pointer connects the recording bubble to the hold zone.
        Icon(
          Icons.arrow_drop_down,
          size: 36,
          color: color.withValues(alpha: 0.92),
        ),
      ],
    );
  }
}

class _RecordingWaveform extends StatelessWidget {
  const _RecordingWaveform();

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: const Size(208, 28), painter: _WaveformPainter());
  }
}

class _WaveformPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;

    final centerY = size.height / 2;
    const bars = 13;
    const spacing = 15.0;
    final totalWidth = (bars - 1) * spacing;
    final startX = (size.width - totalWidth) / 2;

    for (var index = 0; index < bars; index++) {
      final distance = (index - (bars - 1) / 2).abs();
      final height = 6 + (size.height - 14) * (1 - distance / ((bars - 1) / 2));
      final x = startX + index * spacing;
      canvas.drawLine(
        Offset(x, centerY - height / 2),
        Offset(x, centerY + height / 2),
        paint,
      );
    }

    canvas.drawLine(
      Offset(size.width / 2, 2),
      Offset(size.width / 2, size.height - 2),
      paint..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
