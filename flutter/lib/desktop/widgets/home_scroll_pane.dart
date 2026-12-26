import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Let the controls scroll, while keeping the device list's own viewport bounded.
class HomeScrollPane extends StatefulWidget {
  const HomeScrollPane(
      {super.key, required this.header, required this.devices});

  final List<Widget> header;
  final Widget devices;

  @override
  State<HomeScrollPane> createState() => _HomeScrollPaneState();
}

class _HomeScrollPaneState extends State<HomeScrollPane> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const bottom = 16.0;
    return Scrollbar(
      controller: _controller,
      thumbVisibility: true,
      interactive: true,
      thickness: 9,
      radius: const Radius.circular(5),
      child: CustomScrollView(
        controller: _controller,
        scrollBehavior:
            ScrollConfiguration.of(context).copyWith(scrollbars: false),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.header,
              ),
            ),
          ),
          SliverLayoutBuilder(builder: (context, constraints) {
            final remaining = constraints.viewportMainAxisExtent -
                constraints.precedingScrollExtent -
                bottom;
            return SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, bottom),
                child: SizedBox(
                    height: math.max(200.0, remaining), child: widget.devices),
              ),
            );
          }),
        ],
      ),
    );
  }
}
