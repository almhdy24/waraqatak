import 'package:flutter/material.dart';
import 'app_design_tokens.dart';

/// Standard metric KPI card used across HomeScreen, ReportsScreen,
/// and financial summary sections.
class AppMetricCard extends StatelessWidget {
  final String title;
  final String value;
  final String? subtitle;
  final IconData icon;
  final Color? color;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool compact;

  const AppMetricCard({
    super.key,
    required this.title,
    required this.value,
    this.subtitle,
    required this.icon,
    this.color,
    this.onTap,
    this.trailing,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accentColor = color ?? cs.primary;
    final iconBgColor = isDark
        ? accentColor.withValues(alpha: 0.18)
        : accentColor.withValues(alpha: 0.10);

    final cardContent = Padding(
      padding: EdgeInsets.all(
        compact ? AppDesignTokens.space12 : AppDesignTokens.space16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(AppDesignTokens.space8),
                decoration: BoxDecoration(
                  color: iconBgColor,
                  borderRadius: AppDesignTokens.br8,
                ),
                child: Icon(icon, size: compact ? 18 : 22, color: accentColor),
              ),
              const SizedBox(width: AppDesignTokens.space12),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          SizedBox(
            height: compact ? AppDesignTokens.space8 : AppDesignTokens.space12,
          ),
          // UX-1 X-02: a money value is never cut with an ellipsis.
          AppFittedValue(
            value,
            style:
                (compact
                        ? theme.textTheme.titleMedium
                        : theme.textTheme.headlineSmall)
                    ?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: cs.onSurface,
                      letterSpacing: -0.2,
                    ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: AppDesignTokens.space4),
            Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: AppDesignTokens.br16,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
        boxShadow: AppDesignTokens.softShadow(context),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: AppDesignTokens.br16,
        child: onTap != null
            ? InkWell(
                borderRadius: AppDesignTokens.br16,
                onTap: onTap,
                child: cardContent,
              )
            : cardContent,
      ),
    );
  }
}

/// Shows [value] whole: on one line when it fits; scaled down to at most
/// [minScale] when that is enough; otherwise wrapped at its spaces (e.g.
/// the number on one line, the currency on the next). A single word wider
/// than the card is scaled down further rather than split or cut.
class AppFittedValue extends StatelessWidget {
  const AppFittedValue(
    this.value, {
    super.key,
    this.style,
    this.minScale = 0.75,
  });

  final String value;
  final TextStyle? style;
  final double minScale;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final direction = Directionality.of(context);
        final scaler = MediaQuery.textScalerOf(context);
        final effective = DefaultTextStyle.of(context).style.merge(style);
        double widthOf(String text) {
          final tp = TextPainter(
            text: TextSpan(text: text, style: effective),
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final w = tp.width;
          tp.dispose();
          return w;
        }

        final max = constraints.maxWidth;
        final oneLine = Text(value, style: style, maxLines: 1, softWrap: false);
        final full = widthOf(value);
        if (!max.isFinite || full <= max) return oneLine;
        final longestWord = value
            .split(' ')
            .map(widthOf)
            .fold<double>(0, (a, b) => b > a ? b : a);
        if (max / full >= minScale || longestWord > max) {
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: oneLine,
          );
        }
        return Text(value, style: style, softWrap: true);
      },
    );
  }
}
