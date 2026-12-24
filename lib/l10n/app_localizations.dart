import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_uk.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of L10n
/// returned by `L10n.of(context)`.
///
/// Applications need to include `L10n.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: L10n.localizationsDelegates,
///   supportedLocales: L10n.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the L10n.supportedLocales
/// property.
abstract class L10n {
  L10n(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static L10n? of(BuildContext context) {
    return Localizations.of<L10n>(context, L10n);
  }

  static const LocalizationsDelegate<L10n> delegate = _L10nDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('uk'),
  ];

  /// The key exists so the accessibility label can be set without putting a visible string on screen.
  ///
  /// In uk, this message translates to:
  /// **''**
  String get secretFieldLabel;

  /// Read by TalkBack for the obscured field. Deliberately says nothing about what the app is or what the field is for — a screen reader is audible to anyone nearby.
  ///
  /// In uk, this message translates to:
  /// **'Поле'**
  String get secretFieldSemantics;

  /// Read by TalkBack for the confirm control.
  ///
  /// In uk, this message translates to:
  /// **'Підтвердити'**
  String get confirmSemantics;

  /// Read by TalkBack for the note screen's field. A screen reader is audible to anyone nearby, so it names the control and says nothing about what the application is or what is being written.
  ///
  /// In uk, this message translates to:
  /// **'Текст'**
  String get noteFieldSemantics;

  /// Read by TalkBack for the note screen's control while the note is being viewed.
  ///
  /// In uk, this message translates to:
  /// **'Редагувати'**
  String get noteEditSemantics;

  /// Read by TalkBack for the same control once the note is being edited.
  ///
  /// In uk, this message translates to:
  /// **'Зберегти'**
  String get noteSaveSemantics;

  /// No description provided for @recordStartSemantics.
  ///
  /// In uk, this message translates to:
  /// **'Записати'**
  String get recordStartSemantics;

  /// Read by TalkBack for the same control once recording has started. Two keys rather than one, because the control does two things and an accessibility service reads the label, not the icon.
  ///
  /// In uk, this message translates to:
  /// **'Зупинити'**
  String get recordStopSemantics;

  /// Read by TalkBack for the camera screen's shutter.
  ///
  /// In uk, this message translates to:
  /// **'Зняти'**
  String get shutterSemantics;

  /// Read by TalkBack for the camera screen's front/back toggle.
  ///
  /// In uk, this message translates to:
  /// **'Інша камера'**
  String get flipCameraSemantics;

  /// The ONLY failure string in the application. A wrong secret, no such space, a corrupt root, an exhausted probe chain, a full container, an unsupported format version and an unavailable Keystore all produce this exact text.
  ///
  /// In uk, this message translates to:
  /// **'Не вдалося'**
  String get unlockFailed;

  /// The working state shows an indeterminate indicator and no text.
  ///
  /// In uk, this message translates to:
  /// **''**
  String get working;

  /// The setup screen step 1. The one question whose answer is permanent.
  ///
  /// In uk, this message translates to:
  /// **'Наскільки великим зробити сховище?'**
  String get setupSizeTitle;

  /// States irreversibility and its reason.
  ///
  /// In uk, this message translates to:
  /// **'Цей вибір назавжди: розмір неможливо змінити пізніше. Сховище, що росло б разом із записами, видавало б, скільки ти написав.'**
  String get setupSizeIrreversible;

  /// Nothing on this screen may be chosen quietly.
  ///
  /// In uk, this message translates to:
  /// **'Більше — безпечніше, але довше створюється; менше — швидше, але коли вільне місце закінчується, захист слабшає. Обирай значно більше, ніж плануєш використати.'**
  String get setupSizeTrade;

  /// One size row on the setup screen step 1. Container sizes are whole gigabytes.
  ///
  /// In uk, this message translates to:
  /// **'«{size} ГБ»'**
  String setupSizeOption(int size);

  /// The device's own fill figure, under ninety seconds.
  ///
  /// In uk, this message translates to:
  /// **'≈ {count} с'**
  String setupEstimateSeconds(int count);

