import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// مخزن إعدادات ويندوز يتحمّل الانطفاء المفاجئ (مشكلة 14-12-2026).
///
/// مكتبة `shared_preferences_windows` تفرّغ `shared_preferences.json` ثم تكتبه
/// في مكانه. انقطاع الكهرباء بين الخطوتين يترك الملف فارغاً أو أصفاراً،
/// فيضيع ربط الجهاز وجلسة الدخول، ويرمي الملف التالف خطأً يعلّق الدخول.
///
/// هنا:
/// * الكتابة في ملف `.tmp` ثم إجبار القرص على حفظه ثم إعادة تسمية واحدة،
///   مع إبقاء النسخة السابقة `.bak`. في أي لحظة انطفاء يبقى ملف سليم.
/// * القراءة لا ترمي أبداً: الأساسي، ثم `.tmp`، ثم `.bak`. الملف التالف
///   يُعزل باسم `.corrupt-…` ليُفحص، ولا يُحذف.
/// * نفس اسم الملف وصيغته كالمكتبة الأصلية، فلا يضيع شيء عند التحديث.
class AtomicPrefsStore extends SharedPreferencesStorePlatform {
  AtomicPrefsStore({
    required Future<String?> Function() directoryResolver,
    this.fileName = 'shared_preferences',
  }) : _directoryResolver = directoryResolver;

  final Future<String?> Function() _directoryResolver;
  final String fileName;

  static const String _defaultPrefix = 'flutter.';

  Map<String, Object>? _cache;
  Future<Map<String, Object>>? _loading;
  Future<void> _writeChain = Future<void>.value();
  int _changeGen = 0;
  int _writtenGen = 0;

  /// ما جرى عند آخر قراءة من القرص، للتشخيص وللسجل.
  PrefsLoadOutcome lastLoadOutcome = PrefsLoadOutcome.notLoaded;

  /// يُستدعى مرة عند استرجاع من نسخة بديلة أو بدء فارغ بعد تلف.
  static void Function(PrefsLoadOutcome outcome, String detail)? onRecovery;

  Future<String?> _dir() async {
    try {
      return await _directoryResolver();
    } catch (e) {
      debugPrint('AtomicPrefsStore: directory: $e');
      return null;
    }
  }

  String _path(String dir, String suffix) =>
      '$dir${Platform.pathSeparator}$fileName.json$suffix';

  Future<Map<String, Object>> _read() {
    final cached = _cache;
    if (cached != null) return Future.value(cached);
    return _loading ??= _loadFromDisk().then((m) {
      _cache = m;
      return m;
    });
  }

  /// يعيد الخريطة إن كان النص JSON سليماً، وإلا null.
  @visibleForTesting
  static Map<String, Object>? parseOrNull(String text) {
    if (text.trim().isEmpty) return null;
    if (text.contains('\u0000')) return null;
    try {
      final data = json.decode(text);
      if (data is Map) return data.cast<String, Object>();
    } catch (_) {}
    return null;
  }

  Future<Map<String, Object>> _loadFromDisk() async {
    final dir = await _dir();
    if (dir == null) {
      lastLoadOutcome = PrefsLoadOutcome.noDirectory;
      return <String, Object>{};
    }
    final main = File(_path(dir, ''));
    final candidates = <(String, File)>[
      ('main', main),
      ('tmp', File(_path(dir, '.tmp'))),
      ('bak', File(_path(dir, '.bak'))),
    ];
    var anyExisted = false;
    var mainCorrupt = false;
    for (final (label, file) in candidates) {
      if (!await _exists(file)) continue;
      anyExisted = true;
      String text;
      try {
        text = await file.readAsString();
      } catch (_) {
        text = '';
      }
      // ملف أساسي فارغ تماماً قد يكون صحيحاً فقط إن لم يوجد غيره.
      final parsed = parseOrNull(text);
      if (parsed != null) {
        if (label == 'main') {
          lastLoadOutcome = PrefsLoadOutcome.ok;
          return parsed;
        }
        lastLoadOutcome = label == 'tmp'
            ? PrefsLoadOutcome.recoveredFromTmp
            : PrefsLoadOutcome.recoveredFromBackup;
        if (mainCorrupt) await _quarantine(main);
        // أعد كتابة الأساسي فوراً من النسخة السليمة.
        await _writeAtomic(dir, parsed, keepBackup: false);
        _report(lastLoadOutcome, 'main corrupt=$mainCorrupt');
        return parsed;
      }
      if (label == 'main') mainCorrupt = true;
    }
    if (mainCorrupt) {
      await _quarantine(main);
      lastLoadOutcome = PrefsLoadOutcome.startedEmptyAfterCorruption;
      _report(lastLoadOutcome, 'no valid copy');
    } else {
      lastLoadOutcome = anyExisted
          ? PrefsLoadOutcome.startedEmptyAfterCorruption
          : PrefsLoadOutcome.fresh;
      if (anyExisted) _report(lastLoadOutcome, 'only invalid side files');
    }
    return <String, Object>{};
  }

