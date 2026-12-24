/// Only the record list was dumped.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/audio/domain/repositories/recording_repository.dart';
import 'package:chaff/features/audio/presentation/cubit/audio_cubit.dart';
import 'package:chaff/features/audio/presentation/pages/audio_page.dart';
import 'package:chaff/features/camera/domain/repositories/camera_repository.dart';
import 'package:chaff/features/camera/presentation/cubit/camera_cubit.dart';
import 'package:chaff/features/camera/presentation/pages/camera_page.dart';
import 'package:chaff/features/playback/domain/repositories/playback_repository.dart';
import 'package:chaff/features/playback/presentation/cubit/playback_cubit.dart';
import 'package:chaff/features/playback/presentation/pages/playback_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

/// The semantics root, reached through the view's own pipeline owner.
SemanticsNode? _root(WidgetTester tester) {
  SemanticsNode? root;
  void visitOwner(PipelineOwner owner) {
    root ??= owner.semanticsOwner?.rootSemanticsNode;
    owner.visitChildren(visitOwner);
  }

  visitOwner(tester.binding.rootPipelineOwner);
  return root;
}

void _walk(SemanticsNode node, void Function(SemanticsNode) fn) {
  fn(node);
  node.visitChildren((child) {
    _walk(child, fn);
    return true;
  });
}

/// Every node that advertises a tap but carries no label.
List<String> _mutePressables(WidgetTester tester) {
  final root = _root(tester);
  if (root == null) return <String>['<no semantics tree at all>'];
  final mute = <String>[];
  _walk(root, (node) {
    final data = node.getSemanticsData();
    if (data.hasAction(SemanticsAction.tap) && data.label.trim().isEmpty) {
      mute.add('${node.rect}');
    }
  });
  return mute;
}

/// Every node that advertises a tap, labelled or not — the denominator, so an
/// empty [_mutePressables] cannot mean "this test looked at nothing".
int _pressables(WidgetTester tester) {
  final root = _root(tester);
  if (root == null) return 0;
  var found = 0;
  _walk(root, (node) {
    if (node.getSemanticsData().hasAction(SemanticsAction.tap)) found++;
  });
  return found;
}

/// Every label in the tree, for asserting which words arrived.
List<String> _labels(WidgetTester tester) {
  final root = _root(tester);
  if (root == null) return <String>[];
  final out = <String>[];
  _walk(root, (node) {
    final label = node.getSemanticsData().label.trim();
    if (label.isNotEmpty) out.add(label);
  });
  return out;
}

class _Recordings implements RecordingRepository {
  @override
  Future<bool> requestMicrophone() async => true;

  @override
  Future<Either<Failure, Unit>> start() async => const Right(unit);

  @override
  Future<Either<Failure, Unit>> stop() async => const Right(unit);

  @override
  Future<bool> keep() async => true;

  @override
  Future<void> discard() async {}
}

class _Camera implements CameraRepository {
  @override
  Future<bool> requestCamera() async => true;

  @override
  Future<Either<Failure, CameraBinding>> open() async =>
      const Right(CameraBinding(textureId: 8, width: 1600, height: 1200));

  @override
  Future<Either<Failure, CameraBinding>> flip() async =>
      const Right(CameraBinding(textureId: 8, width: 1600, height: 1200));

  @override
  Future<int?> displayRotation() async => 0;

  @override
  Future<Either<Failure, Unit>> capture() async => const Right(unit);

  @override
  bool roomForAnother() => true;

  @override
  Future<void> close() async {}
}

class _Playback implements PlaybackRepository {
  /// No controller, so nothing is left open. the playback screen's labels do
  /// not depend on a position ever arriving, and a broadcast controller the
  /// test never closes is a lint and a leak.

  @override
  Future<Either<Failure, PlaybackSubject>> open(RecordRef ref) async =>
      const Right(
        PlaybackSubject(total: Duration(minutes: 1, seconds: 44), name: ''),
      );

  @override
  Future<Either<Failure, Unit>> play(
    RecordRef ref, {
    Duration from = Duration.zero,
  }) async => const Right(unit);

  @override
  Future<void> stop() async {}

  @override
  Stream<Duration> get positions => const Stream<Duration>.empty();
}

Widget _wrap(Widget child) => MaterialApp(
  locale: const Locale('uk'),
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    L10n.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: L10n.supportedLocales,
  home: child,
);

void main() {
  testWidgets('Screen 4 — the recorder control says what it does', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final cubit = AudioCubit(recordings: _Recordings());
    await tester.pumpWidget(
      _wrap(
        BlocProvider<AudioCubit>.value(
          value: cubit,
          child: AudioPage(onLeft: () {}),
        ),
      ),
    );
    // Recording, because idle is inert: the control has `onPressed: null`
    // before a recording starts, so it advertises no tap at all and a test
    // taken there would be green on an unlabelled button.
    await cubit.begin();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      _pressables(tester),
      greaterThan(0),
      reason: 'the denominator: the control must advertise a tap at all',
    );
    expect(
      _mutePressables(tester),
      isEmpty,
      reason:
          'a control that advertises a tap and says nothing is NAF=true '
          'on the platform — measured on a Pixel 6 2026-09-13',
    );
    expect(_labels(tester), contains('Зупинити'));

    // Closed in the body, never in a tear-down: the duration is a periodic
    // timer and the framework checks for pending timers first.
    await cubit.close();
    await tester.pumpAndSettle();
    handle.dispose();
  });

  testWidgets('Screen 5 — the shutter and the flip say what they do', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final cubit = CameraCubit(camera: _Camera());
    addTearDown(cubit.close);
    await tester.pumpWidget(
      _wrap(
        BlocProvider<CameraCubit>.value(
          value: cubit,
          child: CameraPage(onLeft: () {}, onExhausted: () {}),
        ),
      ),
    );
    await cubit.begin();
    await tester.pumpAndSettle();

    expect(
      _pressables(tester),
      greaterThanOrEqualTo(2),
      reason: 'the denominator: both the shutter and the flip are taps',
    );
    expect(_mutePressables(tester), isEmpty);
    final labels = _labels(tester);
    expect(labels, contains('Зняти'));
    expect(labels, contains('Інша камера'));
    handle.dispose();
  });

  testWidgets('Screen 7 — all three transport controls say what they do '
      '', (tester) async {
    final handle = tester.ensureSemantics();
    final cubit = PlaybackCubit(playback: _Playback());
    addTearDown(cubit.close);
    await tester.pumpWidget(
      _wrap(
        BlocProvider<PlaybackCubit>.value(
          value: cubit,
          child: PlaybackPage(onLeft: () {}),
        ),
      ),
    );
    await cubit.load(RecordRef(Uint8List.fromList('a'.codeUnits)));
    await tester.pumpAndSettle();

    expect(
      _pressables(tester),
      greaterThanOrEqualTo(3),
      reason: 'the denominator: −5 s, play and +5 s are three taps',
    );
    expect(_mutePressables(tester), isEmpty);
    final labels = _labels(tester);
    expect(labels, contains('Назад на 5 секунд'));
    expect(labels, contains('Вперед на 5 секунд'));
    expect(
      labels.any((l) => l == 'Відтворити' || l == 'Зупинити'),
      isTrue,
      reason: 'the transport control names whichever action it offers',
    );
    handle.dispose();
  });
}
