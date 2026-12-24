import 'dart:math';

import 'package:flutter/material.dart'
    show InputDecoration, Material, MaterialType, TextField;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import 'payment_link_action.dart';
import 'payment_link_card_motion.dart';
import 'payment_link_skeleton.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/l10n/locale_typography.dart';

const _amountCaretWidth = 2.0;
const _amountCaretHeight = 34.0;
const _amountElementGap = AppSpacing.xxs;
const _supportingValueShadows = <Shadow>[
  Shadow(color: Color(0x8C000000), offset: Offset(0, 1), blurRadius: 1),
];

/// All designs understood by saved cards and incoming links, including retired
/// designs. Keep their names stable because they are also the protocol IDs.
enum PaymentLinkCardArtwork {
  knight('payment_link_card_knight.webp'),
  chestLava('payment_link_card_chest_lava.webp'),
  chestCave('payment_link_card_chest_cave.webp'),
  dragon('payment_link_card_dragon.webp'),
  knightMagic('payment_link_card_knight_magic.webp'),
  gandalf('payment_link_card_gandalf.webp'),
  rogueCat('payment_link_card_rogue_cat.webp'),
  crystal('payment_link_card_crystal.webp'),
  diamond('payment_link_card_diamond.webp'),
  ruby('payment_link_card_ruby.webp'),
  coin('payment_link_card_coin.webp'),
  gift('payment_link_card_gift.webp'),
  christmasRide('payment_link_card_christmas_ride.webp'),
  goldenOrnament('payment_link_card_golden_ornament.webp'),
  snowAngel('payment_link_card_snow_angel.webp');

  const PaymentLinkCardArtwork(this.fileName);

  final String fileName;

  /// Clear this list after the promotion. Keep the enum entries and assets
  /// so existing cards continue to display their original designs.
  static const featuredArtworks = <PaymentLinkCardArtwork>[
    christmasRide,
    goldenOrnament,
    snowAngel,
  ];

  /// New cards only, in picker order. Mixed groups shuffle this entire list.
  static const selectableArtworks = [
    ...featuredArtworks,
    knight,
    chestLava,
    chestCave,
    dragon,
    knightMagic,
    gandalf,
    rogueCat,
    crystal,
    diamond,
    ruby,
    coin,
    gift,
  ];

  static PaymentLinkCardArtwork randomDefault() {
    final choices = featuredArtworks.isEmpty
        ? selectableArtworks
        : featuredArtworks;
    return choices[Random().nextInt(choices.length)];
  }

  /// Name read aloud for the artwork.
  String semanticLabel(AppLocalizations l10n) => switch (this) {
    PaymentLinkCardArtwork.knight => l10n.commonKnight,
    PaymentLinkCardArtwork.chestLava => l10n.paymentLinkArtworkChestLava,
    PaymentLinkCardArtwork.chestCave => l10n.paymentLinkArtworkChestCave,
    PaymentLinkCardArtwork.dragon => l10n.paymentLinkArtworkDragon,
    PaymentLinkCardArtwork.knightMagic => l10n.paymentLinkArtworkKnightMagic,
    PaymentLinkCardArtwork.gandalf => l10n.commonWizard,
    PaymentLinkCardArtwork.crystal => l10n.paymentLinkArtworkCrystal,
    PaymentLinkCardArtwork.diamond => l10n.paymentLinkArtworkDiamond,
    PaymentLinkCardArtwork.ruby => l10n.paymentLinkArtworkRuby,
    PaymentLinkCardArtwork.coin => l10n.paymentLinkArtworkCoin,
    PaymentLinkCardArtwork.gift => l10n.paymentLinkArtworkGift,
    PaymentLinkCardArtwork.rogueCat => l10n.paymentLinkArtworkRogueCat,
    PaymentLinkCardArtwork.christmasRide =>
      l10n.paymentLinkArtworkChristmasRide,
    PaymentLinkCardArtwork.goldenOrnament =>
      l10n.paymentLinkArtworkGoldenOrnament,
    PaymentLinkCardArtwork.snowAngel => l10n.paymentLinkArtworkSnowAngel,
  };

  String get assetPath => 'assets/illustrations/payment_links/$fileName';

  String get protocolId => name;

  static PaymentLinkCardArtwork fromProtocolId(String? id) {
    for (final artwork in values) {
      if (artwork.protocolId == id) return artwork;
    }
    return gift;
  }
}

