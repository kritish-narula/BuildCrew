import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../core/speech.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/media.dart';

/// First-run walkthrough: 3 big picture slides per role (customer / worker / contractor), each with a read-aloud button.
/// Workers hear every slide automatically (unless they turned auto-read off). Shown once after the first sign-in
/// (see the router gate in main.dart) and re-openable from Profile -> "How the app works" with [reopen].
class WalkthroughScreen extends StatefulWidget {
  const WalkthroughScreen({super.key, required this.state, required this.kind, this.reopen = false});
  final AppState state;

  /// `worker`, `customer` or `contractor`.
  final String kind;

  /// Opened from Profile (pushed on top): closing just pops, nothing is marked.
  final bool reopen;

  static const slides = 3;

  @override
  State<WalkthroughScreen> createState() => _WalkthroughScreenState();
}

class _SlideArt {
  const _SlideArt(this.main, this.color, this.orbit);
  final IconData main;
  final Color color;
  final List<IconData> orbit;
}

const _art = <String, List<_SlideArt>>{
  'customer': [
    _SlideArt(Icons.add_a_photo_rounded, BC.brand, [Icons.mic_rounded, Icons.photo_camera_rounded, Icons.edit_note_rounded]),
    _SlideArt(Icons.request_quote_rounded, BC.info, [Icons.star_rounded, Icons.verified_rounded, Icons.currency_rupee_rounded]),
    _SlideArt(Icons.verified_user_rounded, BC.money, [Icons.lock_rounded, Icons.star_rate_rounded, Icons.payments_rounded]),
  ],
  'worker': [
    _SlideArt(Icons.place_rounded, BC.brand, [Icons.handyman_rounded, Icons.bolt_rounded, Icons.photo_camera_rounded]),
    _SlideArt(Icons.currency_rupee_rounded, BC.info, [Icons.record_voice_over_rounded, Icons.touch_app_rounded, Icons.send_rounded]),
    _SlideArt(Icons.account_balance_wallet_rounded, BC.money, [Icons.bolt_rounded, Icons.check_circle_rounded, Icons.phone_android_rounded]),
  ],
  'contractor': [
    _SlideArt(Icons.groups_rounded, BC.brand, [Icons.engineering_rounded, Icons.construction_rounded, Icons.add_circle_rounded]),
    _SlideArt(Icons.event_available_rounded, BC.info, [Icons.how_to_reg_rounded, Icons.schedule_rounded, Icons.place_rounded]),
    _SlideArt(Icons.receipt_long_rounded, BC.money, [Icons.lock_rounded, Icons.picture_as_pdf_rounded, Icons.payments_rounded]),
  ],
};

/// (title, body) of slide [i] for [kind].
(String, String) walkthroughText(L l, String kind, int i) => switch ((kind, i)) {
      ('worker', 0) => (l.i2WalkWorker1T, l.i2WalkWorker1B),
      ('worker', 1) => (l.i2WalkWorker2T, l.i2WalkWorker2B),
      ('worker', _) => (l.i2WalkWorker3T, l.i2WalkWorker3B),
      ('contractor', 0) => (l.i2WalkContractor1T, l.i2WalkContractor1B),
      ('contractor', 1) => (l.i2WalkContractor2T, l.i2WalkContractor2B),
      ('contractor', _) => (l.i2WalkContractor3T, l.i2WalkContractor3B),
      (_, 0) => (l.i2WalkCustomer1T, l.i2WalkCustomer1B),
      (_, 1) => (l.i2WalkCustomer2T, l.i2WalkCustomer2B),
      _ => (l.i2WalkCustomer3T, l.i2WalkCustomer3B),
    };

class _WalkthroughScreenState extends State<WalkthroughScreen> {
  final _pc = PageController();
  int _i = 0;
  bool _closing = false;

  String get _lang => widget.state.language ?? 'hi';
  List<_SlideArt> get _slides => _art[widget.kind] ?? _art['customer']!;

  @override
  void initState() {
    super.initState();
    // Workers may not read: the first slide speaks by itself (the Profile "read aloud" switch still applies).
    if (widget.kind == 'worker') WidgetsBinding.instance.addPostFrameCallback((_) => _autoSpeak(0));
  }

  @override
  void dispose() {
    _pc.dispose();
    _auto?.stop();
    AudioFocus.instance.release(this);
    super.dispose();
  }

  AutoRead? _auto;

  void _autoSpeak(int i) {
    if (!mounted || widget.kind != 'worker') return;
    _auto?.cancel();
    final (t, b) = walkthroughText(L.of(context), widget.kind, i);
    _auto = ReadAloud.auto('$t. $b', _lang, owner: this);
  }