  /// No description provided for @setupEstimateMinutes.
  ///
  /// In uk, this message translates to:
  /// **'≈ {count} хв'**
  String setupEstimateMinutes(int count);

  /// A probe failed; the size is offered honestly without a figure. Never an error string.
  ///
  /// In uk, this message translates to:
  /// **'—'**
  String get setupNoEstimate;

  /// The setup screen step 2.
  ///
  /// In uk, this message translates to:
  /// **'Знищувати все після десятої помилки під час входу?'**
  String get setupDestroyTitle;

  /// Explain default, loss, tap and long-press counting, reset and offline copies.
  ///
  /// In uk, this message translates to:
  /// **'Вимкнено за замовчуванням. Якщо ввімкнути, десята зарахована помилка звичайним дотиком запускає стирання всіх даних Chaff. Скасувати його не можна. Якщо його перервати, застосунок спробує продовжити під час наступного запуску. Довгі натискання не додають помилок. Створення нового простору залишає лік без змін. Вхід у наявний простір обнуляє лічильник. Якщо телефон не дасть застосунку зберегти це, старі помилки можуть лишитися в ліку. Це не захищає від того, хто вже скопіював пам’ять телефона: звичайні простори в копії й далі відкриваються своїм секретом.'**
  String get setupDestroyTrade;

  /// The default answer to step 2.
  ///
  /// In uk, this message translates to:
  /// **'Ні (рекомендовано)'**
  String get setupDestroyOff;

  /// The destructive answer. Its consequences are named entirely by setupDestroyTrade beside it.
  ///
  /// In uk, this message translates to:
  /// **'Так'**
  String get setupDestroyOn;

  /// The setup screen step 3.
  ///
  /// In uk, this message translates to:
  /// **'Наскільки довгим має бути довге натискання?'**
  String get setupDurationTitle;

  /// Why 'longer' exists. Names neither the gesture's meaning nor creation.
  ///
  /// In uk, this message translates to:
  /// **'Довше зручніше в рукавицях або коли тремтять руки.'**
  String get setupDurationHint;

  /// kLongPressTimeout, unlabelled as such.
  ///
  /// In uk, this message translates to:
  /// **'Звичайне'**
  String get setupDurationStandard;

  /// 1000 ms.
  ///
  /// In uk, this message translates to:
  /// **'Довше'**
  String get setupDurationLonger;

  /// The setup screen step 4.
  ///
  /// In uk, this message translates to:
  /// **'Як виходити негайно?'**
  String get setupQuickExitTitle;

  /// No description provided for @setupQuickExitChord.
  ///
  /// In uk, this message translates to:
  /// **'Дві кнопки гучності'**
  String get setupQuickExitChord;

  /// Any single volume key. Faster, riskier.
  ///
  /// In uk, this message translates to:
  /// **'Одна кнопка гучності'**
  String get setupQuickExitSingle;

  /// Step 4's forward control — the point of no return.
  ///
  /// In uk, this message translates to:
  /// **'Створити сховище'**
  String get setupBegin;

  /// The setup screen step 5, shown beside one indeterminate indicator.
  ///
  /// In uk, this message translates to:
  /// **'Заповнення сховища…'**
  String get setupFilling;

  /// Non-skippable, stated in advance rather than discovered.
  ///
  /// In uk, this message translates to:
  /// **'Це не можна пропустити. Перерване заповнення починається спочатку.'**
  String get setupFillingHint;

  /// Setup's ONLY failure string. Every install cause renders this exact text plus one retry control.
  ///
  /// In uk, this message translates to:
  /// **'Не вдалося'**
  String get setupFailed;

  /// Re-enters the fill; an interrupted run leaves only a scratch file that the next run deletes.
  ///
  /// In uk, this message translates to:
  /// **'Спробувати ще'**
  String get setupRetry;

  /// Steps 1–3 forward control. Steps stay reviewable until step 4's setupBegin.
  ///
  /// In uk, this message translates to:
  /// **'Далі'**
  String get setupNext;

