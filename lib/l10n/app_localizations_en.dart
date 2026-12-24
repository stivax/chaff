// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class L10nEn extends L10n {
  L10nEn([String locale = 'en']) : super(locale);

  @override
  String get secretFieldLabel => '';

  @override
  String get secretFieldSemantics => 'Field';

  @override
  String get confirmSemantics => 'Confirm';

  @override
  String get noteFieldSemantics => 'Text';

  @override
  String get noteEditSemantics => 'Edit';

  @override
  String get noteSaveSemantics => 'Save';

  @override
  String get recordStartSemantics => 'Record';

  @override
  String get recordStopSemantics => 'Stop';

  @override
  String get shutterSemantics => 'Take photo';

  @override
  String get flipCameraSemantics => 'Other camera';

  @override
  String get unlockFailed => 'Failed';

  @override
  String get working => '';

  @override
  String get setupSizeTitle => 'How large should the container be?';

  @override
  String get setupSizeIrreversible =>
      'This choice is forever: the size cannot be changed later. A container that grew with your notes would tell anyone how much you had written.';

  @override
  String get setupSizeTrade =>
      'Larger is safer but slower to create; smaller is faster, but when free space runs out, protection weakens. Choose far more than you plan to use.';

  @override
  String setupSizeOption(int size) {
    return '“$size GB”';
  }

  @override
  String setupEstimateSeconds(int count) {
    return '≈ $count s';
  }

  @override
  String setupEstimateMinutes(int count) {
    return '≈ $count min';
  }

  @override
  String get setupNoEstimate => '—';

  @override
  String get setupDestroyTitle =>
      'Destroy everything after the tenth failed sign-in?';

  @override
  String get setupDestroyTrade =>
      'Off by default. If enabled, the tenth recorded mistake made with a tap starts erasing all data in Chaff. This cannot be cancelled. If interrupted, the app tries to continue the next time it starts. Long presses do not add to the count. Creating a new space keeps the current count. Opening an existing space resets the count. If the phone does not let the app save that, earlier mistakes can stay on the count. This does not protect against someone who already copied the phone’s storage: ordinary spaces in the copy still open with their secret.';

  @override
  String get setupDestroyOff => 'No (recommended)';

  @override
  String get setupDestroyOn => 'Yes';

  @override
  String get setupDurationTitle => 'How long should the long press be?';

  @override
  String get setupDurationHint =>
      'A longer press suits gloves or a trembling hand.';

  @override
  String get setupDurationStandard => 'Standard';

  @override
  String get setupDurationLonger => 'Longer';

  @override
  String get setupQuickExitTitle => 'How do you exit immediately?';

  @override
  String get setupQuickExitChord => 'Two volume keys';

  @override
  String get setupQuickExitSingle => 'One volume key';

  @override
  String get setupBegin => 'Create container';

  @override
  String get setupFilling => 'Filling the container…';

  @override
  String get setupFillingHint =>
      'This cannot be skipped. An interrupted fill starts over.';

  @override
  String get setupFailed => 'Failed';

  @override
  String get setupRetry => 'Try again';

  @override
  String get setupNext => 'Next';

  @override
  String get setupBack => 'Back';

  @override
  String get playbackPlaySemantics => 'Play';

  @override
  String get playbackStopSemantics => 'Stop';

  @override
  String get playbackBackSemantics => 'Back 5 seconds';

  @override
  String get playbackForwardSemantics => 'Forward 5 seconds';

  @override
  String get recordPhotoLabel => 'PHOTO';

  @override
  String get renameFieldSemantics => 'Name';

  @override
  String get renameConfirmSemantics => 'Confirm';

  @override
  String get captureNoteSemantics => 'Note';

  @override
  String get captureAudioSemantics => 'Recording';

  @override
  String get capturePhotoSemantics => 'Photograph';

  @override
  String get recordYesterday => 'yesterday';

  @override
  String get classOrdinary => 'Ordinary';

  @override
  String get classBurn => 'Burns';

  @override
  String get classIgnored =>
      'If this secret already opens a space, the choice changes nothing.';

  @override
  String get classProceed => 'Next';

  @override
  String get burnWarningTitle => 'A space that burns';

  @override
  String get burnWarningAll =>
      'One use of the duress secret destroys every space that burns, even when you typed it by mistake. The app cannot bring them back. The destruction can fail, and the app will not tell you.';

  @override
  String get burnWarningStorage =>
      'The room they took is not returned. The container loses it for ever.';

  @override
  String get burnWarningSuspicion =>
      'Destruction removes the content, not the suspicion: an adversary can still measure that part of the container is in use by something they cannot see.';

  @override
  String get burnWarningUninstall =>
      'Uninstalling the app makes spaces that burn disappear in the same way. Updates do not touch them.';

  @override
  String get burnWarningPermanent =>
      'The choice is made now. It cannot be changed later, in either direction.';

  @override
  String get burnConfirmQuestion => 'Create a space that burns?';

  @override
  String get burnConfirm => 'Create';

  @override
  String get duressOpenSemantics => 'More';

  @override
  String get duressTitle => 'Duress secret';

  @override
  String get duressExplain =>
      'Opens this space like the everyday secret, and at the same moment destroys every space that burns. It cannot be tested: typed on the first screen, it fires even if the space does not open. If the destruction fails, the app will not tell you.';

  @override
  String get duressRemoveNote =>
      'It can be removed only by typing the duress secret itself. The app will not say whether there was anything to remove.';

  @override
  String get duressWhen => 'The change takes effect when you leave the space.';

  @override
  String get duressSecretHint => 'Secret';

  @override
  String get duressRepeatHint => 'Again';

  @override
  String get duressAdd => 'Add';

  @override
  String get duressRemove => 'Remove';
}
