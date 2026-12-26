import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/ad_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/services/ad_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

AdService? _service;

/// The promotions of this app, or null when this build has none. Main window only.
AdService? get adService => _service;

bool get promotionsWanted =>
    bind.mainGetLocalOption(key: kOptionShowPromotions) != 'N';

/// Starts loading promotions if this build is configured for them and the user has not turned
/// them off. Returns at once.
Future<void> startAds() async {
  if (_service != null) return;
  const settings = AdSettings.fromEnvironment;
  if (!settings.enabled) return;
  final service = AdService(
    settings: settings,
    store: DirectoryAdStore(() async => Directory(
        '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}promotions')),
    platform: Platform.operatingSystem,
    version: await bind.mainGetVersion(),
    openUrl: (url) => launchUrl(url, mode: LaunchMode.externalApplication),
  );
  if (!service.isConfigured) {
    debugPrint('Promotions: incomplete or invalid build settings');
    service.dispose();
    return;
  }
  _service = service;
  adServiceReady.value = service;
  if (promotionsWanted) await service.start();
}

final adServiceReady = ValueNotifier<AdService?>(null);

Future<void> setPromotionsWanted(bool wanted) async {
  await bind.mainSetLocalOption(
      key: kOptionShowPromotions, value: wanted ? '' : 'N');
  if (wanted) {
    await _service?.start();
  } else {
    _service?.stop();
  }
}

/// Builds [builder] for the promotion of [placement], and nothing at all, no gap either, while
/// there is none.
class AdSlot extends StatelessWidget {
  final AdPlacement placement;
  final Widget Function(BuildContext, AdService, Ad) builder;

  /// For tests. The app's service otherwise.
  final AdService? service;

  const AdSlot(
      {super.key, required this.placement, required this.builder, this.service});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AdService?>(
        valueListenable: adServiceReady,
        builder: (context, ready, _) {
          final service = this.service ?? ready;
          if (service == null) return const SizedBox.shrink();
          return ListenableBuilder(
            listenable: service,
            builder: (context, _) {
              final ad = service.adFor(placement);
              return ad == null
                  ? const SizedBox.shrink()
                  : KeyedSubtree(
                      key: ValueKey(ad.id),
                      child: builder(context, service, ad));
            },
          );
        },
      );
}

class AdColors {
  final Color background, border, text, muted;
  const AdColors._(this.background, this.border, this.text, this.muted);

  factory AdColors.of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const AdColors._(Color(0xFF1F242E), Color(0xFF2B313D),
              Color(0xFFE2E8F0), Color(0xFF94A3B8))
          : const AdColors._(
              Colors.white, MyTheme.line, Color(0xFF1E293B), Color(0xFF64748B));
}

/// The mandatory label.
class AdBadge extends StatelessWidget {
  const AdBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final muted = AdColors.of(context).muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: muted.withOpacity(0.5)),
      ),
      child: Text('推广', style: TextStyle(fontSize: 10, color: muted)),
    );
  }
}

class AdCloseButton extends StatelessWidget {
  final VoidCallback onPressed;
  const AdCloseButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) => IconButton(
        onPressed: onPressed,
        tooltip: '今天不再显示',
        icon: const Icon(Icons.close_rounded, size: 14),
        color: AdColors.of(context).muted,
        splashRadius: 12,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 22, height: 22),
      );
}

/// The image of an ad, or nothing while it is missing or when it cannot be decoded.
class AdImage extends StatelessWidget {
  final AdService service;
  final Ad ad;
  final double width, height;
  final EdgeInsets padding;

  const AdImage(
      {super.key,
      required this.service,
      required this.ad,
      required this.width,
      required this.height,
      this.padding = EdgeInsets.zero});

  @override
  Widget build(BuildContext context) {
    final bytes = service.imageOf(ad);
    if (bytes == null) return const SizedBox.shrink();
    return Image.memory(
      bytes,
      width: width,
      height: height,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      // Decode at the size shown: a small file can hold a huge picture.
      cacheWidth: width.isFinite
          ? (width * MediaQuery.devicePixelRatioOf(context)).round()
          : 1200,
      frameBuilder: (_, child, __, ___) => Padding(
          padding: padding,
          child: ClipRRect(
              borderRadius: BorderRadius.circular(6), child: child)),
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
    );
  }
}
