import 'dart:async';
import '../../../core/navigation/mobile_sidebar_exit.dart';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart'
    show
        Colors,
        CircularProgressIndicator,
        Divider,
        LinearProgressIndicator,
        Scaffold;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../main.dart' show log;
import '../../../core/config/network_config.dart';
import '../../../core/formatting/number_format.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/inline_spans.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/l10n/untranslated_text_log.dart';
import '../../../core/layout/app_desktop_backdrop_shell.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/profile_pictures.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/primitives.dart';
import '../../../core/zcash/block_spacing.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_carousel.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/block_spacing_provider.dart';
import '../../../providers/network_upgrade_window_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../services/qr_scanner.dart';
import '../../keystone/services/keystone_batch_signing.dart';
import '../../keystone/widgets/keystone_pczt_qr_stage.dart';
import '../../keystone/widgets/keystone_qr_scanner_card.dart';
import '../../airgapped_signing/widgets/airgapped_signing_focus.dart';
import '../../airgapped_signing/widgets/airgapped_signing_qr.dart';
import '../../keystone/widgets/keystone_scan_help.dart';
import '../../send/screens/send_review_screen.dart' show SendReviewScreen;
import '../../send/services/send_flow.dart'
    show SendReviewArgs, runSendBroadcast;
import '../../send/widgets/sapling_params_prompt.dart';
import '../models/ironwood_migration_presentation.dart';
import '../models/mobile_ironwood_migration_status_entry.dart';
import '../models/pool_crossing.dart';
import '../providers/ironwood_migration_announcement_provider.dart';
import '../providers/optional_orchard_migration_provider.dart';
import '../widgets/optional_orchard_migration.dart';
import '../providers/ironwood_migration_coordinator_provider.dart';
import '../providers/ironwood_migration_privacy_lock_provider.dart';
import '../providers/pool_migration_provider.dart';
import '../services/ironwood_migration_service.dart';
import '../widgets/ironwood_migration_shimmer_text.dart';
import '../widgets/mobile/mobile_ironwood_keystone_signing_view.dart';
import '../widgets/pool_migration_scene.dart';
import '../widgets/pool_migration_text.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../core/zcash/wallet_error_code.dart';
import 'pool_migration_run.dart';

part 'ironwood_migration_flow/models.dart';
part 'ironwood_migration_flow/routes.dart';
part 'ironwood_migration_flow/keystone_signing.dart';
part 'ironwood_migration_flow/shell_intro_options.dart';
part 'ironwood_migration_flow/private_status.dart';
part 'ironwood_migration_flow/private_review.dart';
part 'ironwood_migration_flow/immediate_review.dart';
part 'ironwood_migration_flow/pool_migration.dart';
part 'ironwood_migration_flow/schedule.dart';
part 'ironwood_migration_flow/migration_batch_status.dart';
part 'ironwood_migration_flow/transfer_status.dart';
part 'ironwood_migration_flow/review_plan.dart';
part 'ironwood_migration_flow/legacy_status.dart';
part 'ironwood_migration_flow/shared_widgets.dart';
