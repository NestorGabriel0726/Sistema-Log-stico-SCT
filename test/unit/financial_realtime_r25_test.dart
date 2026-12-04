import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/financial_realtime_dependencies.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/overview_snapshot.dart';
import 'package:transport_logistics/features/event/financial_receipts_query.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/utils/passage_financial_calculator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('R2.5 only published parents are watched and attachments use SELECT', () {
    expect(SupabaseRealtimeHub.publishedTables.containsAll(
      FinancialRealtimeDependencies.passages), isTrue);
    expect(FinancialRealtimeDependencies.readOnly.any(
      SupabaseRealtimeHub.publishedTables.contains), isFalse);
    expect(FinancialRealtimeDependencies.attachments, isEmpty);
    expect(FinancialRealtimeDependencies.summaries, containsAll(['events','event_days','event_passengers','passages','payments']));
  });

  test('R2.5 server totals reject wrong event, missing ids and invalid amounts', () {
    final row = <String,dynamic>{'event_id':'e','passage_id':'p','total_expected_cents':100,'total_paid_cents':90};
    expect(RemotePassageTotals.fromRow(row,'e').paidCents,90);
    expect(() => RemotePassageTotals.fromRow(row,'other'), throwsFormatException);
    expect(() => RemotePassageTotals.fromRow({...row,'passage_id':null},'e'), throwsFormatException);
    expect(() => RemotePassageTotals.fromRow({...row,'total_paid_cents':-1},'e'), throwsFormatException);
  });

  test('R2.5 Dashboard rejects inconsistent per-passage totals instead of displaying mixed snapshots', () {
    final store=LocalAppStore();
    addTearDown(store.dispose);
    store.signIn(name:'Coordinator',role:UserRole.coordinator);
    final id=SeedData.eventId;
    final event=store.eventById(id)!;
    final pax=store.passengersForEvent(id);
    final passages=store.passagesForEvent(id).map((g) {
      // Use stable IDs as required by a real remote read.
      return g.copyWith(paymentRecords: [
        for (var i=0;i<g.paymentRecords.length;i++)
          PaymentRecord(id:'${g.id}-$i', amountCents:g.paymentRecords[i].amountCents,
            method:g.paymentRecords[i].method, paymentDate:g.paymentRecords[i].paymentDate,
            allocations:g.paymentRecords[i].allocations),
      ]);
    }).toList();
    final totals = passages.map((g) => RemotePassageTotals(g.id,
      pax.where((p)=>g.passengerIds.contains(p.id)).fold<int>(0,
        (sum,p)=>sum+PassageFinancialCalculator.expectedCentsForPassenger(p,event)),g.paidCents)).toList();
    OverviewSnapshot snapshot(List<RemotePassageTotals> server) => OverviewSnapshot.fromData(
      event:event,days:store.daysForEvent(id),passengers:pax,vehicles:store.vehiclesForEvent(id),
      allocations:store.allocationsForEvent(id,activeOnly:false),passages:passages,serverTotals:server);
    expect(snapshot(totals).finance.paidCents,store.financeSummary(id).paidCents);
    expect(()=>snapshot([]),throwsFormatException);
    final first=totals.first;
    expect(()=>snapshot([RemotePassageTotals(first.passageId,first.expectedCents+1,first.paidCents),...totals.skip(1)]),throwsFormatException);
    expect(()=>snapshot([RemotePassageTotals(first.passageId,first.expectedCents,first.paidCents+1),...totals.skip(1)]),throwsFormatException);
    expect(()=>snapshot([first,...totals]),throwsFormatException);
  });

  test('R2.5 receipts by civil date count each transaction once, exclude voids and do not count destinations', () {
    final date=CivilDate.parse('2026-12-04');
    final group=PassageGroup(id:'p',eventId:'e',buyerName:'Buyer',passengerIds:['a'],paidCents:500,
      createdAt:DateTime(2026,12,4), paymentRecords:[
        PaymentRecord(id:'pix',amountCents:300,method:PaymentMethod.pix,paymentDate:date),
        PaymentRecord(id:'cash',amountCents:200,method:PaymentMethod.cash,paymentDate:date),
      ],voidedPaymentRecords:[PaymentRecord(id:'void',amountCents:1000,method:PaymentMethod.pix,
        paymentDate:date,voidedAt:DateTime(2026,12,4))]);
    final result=FinancialReceiptsQuery.query(passages:[group]);
    expect(result.periodTotalCents,500);
    expect(result.periodPixCents,300);
    expect(result.periodCashCents,200);
    expect(result.periodTransactionCount,2);
  });
}
