// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Ukrainian (`uk`).
class L10nUk extends L10n {
  L10nUk([String locale = 'uk']) : super(locale);

  @override
  String get secretFieldLabel => '';

  @override
  String get secretFieldSemantics => 'Поле';

  @override
  String get confirmSemantics => 'Підтвердити';

  @override
  String get noteFieldSemantics => 'Текст';

  @override
  String get noteEditSemantics => 'Редагувати';

  @override
  String get noteSaveSemantics => 'Зберегти';

  @override
  String get recordStartSemantics => 'Записати';

  @override
  String get recordStopSemantics => 'Зупинити';

  @override
  String get shutterSemantics => 'Зняти';

  @override
  String get flipCameraSemantics => 'Інша камера';

  @override
  String get unlockFailed => 'Не вдалося';

  @override
  String get working => '';

  @override
  String get setupSizeTitle => 'Наскільки великим зробити сховище?';

  @override
  String get setupSizeIrreversible =>
      'Цей вибір назавжди: розмір неможливо змінити пізніше. Сховище, що росло б разом із записами, видавало б, скільки ти написав.';

  @override
  String get setupSizeTrade =>
      'Більше — безпечніше, але довше створюється; менше — швидше, але коли вільне місце закінчується, захист слабшає. Обирай значно більше, ніж плануєш використати.';

  @override
  String setupSizeOption(int size) {
    return '«$size ГБ»';
  }

  @override
  String setupEstimateSeconds(int count) {
    return '≈ $count с';
  }

  @override
  String setupEstimateMinutes(int count) {
    return '≈ $count хв';
  }

  @override
  String get setupNoEstimate => '—';

  @override
  String get setupDestroyTitle =>
      'Знищувати все після десятої помилки під час входу?';

  @override
  String get setupDestroyTrade =>
      'Вимкнено за замовчуванням. Якщо ввімкнути, десята зарахована помилка звичайним дотиком запускає стирання всіх даних Chaff. Скасувати його не можна. Якщо його перервати, застосунок спробує продовжити під час наступного запуску. Довгі натискання не додають помилок. Створення нового простору залишає лік без змін. Вхід у наявний простір обнуляє лічильник. Якщо телефон не дасть застосунку зберегти це, старі помилки можуть лишитися в ліку. Це не захищає від того, хто вже скопіював пам’ять телефона: звичайні простори в копії й далі відкриваються своїм секретом.';

  @override
  String get setupDestroyOff => 'Ні (рекомендовано)';

  @override
  String get setupDestroyOn => 'Так';

  @override
  String get setupDurationTitle =>
      'Наскільки довгим має бути довге натискання?';

  @override
  String get setupDurationHint =>
      'Довше зручніше в рукавицях або коли тремтять руки.';

  @override
  String get setupDurationStandard => 'Звичайне';

  @override
  String get setupDurationLonger => 'Довше';

  @override
  String get setupQuickExitTitle => 'Як виходити негайно?';

  @override
  String get setupQuickExitChord => 'Дві кнопки гучності';

  @override
  String get setupQuickExitSingle => 'Одна кнопка гучності';

  @override
  String get setupBegin => 'Створити сховище';

  @override
  String get setupFilling => 'Заповнення сховища…';

  @override
  String get setupFillingHint =>
      'Це не можна пропустити. Перерване заповнення починається спочатку.';

  @override
  String get setupFailed => 'Не вдалося';

  @override
  String get setupRetry => 'Спробувати ще';

  @override
  String get setupNext => 'Далі';

  @override
  String get setupBack => 'Назад';

  @override
  String get playbackPlaySemantics => 'Відтворити';

  @override
  String get playbackStopSemantics => 'Зупинити';

  @override
  String get playbackBackSemantics => 'Назад на 5 секунд';

  @override
  String get playbackForwardSemantics => 'Вперед на 5 секунд';

  @override
  String get recordPhotoLabel => 'ФОТО';

  @override
  String get renameFieldSemantics => 'Назва';

  @override
  String get renameConfirmSemantics => 'Підтвердити';

  @override
  String get captureNoteSemantics => 'Нотатка';

  @override
  String get captureAudioSemantics => 'Запис';

  @override
  String get capturePhotoSemantics => 'Фото';

  @override
  String get recordYesterday => 'вчора';

  @override
  String get classOrdinary => 'Звичайний';

  @override
  String get classBurn => 'Згорає';

  @override
  String get classIgnored =>
      'Якщо цей секрет уже відкриває простір, вибір нічого не змінить.';

  @override
  String get classProceed => 'Далі';

  @override
  String get burnWarningTitle => 'Простір, що згорає';

  @override
  String get burnWarningAll =>
      'Одне введення аварійного секрету знищує всі простори, що згорають, навіть якщо ти ввів його помилково. Повернути їх у застосунку не можна. Знищення може не вдатися, і застосунок про це не скаже.';

  @override
  String get burnWarningStorage =>
      'Місце, яке вони займали, не повертається. Контейнер втрачає його назавжди.';

  @override
  String get burnWarningSuspicion =>
      'Знищення прибирає вміст, але не підозру: що в контейнері зайнято місце, якого не видно, противник і далі може виміряти.';

  @override
  String get burnWarningUninstall =>
      'Якщо видалити застосунок, простори, що згорають, зникнуть так само. Оновлення їх не зачіпає.';

  @override
  String get burnWarningPermanent =>
      'Вибір робиться зараз. Змінити його потім не можна — ні в той бік, ні в інший.';

  @override
  String get burnConfirmQuestion => 'Створити простір, що згорає?';

  @override
  String get burnConfirm => 'Створити';

  @override
  String get duressOpenSemantics => 'Ще';

  @override
  String get duressTitle => 'Аварійний секрет';

  @override
  String get duressExplain =>
      'Відкриває цей простір, як і звичайний секрет, і водночас знищує всі простори, що згорають. Перевірити його не можна: введений на першому екрані, він спрацює, навіть якщо простір не відкриється. Якщо знищення не вдасться, застосунок про це не скаже.';

  @override
  String get duressRemoveNote =>
      'Прибрати його можна, лише ввівши сам аварійний секрет. Застосунок не скаже, чи було що прибирати.';

  @override
  String get duressWhen => 'Зміна діє, коли ти вийдеш із простору.';

  @override
  String get duressSecretHint => 'Секрет';

  @override
  String get duressRepeatHint => 'Ще раз';

  @override
  String get duressAdd => 'Додати';

  @override
  String get duressRemove => 'Прибрати';
}
