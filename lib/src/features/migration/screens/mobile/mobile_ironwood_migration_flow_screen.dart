import 'dart:async';
import '../../../../core/navigation/mobile_page.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart'
    show CircularProgressIndicator, Dialog, Scaffold, showDialog;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/config/network_config.dart';
import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/formatting/number_format.dart';
import '../../../../core/formatting/zec_amount.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/privacy/privacy_mask.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/primitives.dart';
import '../../../../core/zcash/block_spacing.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/app_profile_picture.dart';
import '../../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../../core/widgets/mobile/mobile_transaction_progress_screen.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/block_spacing_provider.dart';
import '../../../../providers/network_privacy_provider.dart';
import '../../../../providers/privacy_mode_provider.dart';
import '../../../../providers/sync_provider.dart';
import '../../../../rust/api/sync.dart' as rust_sync;
import '../../models/ironwood_migration_presentation.dart';
import '../../models/ironwood_migration_upgrade_stop.dart';
import '../../models/mobile_ironwood_migration_attention_state.dart';
import '../../models/mobile_ironwood_migration_status_entry.dart';
import '../../models/pool_crossing.dart';
import '../../providers/ironwood_migration_announcement_provider.dart';
import '../../providers/ironwood_migration_coordinator_provider.dart';
import '../../providers/pool_migration_provider.dart';
import '../../services/ironwood_migration_service.dart';
import '../../widgets/ironwood_migration_analyzing_progress_bar.dart';
import '../../widgets/ironwood_migration_shimmer_text.dart';
import '../../widgets/mobile/mobile_ironwood_migration_attention.dart';
import '../../services/pool_migration_service.dart';
import '../../widgets/pool_migration_scene.dart';
import '../../widgets/pool_migration_text.dart';
import '../../../send/screens/mobile/mobile_send_screen.dart'
    show MobileSaplingParamsSheet;
import '../../../send/services/send_flow.dart'
    show SendReviewArgs, runSendBroadcast;
import '../ironwood_migration_flow_screen.dart';
import '../pool_migration_run.dart';
import '../../../../core/zcash/network_upgrade_hold.dart';
import '../../../../core/l10n/inline_spans.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/l10n/locale_typography.dart';

part 'mobile_ironwood_migration_models.dart';
part 'mobile_ironwood_migration_back_scope.dart';
part 'mobile_ironwood_migration_routes.dart';
part 'mobile_ironwood_migration_start.dart';
part 'mobile_ironwood_migration_schedule.dart';
part 'mobile_ironwood_migration_manage.dart';
part 'mobile_ironwood_migration_intro_options.dart';
part 'mobile_ironwood_migration_review.dart';
part 'mobile_ironwood_migration_live_states.dart';
part 'mobile_ironwood_migration_preview_surfaces.dart';
part 'mobile_ironwood_migration_redesigned_status.dart';
part 'mobile_ironwood_migration_fallbacks.dart';
part 'mobile_ironwood_migration_step_scaffold.dart';
part 'mobile_ironwood_migration_step_hero_process.dart';
part 'mobile_ironwood_migration_step_options.dart';
part 'mobile_ironwood_migration_step_review_card.dart';
part 'mobile_pool_migration_screens.dart';

bool supportsPrivateMobileIronwoodMigration({bool? isAndroid}) =>
    !(isAndroid ?? Platform.isAndroid);
