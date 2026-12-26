import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/ad_common.dart';
import 'package:flutter_hbb/models/ad_model.dart';
import 'package:flutter_hbb/services/ad_service.dart';

/// One line at the bottom of the home page, or a recommendation on the about page.
class AdBanner extends StatelessWidget {
  static const height = 64.0;

  final AdPlacement placement;
  final EdgeInsets margin;
  final AdService? service;

  const AdBanner(
      {super.key,
      this.placement = AdPlacement.homeBanner,
      this.margin = EdgeInsets.zero,
      this.service});

  @override
  Widget build(BuildContext context) => AdSlot(
      service: service,
      placement: placement,
      builder: (context, service, ad) => _banner(context, service, ad));

  Widget _banner(BuildContext context, AdService service, Ad ad) {
    final c = AdColors.of(context);
    return Padding(
      padding: margin,
      child: Material(
        color: c.background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => service.open(ad),
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                AdImage(
                    service: service,
                    ad: ad,
                    width: 84,
                    height: 44,
                    padding: const EdgeInsets.only(right: 12)),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        const AdBadge(),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(ad.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: c.text)),
                        ),
                      ]),
                      if (ad.description.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(ad.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  TextStyle(fontSize: 11.5, color: c.muted)),
                        ),
                    ],
                  ),
                ),
                if (ad.button.isNotEmpty) ...[
                  const SizedBox(width: 10),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 12)),
                    onPressed: () => service.open(ad),
                    child:
                        Text(ad.button, style: const TextStyle(fontSize: 12)),
                  ),
                ],
                const SizedBox(width: 4),
                AdCloseButton(onPressed: () => service.dismiss(ad)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
