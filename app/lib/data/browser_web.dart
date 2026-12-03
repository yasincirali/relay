import 'package:web/web.dart' as web;

bool get canRedirect => true;
void redirectTo(String url) => web.window.location.assign(url);

/// Kod tek kullanımlık; yenilemede tekrar denenmesin ve geçmişte kalmasın.
void dropQuery() => web.window.history.replaceState(null, '', web.window.location.pathname);