/// Designs for a mixed group, in card order. Every design appears once per
/// round in a shuffled order, and no two neighbouring cards share one.
List<PaymentLinkCardArtwork> paymentLinkMixedArtworks(
  int count, {
  Random? random,
}) {
  final rng = random ?? Random();
  final artworks = <PaymentLinkCardArtwork>[];
  while (artworks.length < count) {
    final round = [...PaymentLinkCardArtwork.selectableArtworks]..shuffle(rng);
    if (artworks.isNotEmpty && round.first == artworks.last) {
      round.add(round.removeAt(0));
    }
    artworks.addAll(round);
  }
  return artworks.sublist(0, count);
}

/// A Card's artwork faded to grayscale, for a Card another wallet claimed: the
/// design stays recognisable but reads as out of play.
class PaymentLinkDimmedArtwork extends StatelessWidget {
  const PaymentLinkDimmedArtwork({required this.child, super.key});

  final Widget child;

  static const _grayscale = ColorFilter.matrix(<double>[
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 1, 0, //
  ]);

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: 0.45,
    child: ColorFiltered(colorFilter: _grayscale, child: child),
  );
}

/// Figma `_CARD` presentation component.
///
/// [amountText] selects a static front state: null renders the default prompt,
/// an empty string renders the active caret state, and a non-empty string
/// renders the value state. Supplying [amountController] and [amountFocusNode]
/// switches that row to a real desktop text field with native selection and a
/// blinking caret. [showBack] switches to the message side; supplying
/// [messageController] and [messageFocusNode] makes that side editable.
class PaymentLinkGiftCard extends StatefulWidget {
  const PaymentLinkGiftCard({
    required this.artwork,
    this.cardWidth = width,
    this.cardHeight = height,
    this.amountText,
    this.amountController,
    this.amountFocusNode,
    this.amountEditorKey,
    this.amountInputFormatters = const [],
    this.onAmountChanged,
    this.maxAmountText,
    this.onUseMax,
    this.showMaxButton = false,
    this.supportingText,
    this.supportingTextBuilder,
    this.supportingLoading = false,
    this.currencySymbol = 'ZEC', // l10n-ignore: amount format
    this.emptyAmountLabel,
    this.showCaret = true,
    this.showAmount = true,
    this.showBack = false,
    this.message = '',
    this.messageController,
    this.messageFocusNode,
    this.messageEditorKey,
    this.messageInputFormatters = const [],
    this.onMessageChanged,
    this.emptyMessageLabel,
    this.maxMessageLength = 128,
    this.messageCharacterCount,
    this.onTap,
    this.onDeleteMessage,
    this.semanticLabel,
    super.key,
  }) : assert(cardWidth > 0),
       assert(cardHeight > 0),
       assert(maxMessageLength > 0),
       assert(
         (amountController == null) == (amountFocusNode == null),
         'amountController and amountFocusNode must be supplied together.',
       ),
       assert(
         amountController == null || !showBack,
         'The amount editor is only available on the front of the card.',
       ),
       assert(
         (messageController == null) == (messageFocusNode == null),
         'messageController and messageFocusNode must be supplied together.',
       ),
       assert(
         messageController == null || showBack,
         'The message editor is only available on the back of the card.',
       ),
       assert(
         messageCharacterCount == null ||
             (messageCharacterCount >= 0 &&
                 messageCharacterCount <= maxMessageLength),
       );

  static const double width = PaymentLinkCardMotion.defaultWidth;
  static const double height = PaymentLinkCardMotion.defaultHeight;

  final PaymentLinkCardArtwork artwork;
  final double cardWidth;
  final double cardHeight;

  /// Null is the default state; empty is active; non-empty is the value state.
  final String? amountText;

  /// False draws the front's artwork alone, for a page that shows the
  /// amount beside the card.
  final bool showAmount;
  final TextEditingController? amountController;
  final FocusNode? amountFocusNode;
  final Key? amountEditorKey;
  final List<TextInputFormatter> amountInputFormatters;
  final ValueChanged<String>? onAmountChanged;
  final String? maxAmountText;
  final VoidCallback? onUseMax;
  final bool showMaxButton;
  final String? supportingText;

  /// Wraps the styled supporting value independently of the amount editor.
  final TransitionBuilder? supportingTextBuilder;
  final bool supportingLoading;
  final String currencySymbol;
  final String? emptyAmountLabel;
  final bool showCaret;

  final bool showBack;
  final String message;
  final TextEditingController? messageController;
  final FocusNode? messageFocusNode;
  final Key? messageEditorKey;
  final List<TextInputFormatter> messageInputFormatters;
  final ValueChanged<String>? onMessageChanged;
  final String? emptyMessageLabel;
  final int maxMessageLength;
  final int? messageCharacterCount;

  final VoidCallback? onTap;
  final VoidCallback? onDeleteMessage;
  final String? semanticLabel;