  /// No description provided for @setupBack.
  ///
  /// In uk, this message translates to:
  /// **'Назад'**
  String get setupBack;

  /// Read by TalkBack for the playback screen's single control before playback starts.
  ///
  /// In uk, this message translates to:
  /// **'Відтворити'**
  String get playbackPlaySemantics;

  /// Read by TalkBack for the same control once playback has started. Two keys rather than one, because the control does two things and an accessibility service reads the label, not the glyph.
  ///
  /// In uk, this message translates to:
  /// **'Зупинити'**
  String get playbackStopSemantics;

  /// Read by TalkBack for the playback screen's jump-back control.
  ///
  /// In uk, this message translates to:
  /// **'Назад на 5 секунд'**
  String get playbackBackSemantics;

  /// Read by TalkBack for the playback screen's jump-forward control. The same shape as playbackBackSemantics.
  ///
  /// In uk, this message translates to:
  /// **'Вперед на 5 секунд'**
  String get playbackForwardSemantics;

  /// The record list's default label for a photograph's row, and the TalkBack label for the photo viewer's image.
  ///
  /// In uk, this message translates to:
  /// **'ФОТО'**
  String get recordPhotoLabel;

  /// Read by TalkBack for the rename screen's field. A screen reader is audible to anyone nearby, so it names the control and says nothing about the application or about which record is being named.
  ///
  /// In uk, this message translates to:
  /// **'Назва'**
  String get renameFieldSemantics;

  /// Read by TalkBack for the rename screen's confirm control. A separate key from confirmSemantics deliberately: that one belongs to the unlock screen and carries the rule that it must never mention creating a space.
  ///
  /// In uk, this message translates to:
  /// **'Підтвердити'**
  String get renameConfirmSemantics;

  /// Read by TalkBack for the record list's new-note button.
  ///
  /// In uk, this message translates to:
  /// **'Нотатка'**
  String get captureNoteSemantics;

  /// Read by TalkBack for the record list's new-recording button.
  ///
  /// In uk, this message translates to:
  /// **'Запис'**
  String get captureAudioSemantics;

  /// Read by TalkBack for the record list's new-photograph button. The same word the row's default label uses (recordPhotoLabel), deliberately: one noun for the kind, wherever it appears.
  ///
  /// In uk, this message translates to:
  /// **'Фото'**
  String get capturePhotoSemantics;

  /// The one relative word the row ever shows: nothing beyond it re-ages under the user, and a screen reader is audible to anyone nearby, so the word says when and nothing else.
  ///
  /// In uk, this message translates to:
  /// **'вчора'**
  String get recordYesterday;

  /// Everyday path: creates at once, never shows the warning.
  ///
  /// In uk, this message translates to:
  /// **'Звичайний'**
  String get classOrdinary;

  /// No description provided for @classBurn.
  ///
  /// In uk, this message translates to:
  /// **'Згорає'**
  String get classBurn;

  /// Shown on every long press, so it says nothing about whether this secret opens anything — the screen appears before the search precisely so that it cannot.
  ///
  /// In uk, this message translates to:
  /// **'Якщо цей секрет уже відкриває простір, вибір нічого не змінить.'**
  String get classIgnored;

  /// Label of the forward control on the class choice and on the warning. Carried by the node that has the action.
  ///
  /// In uk, this message translates to:
  /// **'Далі'**
  String get classProceed;

  /// No description provided for @burnWarningTitle.
  ///
  /// In uk, this message translates to:
  /// **'Простір, що згорає'**
  String get burnWarningTitle;

  /// No description provided for @burnWarningAll.
  ///
  /// In uk, this message translates to:
  /// **'Одне введення аварійного секрету знищує всі простори, що згорають, навіть якщо ти ввів його помилково. Повернути їх у застосунку не можна. Знищення може не вдатися, і застосунок про це не скаже.'**
  String get burnWarningAll;

