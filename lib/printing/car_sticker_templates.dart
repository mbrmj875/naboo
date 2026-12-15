/// قوالب ملصق السيارة الجاهزة (25 قالباً في أربع مجموعات)، مأخوذة من تصاميم
/// Stitch في `docs/specs/car_sticker_designs/`.
///
/// كل قالب يحمل: شعار نابو واسمه بالذهبي في الزاوية العلوية اليمنى، شعار المحل
/// في وسط الرمز، وسطراً حراً يكتبه المحل في الأسفل. على الطابعة الحرارية تتحول
/// الألوان إلى أسود وأبيض تلقائياً.
library;

import 'car_sticker.dart';

enum StickerGroup {
  identity('هوية نابو'),
  formal('رسمي'),
  colorful('ملوّن'),
  modern('عصري');

  const StickerGroup(this.label);
  final String label;
}

enum StickerTemplate {
  idBand(StickerGroup.identity, 'شريط أزرق', StickerSize.s50x30),
  idFull(StickerGroup.identity, 'أزرق كامل', StickerSize.s60x40),
  idSash(StickerGroup.identity, 'وشاح ذهبي', StickerSize.s50x30),
  idFrame(StickerGroup.identity, 'إطار بزوايا ذهبية', StickerSize.s40x30),
  idSplit(StickerGroup.identity, 'شريط سفلي', StickerSize.s60x40),
  idShield(StickerGroup.identity, 'درع نابو', StickerSize.roll58),
  idCircuit(StickerGroup.identity, 'شبكة ذهبية', StickerSize.s50x30),
  fmCertificate(StickerGroup.formal, 'شهادة', StickerSize.s60x40),
  fmCard(StickerGroup.formal, 'بطاقة مصرفية', StickerSize.s50x30),
  fmDocument(StickerGroup.formal, 'وثيقة رسمية', StickerSize.s50x30),
  fmSeal(StickerGroup.formal, 'ختم', StickerSize.s40x30),
  fmSwiss(StickerGroup.formal, 'شبكة صارمة', StickerSize.s60x40),
  fmClassic(StickerGroup.formal, 'كلاسيكي', StickerSize.roll58),
  clTeal(StickerGroup.colorful, 'فيروزي ومرجاني', StickerSize.s50x30),
  clEmerald(StickerGroup.colorful, 'زمردي وكهرماني', StickerSize.s60x40),
  clMosaic(StickerGroup.colorful, 'فسيفساء', StickerSize.s50x30),
  clRetro(StickerGroup.colorful, 'كراج قديم', StickerSize.s40x30),
  clSport(StickerGroup.colorful, 'رياضي', StickerSize.s60x40),
  clSunset(StickerGroup.colorful, 'غروب', StickerSize.roll58),
  mdElectric(StickerGroup.modern, 'أزرق كهربائي', StickerSize.s50x30),
  mdDashboard(StickerGroup.modern, 'لوحة قياس', StickerSize.s60x40),
  mdMinimal(StickerGroup.modern, 'بسيط جداً', StickerSize.s40x30),
  mdTinted(StickerGroup.modern, 'لوح شفاف', StickerSize.s60x40),
  mdDark(StickerGroup.modern, 'داكن', StickerSize.s50x30),
  mdGrid(StickerGroup.modern, 'ورق مربعات', StickerSize.roll58);

  const StickerTemplate(this.group, this.label, this.size);
  final StickerGroup group;
  final String label;

  /// المقاس الذي صُمم له القالب (يتكيّف مع غيره).
  final StickerSize size;

  /// رقمه في معرض التصاميم (1–25).
  int get number => index + 1;

  static StickerTemplate? byName(Object? name) {
    for (final t in values) {
      if (t.name == name) return t;
    }
    return null;
  }
}
