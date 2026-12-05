import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../core/app_theme.dart';
import '../core/responsive.dart';
import '../core/logout_helper.dart';
import '../repositories/auth_repository.dart';
import '../widgets/screen_header.dart';
import '../widgets/ui_kit.dart';

/// Account tab (embedded inside [MainShell]) — the logged-in user's own
/// session information. Everything shown here is real Supabase Auth
/// session data (email, user id, token expiry), never invented profile
/// fields the backend doesn't have.
class AccountTab extends StatelessWidget {
  const AccountTab({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthRepository>();
    final email = auth.userEmail ?? 'Unknown';
    final initial = email.isNotEmpty ? email[0].toUpperCase() : '?';

    return ListView(
      padding: Responsive.pageInsets(context),
      children: [
        const ScreenHeader(
            eyebrow: 'Your profile', title: 'Account', icon: Icons.badge_outlined),
        const SizedBox(height: AppSpacing.lg),
        AppCard(
          padding: const EdgeInsets.all(AppSpacing.md + 4),
          child: Row(
            children: [
              Container(
                width: 72,
                height: 72,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    colors: [AppTheme.blue, AppTheme.blueDeep],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.blue.withValues(alpha: 0.30),
                      blurRadius: 14,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Text(
                  initial,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 30, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      email,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontSize: 18, fontWeight: FontWeight.w600, color: AppTheme.navy),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Signed in with Supabase Authentication',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Column(
            children: [
              _InfoRow(label: 'Email', value: email, icon: Icons.mail_outline),
              const _RowDivider(),
              // Supabase Auth (this app's only auth provider — see README)
              // has no role/permission system today, so there is no real
              // "role" to show. "Status" is shown instead, and it's true
              // by construction: reaching this screen means the session
              // is active, never a fabricated value.
              const _InfoRow(
                label: 'Status',
                value: 'Active',
                icon: Icons.verified_user_outlined,
                color: AppTheme.success,
                valueColor: AppTheme.success,
              ),
              const _RowDivider(),
              _InfoRow(
                label: 'User ID',
                value: auth.userId ?? '—',
                icon: Icons.badge_outlined,
                copyable: auth.userId != null,
              ),
              if (auth.sessionExpiresAt != null) ...[
                const _RowDivider(),
                _InfoRow(
                  label: 'Session expires',
                  value: DateFormat.yMMMd().add_jm().format(auth.sessionExpiresAt!),
                  icon: Icons.schedule_outlined,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        OutlinedButton.icon(
          onPressed: () => confirmAndLogout(context, auth),
          icon: const Icon(Icons.logout, color: AppTheme.danger),
          label: const Text('Log Out', style: TextStyle(color: AppTheme.danger)),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            side: BorderSide(color: AppTheme.danger.withValues(alpha: 0.55), width: 1.3),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
      ],
    );
  }
}

class _RowDivider extends StatelessWidget {
  const _RowDivider();

  @override
  Widget build(BuildContext context) =>
      const Divider(height: 1, indent: AppSpacing.md, endIndent: AppSpacing.md);
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final Color? valueColor;

  /// Shows a copy button that puts [value] on the clipboard.
  final bool copyable;

  const _InfoRow({
    required this.label,
    required this.value,
    required this.icon,
    this.color = AppTheme.primary,
    this.valueColor,
    this.copyable = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm + 4),
      child: Row(
        children: [
          IconBadge(icon: icon, color: color, size: 44),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 2),
                Text(
                  value,
                  // Long values (an email, a UUID) wrap instead of overflowing.
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontSize: 15, fontWeight: FontWeight.w600, color: valueColor ?? AppTheme.navy),
                ),
              ],
            ),
          ),
          if (copyable)
            IconButton(
              tooltip: 'Copy $label',
              icon: const Icon(Icons.copy_rounded, size: 20, color: AppTheme.textMuted),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: value));
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text('$label copied.')));
              },
            ),
        ],
      ),
    );
  }
}