  /// Point 2: the burned spaces' storage is not recovered.
  ///
  /// In uk, this message translates to:
  /// **'Місце, яке вони займали, не повертається. Контейнер втрачає його назавжди.'**
  String get burnWarningStorage;

  /// Point 3: what the burn does not do.
  ///
  /// In uk, this message translates to:
  /// **'Знищення прибирає вміст, але не підозру: що в контейнері зайнято місце, якого не видно, противник і далі може виміряти.'**
  String get burnWarningSuspicion;

  /// A user choosing this class loses the space on a reinstall without any coercion, and the moment of choosing is the one place left to say so.
  ///
  /// In uk, this message translates to:
  /// **'Якщо видалити застосунок, простори, що згорають, зникнуть так само. Оновлення їх не зачіпає.'**
  String get burnWarningUninstall;

  /// Point 4: the class cannot be changed later.
  ///
  /// In uk, this message translates to:
  /// **'Вибір робиться зараз. Змінити його потім не можна — ні в той бік, ні в інший.'**
  String get burnWarningPermanent;

  /// No description provided for @burnConfirmQuestion.
  ///
  /// In uk, this message translates to:
  /// **'Створити простір, що згорає?'**
  String get burnConfirmQuestion;

  /// The control that creates a burn-class space. Its own label, on its own node.
  ///
  /// In uk, this message translates to:
  /// **'Створити'**
  String get burnConfirm;

  /// Read by TalkBack for the record list's corner control, which opens the duress screen. Shown identically in every space — ordinary, burn-class, opened through a duress secret — so it names nothing about the space or the feature.
  ///
  /// In uk, this message translates to:
  /// **'Ще'**
  String get duressOpenSemantics;

  /// The duress screen's heading. Named for what it is; never 'panic', 'safe word' or anything that promises protection.
  ///
  /// In uk, this message translates to:
  /// **'Аварійний секрет'**
  String get duressTitle;

  /// What the duress secret does, and the one fact a user cannot learn by trying: trying it is using it. The full account of what a burn does and does not do was given at the burn-class warning.
  ///
  /// In uk, this message translates to:
  /// **'Відкриває цей простір, як і звичайний секрет, і водночас знищує всі простори, що згорають. Перевірити його не можна: введений на першому екрані, він спрацює, навіть якщо простір не відкриється. Якщо знищення не вдасться, застосунок про це не скаже.'**
  String get duressExplain;

  /// No description provided for @duressRemoveNote.
  ///
  /// In uk, this message translates to:
  /// **'Прибрати його можна, лише ввівши сам аварійний секрет. Застосунок не скаже, чи було що прибирати.'**
  String get duressRemoveNote;

  /// The screen never says 'done' about something the disk does not have yet.
  ///
  /// In uk, this message translates to:
  /// **'Зміна діє, коли ти вийдеш із простору.'**
  String get duressWhen;

  /// Hint and accessibility label of the duress screen's first field.
  ///
  /// In uk, this message translates to:
  /// **'Секрет'**
  String get duressSecretHint;

  /// Hint and accessibility label of the second field. Typed twice because a duress secret cannot be tried without burning.
  ///
  /// In uk, this message translates to:
  /// **'Ще раз'**
  String get duressRepeatHint;

  /// The duress screen's add control. Its label is the button's own text.
  ///
  /// In uk, this message translates to:
  /// **'Додати'**
  String get duressAdd;

  /// The duress screen's remove control. Its label is the button's own text.
  ///
  /// In uk, this message translates to:
  /// **'Прибрати'**
  String get duressRemove;
}

class _L10nDelegate extends LocalizationsDelegate<L10n> {
  const _L10nDelegate();

  @override
  Future<L10n> load(Locale locale) {
    return SynchronousFuture<L10n>(lookupL10n(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'uk'].contains(locale.languageCode);

  @override
  bool shouldReload(_L10nDelegate old) => false;
}

L10n lookupL10n(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return L10nEn();
    case 'uk':
      return L10nUk();
  }

  throw FlutterError(
    'L10n.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
