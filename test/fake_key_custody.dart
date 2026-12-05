import 'package:onenote/lock/key_custody.dart';

class FakeKeyCustody extends KeyCustody {
  final Map<String, String> items = {};
  bool failTake = false;

  @override
  bool get supported => true;

  @override
  Future<bool> has(String account) async => items.containsKey(account);

  @override
  Future<void> put(String account, String payload) async {
    items[account] = payload;
  }

  @override
  Future<String?> take(String account) async =>
      failTake ? null : items[account];

  @override
  Future<void> drop(String account) async {
    items.remove(account);
  }

  @override
  Future<void> dropSpace(String prefix) async {
    items.removeWhere((account, _) => account.startsWith(prefix));
  }
}