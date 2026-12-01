/// The delegates Vizor features in the directory on each network, shipped
/// as app data (contracts-v1 section 11.10). A row features its registry
/// entry only while that entry holds the row's handle and address, so a
/// re-registered delegate drops out until a release names its new entry.
/// Changing who is featured takes an app release.
library;

import 'proxy_delegation_models.dart';

/// The featured rows per wallet network, in the order the directory shows
/// them. A network without a list features nobody.
const kProxyFeaturedDelegates = <String, List<FeaturedDelegate>>{
  'main': [],
  'test': [],
};
