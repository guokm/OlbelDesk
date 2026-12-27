import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/ad_common.dart';
import 'package:flutter_hbb/models/ad_model.dart';
import 'package:flutter_hbb/services/ad_service.dart';

/// Fills the free space between the navigation and the status at the bottom of the sidebar, and
/// shows a promotion there: a card, a single line in small windows, nothing when even that does
/// not fit.
class AdSidebar extends StatelessWidget {
  static const minHeight = 52.0;
  static const cardMinHeight = 156.0;
  static const imageMinHeight = 246.0;

  final AdService? service;
  const AdSidebar({super.key, this.service});

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, space) {
        if (space.maxHeight < minHeight) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.bottomCenter,
          child: AdSlot(
            service: service,
            placement: AdPlacement.sidebar,
            builder: (context, service, ad) => space.maxHeight < cardMinHeight
                ? _line(context, service, ad)
                : _card(
                    context, service, ad, space.maxHeight >= imageMinHeight),
          ),
        );
      });

  Widget _line(BuildContext context, AdService service, Ad ad) {
    final c = AdColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        color: c.background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => service.open(ad),
          child: SizedBox(
            height: 34,
            child: Row(children: [
              const SizedBox(width: 5),
              const AdBadge(),
              const SizedBox(width: 4),
              Expanded(
                child: Tooltip(
                  message: ad.description.isEmpty
                      ? ad.title
                      : '${ad.title}\n${ad.description}',
                  child: Text(ad.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: c.text)),
                ),
              ),
              SizedBox(
                  width: 20,
                  child: AdCloseButton(onPressed: () => service.dismiss(ad))),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _card(
      BuildContext context, AdService service, Ad ad, bool withImage) {
    final c = AdColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Material(
        color: c.background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => service.open(ad),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 6, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const AdBadge(),
                  const Spacer(),
                  AdCloseButton(onPressed: () => service.dismiss(ad)),
                ]),
                if (withImage)
                  AdImage(
                      service: service,
                      ad: ad,
                      width: 148,
                      height: 74,
                      padding: const EdgeInsets.only(top: 4, bottom: 2)),
                const SizedBox(height: 4),
                Text(ad.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: c.text)),
                if (ad.description.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(ad.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, height: 1.35, color: c.muted)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