  void _report(PrefsLoadOutcome outcome, String detail) {
    debugPrint('AtomicPrefsStore: $outcome ($detail)');
    try {
      onRecovery?.call(outcome, detail);
    } catch (_) {}
  }

  static Future<bool> _exists(File f) async {
    try {
      return await f.exists();
    } catch (_) {
      return false;
    }
  }

  Future<void> _quarantine(File file) async {
    try {
      if (!await file.exists()) return;
      final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
      await file.rename('${file.path}.corrupt-$stamp');
    } catch (e) {
      debugPrint('AtomicPrefsStore: quarantine: $e');
    }
  }

  /// كتابة ذرية: tmp + حفظ فعلي على القرص + إعادة تسمية.
  Future<void> _writeAtomic(
    String dir,
    Map<String, Object> data, {
    bool keepBackup = true,
  }) async {
    final main = File(_path(dir, ''));
    final tmp = File(_path(dir, '.tmp'));
    final bak = File(_path(dir, '.bak'));
    await Directory(dir).create(recursive: true);
    final raf = await tmp.open(mode: FileMode.write);
    try {
      await raf.writeString(json.encode(data));
      await raf.flush();
    } finally {
      await raf.close();
    }
    if (keepBackup && await _exists(main)) {
      try {
        await main.rename(bak.path);
      } catch (_) {
        // إن تعذّر نقل الأساسي (قفل مؤقت) نكمل؛ tmp سليم ومحفوظ.
      }
    }
    await tmp.rename(main.path);
  }

  Future<bool> _persist() {
    final myGen = ++_changeGen;
    final done = Completer<bool>();
    _writeChain = _writeChain.then((_) async {
      if (_writtenGen >= myGen) {
        done.complete(true);
        return;
      }
      final snapshotGen = _changeGen;
      final snapshot = Map<String, Object>.from(_cache ?? const {});
      try {
        final dir = await _dir();
        if (dir == null) {
          done.complete(false);
          return;
        }
        await _writeAtomic(dir, snapshot);
        _writtenGen = snapshotGen;
        done.complete(true);
      } catch (e) {
        debugPrint('AtomicPrefsStore: write failed: $e');
        done.complete(false);
      }
    });
    return done.future;
  }

  /// ينتظر انتهاء كل الكتابات المعلّقة (للاختبارات والإغلاق).
  Future<void> flushPending() => _writeChain;

  bool _matches(String key, PreferencesFilter filter) =>
      key.startsWith(filter.prefix) &&
      (filter.allowList == null || filter.allowList!.contains(key));

  @override
  Future<bool> remove(String key) async {
    final m = await _read();
    m.remove(key);
    return _persist();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final m = await _read();
    m[key] = value;
    return _persist();
  }

  @override
  Future<bool> clear() => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  // ignore: deprecated_member_use
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final m = await _read();
    m.removeWhere((k, _) => _matches(k, parameters.filter));
    return _persist();
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  // ignore: deprecated_member_use
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    final m = await _read();
    final out = Map<String, Object>.from(m)
      ..removeWhere((k, _) => !_matches(k, parameters.filter));
    return out;
  }
}

enum PrefsLoadOutcome {
  notLoaded,
  noDirectory,
  fresh,
  ok,
  recoveredFromTmp,
  recoveredFromBackup,
  startedEmptyAfterCorruption,
}
