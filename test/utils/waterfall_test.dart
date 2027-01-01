import 'package:PiliPlus/utils/waterfall.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter_test/flutter_test.dart';

SliverConstraints _sliverConstraints(double crossAxisExtent) {
  return SliverConstraints(
    axisDirection: AxisDirection.down,
    growthDirection: GrowthDirection.forward,
    userScrollDirection: ScrollDirection.idle,
    scrollOffset: 0.0,
    precedingScrollExtent: 0.0,
    overlap: 0.0,
    remainingPaintExtent: 800.0,
    crossAxisExtent: crossAxisExtent,
    crossAxisDirection: AxisDirection.right,
    viewportMainAxisExtent: 800.0,
    remainingCacheExtent: 800.0,
    cacheOrigin: 0.0,
  );
}

void main() {
  group('SliverSimpleGridDelegateWithMaxCrossAxisExtent_', () {
    test(
      'transient zero/negative crossAxisExtent returns 1 without poisoning subsequent wide layout',
      () {
        final delegate = SliverSimpleGridDelegateWithMaxCrossAxisExtent_(
          maxCrossAxisExtent: 480.0,
        );

        // Transient 0-width layout pass must never return 0 or cache 0.0.
        expect(delegate.getCrossAxisCount(_sliverConstraints(0.0), 4.0), 1);
        expect(delegate.getCrossAxisCount(_sliverConstraints(-10.0), 4.0), 1);

        // Once wide-screen constraints arrive, multi-column count is computed cleanly.
        expect(delegate.getCrossAxisCount(_sliverConstraints(616.0), 4.0), 2);
        expect(delegate.getCrossAxisCount(_sliverConstraints(1136.0), 4.0), 3);

        // Narrow portrait width collapses to 1, then rotating back to landscape restores multi-column.
        expect(delegate.getCrossAxisCount(_sliverConstraints(411.0), 4.0), 1);
        expect(delegate.getCrossAxisCount(_sliverConstraints(1056.0), 4.0), 3);
      },
    );

    testWidgets(
      'SliverMasonryGrid lays out multi-column tiles after resizing from 0/narrow to wide',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final delegate = SliverSimpleGridDelegateWithMaxCrossAxisExtent_(
          maxCrossAxisExtent: 480.0,
        );
        final widthNotifier = ValueNotifier<double>(0.0);
        addTearDown(widthNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<double>(
                valueListenable: widthNotifier,
                builder: (BuildContext context, double width, _) {
                  return Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: width,
                      height: 800,
                      child: CustomScrollView(
                        slivers: [
                          SliverMasonryGrid(
                            crossAxisSpacing: 4,
                            gridDelegate: delegate,
                            delegate: SliverChildBuilderDelegate(
                              (BuildContext context, int index) => SizedBox(
                                key: ValueKey<int>(index),
                                height: 120,
                              ),
                              childCount: 4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );

        // Resize to wide tablet/landscape width (1000dp -> 3 columns at maxCrossAxisExtent=480).
        widthNotifier.value = 1000.0;
        await tester.pump();

        final Offset item0Pos = tester.getTopLeft(find.byKey(const ValueKey<int>(0)));
        final Offset item1Pos = tester.getTopLeft(find.byKey(const ValueKey<int>(1)));
        final Offset item2Pos = tester.getTopLeft(find.byKey(const ValueKey<int>(2)));

        expect(item0Pos.dx, 0.0);
        expect(item1Pos.dx, greaterThan(300.0));
        expect(item2Pos.dx, greaterThan(600.0));
        expect(item1Pos.dy, item0Pos.dy);
        expect(item2Pos.dy, item0Pos.dy);
      },
    );
  });
}
