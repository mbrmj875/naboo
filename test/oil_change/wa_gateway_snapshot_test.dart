import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/models/tenant_whatsapp_gateway_record.dart';

void main() {
  test('حفظ حالة واتساب على الجهاز واسترجاعها كما هي', () {
    final cases = [
      TenantWhatsappGatewayRecord(
        evolutionInstanceName: 'shop_x',
        status: TenantWhatsappGatewayStatus.connected,
        whatsappPhone: '9647700000000',
        updatedAt: DateTime.utc(2026, 12, 4, 9),
        provider: TenantWhatsappProvider.cloudApi,
        cloudSetupStatus: 'ready',
        readyState: WhatsappReadyState.ready,
        ratingAutoReply: false,
      ),
      const TenantWhatsappGatewayRecord(
        evolutionInstanceName: '',
        status: TenantWhatsappGatewayStatus.connected,
        provider: TenantWhatsappProvider.dualhook,
        cloudSetupStatus: 'pending',
        readyState: WhatsappReadyState.preparing,
      ),
      const TenantWhatsappGatewayRecord(
        evolutionInstanceName: 'q',
        status: TenantWhatsappGatewayStatus.unknown,
      ),
    ];
    for (final r in cases) {
      final back = TenantWhatsappGatewayRecord.fromMap(r.toMap());
      expect(back.status, r.status);
      expect(back.provider, r.provider);
      expect(back.readyState, r.readyState);
      expect(back.cloudSetupStatus, r.cloudSetupStatus);
      expect(back.whatsappPhone, r.whatsappPhone);
      expect(back.updatedAt, r.updatedAt);
      expect(back.ratingAutoReply, r.ratingAutoReply);
      expect(back.evolutionInstanceName, r.evolutionInstanceName);
    }
  });
}