  bool get hasAmountEditor =>
      amountController != null && amountFocusNode != null;
  bool get hasMessageEditor =>
      messageController != null && messageFocusNode != null;

  @override
  State<PaymentLinkGiftCard> createState() => _PaymentLinkGiftCardState();
}

class _PaymentLinkGiftCardState extends State<PaymentLinkGiftCard> {
  bool _hovered = false;
  bool _keyboardFocusRequestPending = false;
  bool _showEditorKeyboardFocusRing = false;
  bool _listeningForKeyboardTraversal = false;

  @override
  void initState() {
    super.initState();
    widget.amountFocusNode?.addListener(_handleAmountFocusChanged);
    widget.amountController?.addListener(_handleAmountControllerChanged);
    widget.messageFocusNode?.addListener(_handleMessageFocusChanged);
    widget.messageController?.addListener(_handleMessageControllerChanged);
    _updateKeyboardTraversalListener();
  }

  @override
  void didUpdateWidget(covariant PaymentLinkGiftCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final editorFocusNodeChanged =
        oldWidget.amountFocusNode != widget.amountFocusNode ||
        oldWidget.messageFocusNode != widget.messageFocusNode;
    if (oldWidget.amountFocusNode != widget.amountFocusNode) {
      oldWidget.amountFocusNode?.removeListener(_handleAmountFocusChanged);
      widget.amountFocusNode?.addListener(_handleAmountFocusChanged);
    }
    if (oldWidget.amountController != widget.amountController) {
      oldWidget.amountController?.removeListener(
        _handleAmountControllerChanged,
      );
      widget.amountController?.addListener(_handleAmountControllerChanged);
    }
    if (oldWidget.messageFocusNode != widget.messageFocusNode) {
      oldWidget.messageFocusNode?.removeListener(_handleMessageFocusChanged);
      widget.messageFocusNode?.addListener(_handleMessageFocusChanged);
    }
    if (oldWidget.messageController != widget.messageController) {
      oldWidget.messageController?.removeListener(
        _handleMessageControllerChanged,
      );
      widget.messageController?.addListener(_handleMessageControllerChanged);
    }
    if (editorFocusNodeChanged) {
      _keyboardFocusRequestPending = false;
      _showEditorKeyboardFocusRing = false;
    }
    _updateKeyboardTraversalListener();
  }

  @override
  void dispose() {
    widget.amountFocusNode?.removeListener(_handleAmountFocusChanged);
    widget.amountController?.removeListener(_handleAmountControllerChanged);
    widget.messageFocusNode?.removeListener(_handleMessageFocusChanged);
    widget.messageController?.removeListener(_handleMessageControllerChanged);
    if (_listeningForKeyboardTraversal) {
      FocusManager.instance.removeEarlyKeyEventHandler(
        _handleKeyboardTraversal,
      );
    }
    super.dispose();
  }

  void _handleAmountFocusChanged() {
    _handleEditorFocusChanged(widget.amountFocusNode);
  }

  void _handleAmountControllerChanged() {
    if (mounted) setState(() {});
  }

  void _handleMessageFocusChanged() {
    _handleEditorFocusChanged(widget.messageFocusNode);
  }