  Future<void> _finish() async {
    if (_closing) return;
    _closing = true;
    await AudioFocus.instance.stopAll();
    if (widget.reopen) {
      if (mounted) Navigator.of(context).pop();
    } else {
      await widget.state.markIntroSeen(widget.kind); // the router gate then opens the role's home
    }
  }

  void _next() {
    tapFeedback();
    if (_i >= WalkthroughScreen.slides - 1) {
      _finish();
    } else {
      _pc.nextPage(duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final last = _i >= WalkthroughScreen.slides - 1;
    final (title, body) = walkthroughText(l, widget.kind, _i);
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 0),
            child: Row(children: [
              ReadButton(text: '$title. $body', lang: _lang, size: 44),
              const Spacer(),
              TextButton(
                key: const ValueKey('walkSkip'),
                onPressed: _finish,
                style: TextButton.styleFrom(minimumSize: const Size(64, 48), foregroundColor: BC.inkSoft),
                child: Text(l.i2WalkSkip, style: context.tt.titleMedium!.copyWith(color: BC.inkSoft)),
              ),
            ]),
          ),
          Expanded(
            child: PageView.builder(
              controller: _pc,
              itemCount: WalkthroughScreen.slides,
              onPageChanged: (i) {
                setState(() => _i = i);
                _auto?.cancel();
                AudioFocus.instance.stopAll(); // the previous slide must not keep talking
                _autoSpeak(i);
              },
              itemBuilder: (ctx, i) {
                final (t, b) = walkthroughText(l, widget.kind, i);
                return _SlidePage(art: _slides[i], index: i, title: t, body: b);
              },
            ),
          ),
          Semantics(
            label: l.i2WalkStep(_i + 1, WalkthroughScreen.slides),
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  for (var k = 0; k < WalkthroughScreen.slides; k++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      width: k == _i ? 28 : 10,
                      height: 10,
                      decoration: BoxDecoration(color: k == _i ? BC.brand : BC.line, borderRadius: BorderRadius.circular(5)),
                    ),
                ]),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: PrimaryButton(
              key: const ValueKey('walkNext'),
              big: true,
              icon: last ? Icons.check_rounded : Icons.arrow_forward_rounded,
              label: last ? l.i2WalkStart : l.i2WalkNext,
              onPressed: _next,
            ),
          ),
        ]),
      ),
    );
  }
}

class _SlidePage extends StatelessWidget {
  const _SlidePage({required this.art, required this.index, required this.title, required this.body});
  final _SlideArt art;
  final int index;
  final String title, body;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (ctx, c) {
          // The picture takes what the words leave: never taller than 240, never taller than 42% of the page.
          final size = (c.maxHeight * 0.42).clamp(96.0, 240.0).toDouble();
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: c.maxHeight - 16),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                ExcludeSemantics(child: _Illustration(art: art, size: size, step: index + 1)),
                const SizedBox(height: 20),
                Semantics(
                  header: true,
                  child: Text(title, textAlign: TextAlign.center, style: ctx.tt.headlineMedium),
                ),
                const SizedBox(height: 10),
                Text(body, textAlign: TextAlign.center, style: ctx.tt.bodyLarge!.copyWith(color: BC.inkSoft, fontSize: 17)),
              ]),
            ),
          );
        },
      );
}

/// A big soft circle with the main icon, three small icons around it and the step number: pictures first, words second.
class _Illustration extends StatelessWidget {
  const _Illustration({required this.art, required this.size, required this.step});
  final _SlideArt art;
  final double size;
  final int step;

  @override
  Widget build(BuildContext context) {
    final small = size * 0.27;
    Widget bubble(IconData icon, Alignment at) => Align(
          alignment: at,
          child: Container(
            width: small,
            height: small,
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(color: art.color.withValues(alpha: 0.35), width: 2),
              boxShadow: BC.softShadow,
            ),
            child: Icon(icon, color: art.color, size: small * 0.52),
          ),
        );
    return SizedBox(
      width: size,
      height: size,
      child: Stack(children: [
        Center(
          child: Container(
            width: size * 0.78,
            height: size * 0.78,
            decoration: BoxDecoration(color: art.color.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: Icon(art.main, color: art.color, size: size * 0.4),
          ),
        ),
        bubble(art.orbit[0], const Alignment(-0.95, -0.55)),
        bubble(art.orbit[1], const Alignment(0.98, -0.1)),
        bubble(art.orbit[2], const Alignment(-0.3, 0.98)),
        Align(
          alignment: const Alignment(0.7, -0.92),
          child: Container(
            width: small * 0.85,
            height: small * 0.85,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: art.color, shape: BoxShape.circle),
            child: Text('$step', style: TextStyle(color: Colors.white, fontSize: small * 0.45, fontWeight: FontWeight.w800, height: 1.1)),
          ),
        ),
      ]),
    );
  }
}
