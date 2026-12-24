part of 'mobile_ironwood_migration_flow_screen.dart';

enum MobileIronwoodMigrationStep { intro, howItWorks, options, notifications }

const _migrationProgress = 60 / 196;

final mobileIronwoodMigrationStartMinimumDurationProvider = Provider<Duration>(
  (_) => const Duration(seconds: 2),
);
