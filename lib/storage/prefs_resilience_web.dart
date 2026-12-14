/// الويب: لا ملف إعدادات على القرص، فلا حاجة للحماية.
void installResilientPrefsStore() {}

bool get prefsStartedEmptyAfterCorruption => false;

String get prefsLoadOutcomeName => 'web';

Future<void> saveDeviceBindingBackup(Map<String, String> values) async {}

Future<Map<String, String>> readDeviceBindingBackup() async => const {};

Future<void> clearDeviceBindingBackup() async {}