  void _handleMessageControllerChanged() {
    if (mounted) setState(() {});
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  void _handleEditorFocusChanged(FocusNode? focusNode) {
    if (!mounted || focusNode == null) return;
    setState(() {
      if (focusNode.hasFocus) {
        _showEditorKeyboardFocusRing = _keyboardFocusRequestPending;
      } else {
        _showEditorKeyboardFocusRing = false;
      }
    });
  }

  void _handleEditorPointerDown(PointerDownEvent event) {
    _keyboardFocusRequestPending = false;
    if (!_showEditorKeyboardFocusRing) return;
    setState(() => _showEditorKeyboardFocusRing = false);
  }

  void _updateKeyboardTraversalListener() {
    final hasEditor = widget.hasAmountEditor || widget.hasMessageEditor;
    if (hasEditor == _listeningForKeyboardTraversal) return;
    _listeningForKeyboardTraversal = hasEditor;
    if (hasEditor) {
      FocusManager.instance.addEarlyKeyEventHandler(_handleKeyboardTraversal);
    } else {
      FocusManager.instance.removeEarlyKeyEventHandler(
        _handleKeyboardTraversal,
      );
    }
  }

  KeyEventResult _handleKeyboardTraversal(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.tab) {
      return KeyEventResult.ignored;
    }
    _keyboardFocusRequestPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keyboardFocusRequestPending = false;
    });
    return KeyEventResult.ignored;
  }

  void _activateEditor() {
    final focusNode = widget.hasAmountEditor
        ? widget.amountFocusNode!
        : widget.messageFocusNode!;
    if (!focusNode.hasFocus) {
      final controller = widget.hasAmountEditor
          ? widget.amountController!
          : widget.messageController!;
      controller.selection = TextSelection.collapsed(
        offset: controller.text.length,
      );
      focusNode.requestFocus();
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final motion = PaymentLinkCardMotionScope.maybeOf(context);
    final label =
        widget.semanticLabel ??
        (widget.showBack
            ? context.l10n.paymentLinkGiftCardMessageSemantic
            : context.l10n.paymentLinkGiftCardDesignSemantic(
                widget.artwork.semanticLabel(context.l10n),
              ));
    final amount = widget.hasAmountEditor
        ? widget.amountController!.text
        : widget.amountText;
    final showMaxButton =
        !widget.showBack &&
        widget.showMaxButton &&
        amount?.isNotEmpty == true &&
        widget.maxAmountText != null &&
        widget.onUseMax != null;
    final card = SizedBox(
      width: widget.cardWidth,
      height: widget.cardHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.large),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.showBack)
              _PaymentLinkGiftCardBackBackground(motion: motion)
            else
              _PaymentLinkGiftCardFrontBackground(
                artwork: widget.artwork,
                motion: motion,
              ),
            if (widget.showBack)
              _PaymentLinkGiftCardBackContent(
                message: widget.message,
                messageController: widget.messageController,
                messageFocusNode: widget.messageFocusNode,
                messageEditorKey: widget.messageEditorKey,
                messageInputFormatters: widget.messageInputFormatters,
                onMessageChanged: widget.onMessageChanged,
                emptyMessageLabel:
                    widget.emptyMessageLabel ??
                    context.l10n.paymentLinkStartTyping,
                maxMessageLength: widget.maxMessageLength,
                messageCharacterCount: widget.messageCharacterCount,
                onDeleteMessage: widget.onDeleteMessage,
                semanticLabel: label,
              )
            else if (widget.showAmount)
              _PaymentLinkGiftCardFrontContent(
                amountText: widget.amountText,
                amountController: widget.amountController,
                amountFocusNode: widget.amountFocusNode,
                amountEditorKey: widget.amountEditorKey,
                amountInputFormatters: widget.amountInputFormatters,
                onAmountChanged: widget.onAmountChanged,
                maxAmountText: widget.maxAmountText,
                onUseMax: widget.onUseMax,
                showInlineMax: !showMaxButton,
                supportingText: widget.supportingText,
                supportingTextBuilder: widget.supportingTextBuilder,
                supportingLoading: widget.supportingLoading,
                currencySymbol: widget.currencySymbol,
                emptyAmountLabel:
                    widget.emptyAmountLabel ?? context.l10n.commonEnterAmount,
                semanticLabel: label,
                showCaret: widget.showCaret,
                motion: motion,
                cardWidth: widget.cardWidth,
              ),
            if (showMaxButton)
              Positioned(
                top: AppSpacing.sm,
                right: AppSpacing.sm,
                child: Semantics(
                  label: context.l10n.paymentLinkUseMaxCurrencySemantic(
                    widget.maxAmountText ?? '',
                    widget.currencySymbol,
                  ),
                  button: true,
                  child: AppButton(
                    key: const ValueKey('payment_link_max_button'),
                    onPressed: widget.onUseMax,
                    variant: AppButtonVariant.secondary,
                    size: AppButtonSize.small,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                    child: Text(context.l10n.sendMaxButton),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (widget.hasAmountEditor || widget.hasMessageEditor) {
      final editorName = widget.hasAmountEditor ? 'amount' : 'message';
      final focusNode = widget.hasAmountEditor
          ? widget.amountFocusNode!
          : widget.messageFocusNode!;
      final focused = focusNode.hasFocus;
      final showKeyboardFocusRing = focused && _showEditorKeyboardFocusRing;
      final showHoverRing = _hovered && !focused;
      return MouseRegion(
        key: ValueKey('payment_link_${editorName}_input_mouse_region'),
        cursor: SystemMouseCursors.text,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: Listener(
          onPointerDown: _handleEditorPointerDown,
          child: GestureDetector(
            excludeFromSemantics: true,
            behavior: HitTestBehavior.opaque,
            onTap: _activateEditor,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                card,
                if (showKeyboardFocusRing || showHoverRing)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        key: ValueKey(
                          showKeyboardFocusRing
                              ? 'payment_link_${editorName}_focus_ring'
                              : 'payment_link_${editorName}_hover_ring',
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(AppRadii.large),
                          border: Border.all(
                            color: showKeyboardFocusRing
                                ? context.colors.state.focusRing
                                : context.colors.border.strong,
                            width: showKeyboardFocusRing ? 2 : 1.5,
                            strokeAlign: BorderSide.strokeAlignOutside,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    if (widget.onTap == null) {
      return Semantics(image: true, label: label, child: card);
    }
    return PaymentLinkAction(
      onPressed: widget.onTap,
      semanticLabel: label,
      excludeChildSemantics:
          widget.onDeleteMessage == null && widget.onUseMax == null,
      builder: (context, hovered, focused) => Stack(
        clipBehavior: Clip.none,
        children: [
          card,
          if (hovered || focused)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadii.large),
                    border: Border.all(
                      color: focused
                          ? context.colors.state.focusRing
                          : context.colors.border.strong,
                      width: focused ? 2 : 1.5,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PaymentLinkGiftCardFrontBackground extends StatelessWidget {
  const _PaymentLinkGiftCardFrontBackground({
    required this.artwork,
    required this.motion,
  });

  final PaymentLinkCardArtwork artwork;
  final PaymentLinkCardMotionScope? motion;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          artwork.assetPath,
          fit: BoxFit.cover,
          semanticLabel: artwork.semanticLabel(context.l10n),
        ),
        const DecoratedBox(
          key: ValueKey('payment_link_card_artwork_fade'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x00000000), Color(0xB3000000)],
              stops: [0.48024, 0.73518],
            ),
          ),
        ),
        if (motion case final motion?)
          PaymentLinkCardHoloShine(light: motion.light),
      ],
    );
  }
}

class _PaymentLinkGiftCardFrontContent extends StatelessWidget {
  const _PaymentLinkGiftCardFrontContent({
    required this.amountText,
    required this.amountController,
    required this.amountFocusNode,
    required this.amountEditorKey,
    required this.amountInputFormatters,
    required this.onAmountChanged,
    required this.maxAmountText,
    required this.onUseMax,
    required this.showInlineMax,
    required this.supportingText,
    required this.supportingTextBuilder,
    required this.supportingLoading,
    required this.currencySymbol,
    required this.emptyAmountLabel,
    required this.semanticLabel,
    required this.showCaret,
    required this.motion,
    required this.cardWidth,
  });

  final String? amountText;
  final TextEditingController? amountController;
  final FocusNode? amountFocusNode;
  final Key? amountEditorKey;
  final List<TextInputFormatter> amountInputFormatters;
  final ValueChanged<String>? onAmountChanged;
  final String? maxAmountText;
  final VoidCallback? onUseMax;
  final bool showInlineMax;
  final String? supportingText;
  final TransitionBuilder? supportingTextBuilder;
  final bool supportingLoading;
  final String currencySymbol;
  final String emptyAmountLabel;
  final String semanticLabel;
  final bool showCaret;
  final PaymentLinkCardMotionScope? motion;
  final double cardWidth;

  @override
  Widget build(BuildContext context) {
    final cardTextColor = context.colors.text.homeCard;
    final editing = amountController != null && amountFocusNode != null;
    final amount = editing ? amountController!.text : amountText;
    final maxAmount = maxAmountText;
    final visibleSupportingText = amount == null ? null : supportingText;
    return Positioned(
      left: AppSpacing.md,
      right: AppSpacing.md,
      bottom: AppSpacing.md,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (amount != null || (showInlineMax && maxAmount != null)) ...[
            if (amount != null && supportingLoading) ...[
              Semantics(
                label: context.l10n.paymentLinkFiatLoadingSemantic,
                child: ExcludeSemantics(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        r'$',
                        style: AppTypography.labelLarge.copyWith(
                          color: cardTextColor,
                          shadows: _supportingValueShadows,
                        ),
                      ),
                      const SizedBox(width: 2),
                      PaymentLinkSkeletonBar(
                        key: const ValueKey(
                          'payment_link_fiat_loading_placeholder',
                        ),
                        width: 48,
                        height: 12,
                        colors: [
                          cardTextColor,
                          cardTextColor.withValues(alpha: 0.15),
                        ],
                        shimmerKey: const ValueKey(
                          'payment_link_fiat_loading_shimmer',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
            ] else if (visibleSupportingText case final supporting?) ...[
              _buildSupportingText(context, supporting, cardTextColor),
              const SizedBox(height: AppSpacing.xs),
            ] else if (showInlineMax && maxAmount != null) ...[
              if (onUseMax == null)
                Text(
                  context.l10n.paymentLinkUseMaxSemantic(maxAmount),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelLarge.copyWith(
                    color: cardTextColor,
                  ),
                )
              else
                PaymentLinkAction(
                  onPressed: onUseMax,
                  semanticLabel: context.l10n.paymentLinkUseMaxCurrencySemantic(
                    maxAmount,
                    currencySymbol,
                  ),
                  builder: (context, hovered, focused) => Text(
                    context.l10n.paymentLinkUseMaxSemantic(maxAmount),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge.copyWith(
                      color: cardTextColor,
                      decoration: hovered || focused
                          ? TextDecoration.underline
                          : TextDecoration.none,
                      decorationColor: cardTextColor,
                    ),
                  ),
                ),
              const SizedBox(height: AppSpacing.xs),
            ],
          ],
          if (editing)
            _PaymentLinkAmountTextField(
              key: const ValueKey('payment_link_amount_text_field'),
              editorKey: amountEditorKey,
              controller: amountController!,
              focusNode: amountFocusNode!,
              inputFormatters: amountInputFormatters,
              onChanged: onAmountChanged,
              currencySymbol: currencySymbol,
              emptyAmountLabel: emptyAmountLabel,
              semanticLabel: semanticLabel,
              cardTextColor: cardTextColor,
              availableWidth: cardWidth - (AppSpacing.md * 2),
            )
          else if (amount == null)
            Text(
              emptyAmountLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.headlineLarge.copyWith(
                color: cardTextColor.withValues(alpha: 0.55),
              ),
            )
          else
            _PaymentLinkStaticAmountRow(
              amount: amount,
              currencySymbol: currencySymbol,
              showCaret: showCaret,
              cardTextColor: cardTextColor,
              motion: motion,
            ),
        ],
      ),
    );
  }

  Widget _buildSupportingText(BuildContext context, String value, Color color) {
    final text = Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.labelLarge.copyWith(
        color: color,
        shadows: _supportingValueShadows,
      ),
    );
    return supportingTextBuilder?.call(context, text) ?? text;
  }
}

class _PaymentLinkStaticAmountRow extends StatelessWidget {
  const _PaymentLinkStaticAmountRow({
    required this.amount,
    required this.currencySymbol,
    required this.showCaret,
    required this.cardTextColor,
    required this.motion,
  });

  final String amount;
  final String currencySymbol;
  final bool showCaret;
  final Color cardTextColor;
  final PaymentLinkCardMotionScope? motion;

  @override
  Widget build(BuildContext context) {
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (amount.isNotEmpty) ...[
          Flexible(
            child: Text(
              amount,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.displayLarge.copyWith(color: cardTextColor),
            ),
          ),
          const SizedBox(width: AppSpacing.xxs),
        ],
        if (showCaret) ...[
          Container(
            width: _amountCaretWidth,
            height: _amountCaretHeight,
            decoration: BoxDecoration(
              color: cardTextColor,
              borderRadius: BorderRadius.circular(AppRadii.full),
            ),
          ),
          if (currencySymbol.isNotEmpty) const SizedBox(width: AppSpacing.xxs),
        ],
        if (currencySymbol.isNotEmpty)
          _PaymentLinkCurrencyLabel(
            currencySymbol: currencySymbol,
            cardTextColor: cardTextColor,
            valueStyle: true,
          ),
      ],
    );
    final cardMotion = motion;
    if (cardMotion == null) return row;
    return PaymentLinkCardMetallicShine(
      light: cardMotion.light,
      rotation: cardMotion.rotation,
      child: row,
    );
  }
}

class _PaymentLinkAmountTextField extends StatelessWidget {
  const _PaymentLinkAmountTextField({
    required this.editorKey,
    required this.controller,
    required this.focusNode,
    required this.inputFormatters,
    required this.onChanged,
    required this.currencySymbol,
    required this.emptyAmountLabel,
    required this.semanticLabel,
    required this.cardTextColor,
    required this.availableWidth,
    super.key,
  });

  final Key? editorKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<TextInputFormatter> inputFormatters;
  final ValueChanged<String>? onChanged;
  final String currencySymbol;
  final String emptyAmountLabel;
  final String semanticLabel;
  final Color cardTextColor;
  final double availableWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        _buildContent(context, availableWidth.clamp(0.0, constraints.maxWidth)),
  );

  Widget _buildContent(BuildContext context, double availableWidth) {
    final focused = focusNode.hasFocus;
    final value = controller.text;
    final style = AppTypography.headlineLarge.copyWith(color: cardTextColor);
    final currencyStyle = AppTypography.headlineMedium.copyWith(
      color: cardTextColor.withValues(alpha: 0.55),
    );
    final strutStyle = StrutStyle.fromTextStyle(style, forceStrutHeight: true);
    final showCurrency = focused || value.isNotEmpty;
    final cursorGap = focused && value.isNotEmpty ? _amountElementGap : 0.0;
    final measuredText = value.isEmpty && !focused ? emptyAmountLabel : value;
    final painter = TextPainter(
      text: TextSpan(
        text: measuredText,
        style: withLocaleFontFallback(context, style),
      ),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      strutStyle: strutStyle,
    )..layout();
    final currencyPainter = TextPainter(
      text: TextSpan(text: currencySymbol, style: currencyStyle),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final maxInputWidth = showCurrency
        ? availableWidth - _amountElementGap - currencyPainter.width
        : availableWidth;
    final inputWidth =
        (painter.width + (focused ? cursorGap + _amountCaretWidth : 0)).clamp(
          2.0,
          maxInputWidth,
        );

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          key: const ValueKey('payment_link_amount_editor_box'),
          width: inputWidth,
          height: 40,
          child: MergeSemantics(
            child: Semantics(
              label: semanticLabel,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Center(
                    child: SizedBox(
                      width: inputWidth,
                      height: _amountCaretHeight,
                      child: EditableText(
                        key: editorKey,
                        controller: controller,
                        focusNode: focusNode,
                        style: style,
                        strutStyle: strutStyle,
                        cursorColor: cardTextColor,
                        backgroundCursorColor: cardTextColor,
                        selectionColor: cardTextColor.withValues(alpha: 0.25),
                        cursorWidth: _amountCaretWidth,
                        cursorHeight: _amountCaretHeight,
                        cursorRadius: const Radius.circular(AppRadii.full),
                        cursorOpacityAnimates: true,
                        cursorOffset: Offset(cursorGap, 0),
                        mouseCursor: SystemMouseCursors.text,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        textInputAction: TextInputAction.done,
                        inputFormatters: inputFormatters,
                        autocorrect: false,
                        smartDashesType: SmartDashesType.disabled,
                        smartQuotesType: SmartQuotesType.disabled,
                        enableSuggestions: false,
                        maxLines: 1,
                        textScaler: MediaQuery.textScalerOf(context),
                        keyboardAppearance: MediaQuery.platformBrightnessOf(
                          context,
                        ),
                        onChanged: onChanged,
                      ),
                    ),
                  ),
                  if (!focused && value.isEmpty)
                    IgnorePointer(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          emptyAmountLabel,
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          style: style.copyWith(
                            color: cardTextColor.withValues(alpha: 0.55),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (showCurrency && currencySymbol.isNotEmpty) ...[
          const SizedBox(width: _amountElementGap),
          _PaymentLinkCurrencyLabel(
            currencySymbol: currencySymbol,
            cardTextColor: cardTextColor,
          ),
        ],
      ],
    );
  }
}

class _PaymentLinkCurrencyLabel extends StatelessWidget {
  const _PaymentLinkCurrencyLabel({
    required this.currencySymbol,
    required this.cardTextColor,
    this.valueStyle = false,
  });

  final String currencySymbol;
  final Color cardTextColor;
  final bool valueStyle;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('payment_link_amount_currency_box'),
      height: 40,
      child: Align(
        widthFactor: 1,
        alignment: Alignment.centerLeft,
        child: Text(
          currencySymbol,
          maxLines: 1,
          style:
              (valueStyle
                      ? AppTypography.headlineLarge
                      : AppTypography.headlineMedium)
                  .copyWith(color: cardTextColor.withValues(alpha: 0.55)),
        ),
      ),
    );
  }
}

class _PaymentLinkGiftCardBackBackground extends StatelessWidget {
  const _PaymentLinkGiftCardBackBackground({required this.motion});

  final PaymentLinkCardMotionScope? motion;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: context.colors.background.brandCrimsonStrong),
        Image.asset(
          'assets/illustrations/payment_links/payment_link_message_pattern.webp',
          key: const ValueKey('payment_link_message_pattern'),
          fit: BoxFit.cover,
          excludeFromSemantics: true,
        ),
        if (motion case final motion?)
          PaymentLinkCardGlossShine(light: motion.light),
      ],
    );
  }
}

