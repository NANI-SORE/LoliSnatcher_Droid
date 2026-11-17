# Viewer filter refresh

Opening a viewer now refreshes only its handler. Rule, option, catalog and timer changes still refresh all loaded handlers, but tab membership is indexed once per pass instead of repeatedly scanning every saved tab. The index is invalidated synchronously when tabs change, preserving cancellation for removed tabs.

A targeted viewer pass cannot supersede a current global pass for the same handler. This preserves the tab update when that viewer closes during a filtering batch. Generation and identity-token checks protect overlapping refreshes.

No tab limit, storage migration or filter-rule behavior change. Source scopes, hidden-item behavior and cooperative complete-list publication remain. This branch does not acquire backup-restore/request-scope dependencies from the integration branch.

Critical regressions cover 17,000 tabs, global rule changes, removal during batching, standalone viewers and overlapping open/close operations. Profiling tools and captured data remain local documentation and are not part of this fix.

Validation: 8 tests passed across `viewer_filter_refresh_test.dart` and `search_handler_booru_replacement_test.dart`; targeted Dart analysis reported no issues. The viewer regressions include 17,000 real handlers and deterministic membership-work bounds.