class _PaymentLinkGiftCardBackContent extends StatelessWidget {
  const _PaymentLinkGiftCardBackContent({
    required this.message,
    required this.messageController,
    required this.messageFocusNode,
    required this.messageEditorKey,
    required this.messageInputFormatters,
    required this.onMessageChanged,
    required this.emptyMessageLabel,
    required this.maxMessageLength,
    required this.messageCharacterCount,
    required this.onDeleteMessage,
    required this.semanticLabel,
  });

  final String message;
  final TextEditingController? messageController;
  final FocusNode? messageFocusNode;
  final Key? messageEditorKey;
  final List<TextInputFormatter> messageInputFormatters;
  final ValueChanged<String>? onMessageChanged;
  final String emptyMessageLabel;
  final int maxMessageLength;
  final int? messageCharacterCount;
  final VoidCallback? onDeleteMessage;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cardTextColor = colors.text.homeCard;
    final mobileMessageAction = kAppFormFactor == AppFormFactor.mobile;
    final messageActionBackground = mobileMessageAction
        ? colors.background.ground
        : colors.background.homeCard;
    final messageActionForeground = mobileMessageAction
        ? colors.text.accent
        : cardTextColor;
    final editing = messageController != null && messageFocusNode != null;
    final displayedMessage = editing ? messageController!.text : message;
    final usedCharacterCount = displayedMessage.characters.length.clamp(
      0,
      maxMessageLength,
    );
    final characterCount =
        messageCharacterCount ?? maxMessageLength - usedCharacterCount;

    return Stack(
      children: [
        Positioned.fill(
          left: AppSpacing.lg,
          right: AppSpacing.lg,
          child: editing
              ? _PaymentLinkMessageTextField(
                  editorKey: messageEditorKey,
                  controller: messageController!,
                  focusNode: messageFocusNode!,
                  inputFormatters: messageInputFormatters,
                  onChanged: onMessageChanged,
                  maxMessageLength: maxMessageLength,
                  semanticLabel: semanticLabel,
                  cardTextColor: cardTextColor,
                  hintText: emptyMessageLabel,
                )
              : Center(
                  child: Text(
                    message.isEmpty ? emptyMessageLabel : message,
                    textAlign: TextAlign.center,
                    maxLines: 7,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.bodyMedium.copyWith(
                      color: cardTextColor,
                    ),
                  ),
                ),
        ),
        Positioned(
          left: AppSpacing.sm,
          bottom: AppSpacing.sm,
          child: Text(
            '$characterCount/$maxMessageLength',
            style: AppTypography.labelLarge.copyWith(
              color: cardTextColor.withValues(alpha: 0.5),
            ),
          ),
        ),
        if (onDeleteMessage != null)
          Positioned(
            right: AppSpacing.sm,
            bottom: AppSpacing.sm,
            child: PaymentLinkAction(
              onPressed: onDeleteMessage,
              semanticLabel: context.l10n.paymentLinkDeleteMessageSemantic,
              builder: (context, _, focused) => SizedBox(
                width: 36,
                height: 36,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: messageActionBackground,
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: AppIcon(
                            AppIcons.trash,
                            size: AppIconSize.medium,
                            color: messageActionForeground,
                          ),
                        ),
                      ),
                    ),
                    if (focused)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: colors.state.focusRing,
                                width: 2,
                                strokeAlign: BorderSide.strokeAlignOutside,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _PaymentLinkMessageTextField extends StatelessWidget {
  const _PaymentLinkMessageTextField({
    required this.editorKey,
    required this.controller,
    required this.focusNode,
    required this.inputFormatters,
    required this.onChanged,
    required this.maxMessageLength,
    required this.semanticLabel,
    required this.cardTextColor,
    required this.hintText,
  });

  final Key? editorKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<TextInputFormatter> inputFormatters;
  final ValueChanged<String>? onChanged;
  final int maxMessageLength;
  final String semanticLabel;
  final Color cardTextColor;
  final String hintText;

  @override
  Widget build(BuildContext context) {
    final style = AppTypography.bodyMedium.copyWith(color: cardTextColor);
    return Center(
      child: MergeSemantics(
        child: Semantics(
          label: semanticLabel,
          child: Material(
            type: MaterialType.transparency,
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: TextField(
                key: editorKey,
                controller: controller,
                focusNode: focusNode,
                style: style,
                cursorColor: cardTextColor,
                cursorWidth: 2,
                cursorRadius: const Radius.circular(AppRadii.full),
                cursorOpacityAnimates: true,
                mouseCursor: SystemMouseCursors.text,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                inputFormatters: [
                  ...inputFormatters,
                  LengthLimitingTextInputFormatter(maxMessageLength),
                ],
                minLines: 1,
                maxLines: 7,
                textAlign: TextAlign.center,
                decoration: InputDecoration.collapsed(
                  hintText: focusNode.hasFocus ? null : hintText,
                  hintStyle: style,
                ),
                onChanged: onChanged,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
