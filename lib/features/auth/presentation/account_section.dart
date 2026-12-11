import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../../sync/data/e2ee_service.dart';
import '../../sync/domain/sync_binding.dart';
import '../../sync/presentation/e2ee_passphrase_dialog.dart';
import '../../sync/presentation/sync_binding_controller.dart';
import '../domain/auth_identity.dart';
import '../domain/supabase_config.dart';
import 'auth_controller.dart';

class AccountSection extends StatelessWidget {
  const AccountSection({
    super.key,
    this.controller,
    this.e2ee,
    this.binding,
    this.configIssue,
    this.onResetMediaQuarantine,
  });

  final AuthController? controller;

  /// The signed-in account's end-to-end encryption key, when Supabase is
  /// configured: the card shows whether this device holds it and offers
  /// the passphrase flow, LOCK and FORGET KEY. Null hides the whole block.
  final E2eeService? e2ee;

  /// Which account this device's library is bound to (#206), with the
  /// upload and unbind actions. Null hides the block.
  final SyncBindingController? binding;

  /// Why the build's Supabase values were refused, for tests. Null reads
  /// `SupabaseConfig.environmentIssue()`, which is a compile-time constant.
  final String? configIssue;

  /// Forgets the media this device could not decrypt (#528), answering how
  /// many objects the next sync will try again. Null hides the row.
  final Future<int> Function()? onResetMediaQuarantine;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(title: 'SUPABASE ACCOUNT'),
        const SizedBox(height: 12),
        if (controller case final AuthController auth)
          AnimatedBuilder(
            animation: auth,
            builder: (BuildContext context, Widget? _) => _AccountCard(
              auth,
              e2ee: e2ee,
              binding: binding,
              onResetMediaQuarantine: onResetMediaQuarantine,
            ),
          )
        else
          _UnavailableCard(
            issue: configIssue ?? SupabaseConfig.environmentIssue(),
          ),
      ],
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard(
    this.controller, {
    this.e2ee,
    this.binding,
    this.onResetMediaQuarantine,
  });

  final AuthController controller;
  final E2eeService? e2ee;
  final SyncBindingController? binding;
  final Future<int> Function()? onResetMediaQuarantine;

  @override
  Widget build(BuildContext context) {
    final AuthIdentity? identity = controller.identity;
    return ConsoleCard(
      // The primary cloud block once signed in — same accent-on-active
      // treatment the Capture & AI tab's transcription card uses, so the two
      // "this is the thing that matters" cards read the same way.
      accent: identity == null ? Console.border : Console.accent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (identity == null) ...<Widget>[
            InfoRow(
              label: 'STATUS',
              value: 'SIGNED OUT',
              valueColor: Console.amber,
            ),
            const SizedBox(height: 8),
            Text(
              'Sign in with the Google account that will own this library. '
              'Local capture remains available while signed out.',
              style: ConsoleText.body.copyWith(color: Console.mutedSoft),
            ),
          ] else ...<Widget>[
            InfoRow(
              label: 'STATUS',
              value: 'SIGNED IN',
              valueColor: Console.green,
            ),
            InfoRow(label: 'ACCOUNT', value: identity.email),
            InfoRow(label: 'OWNER ID', value: identity.id, monospace: true),
            if (binding case final SyncBindingController binding)
              ListenableBuilder(
                listenable: binding,
                builder: (BuildContext context, Widget? _) =>
                    _LibraryRows(binding: binding, identity: identity),
              ),
            if (e2ee case final E2eeService e2ee)
              ListenableBuilder(
                listenable: e2ee,
                builder: (BuildContext context, Widget? _) =>
                    _EncryptionRows(e2ee: e2ee, ownerId: identity.id),
              ),
            if (onResetMediaQuarantine case final Future<int> Function() reset)
              _QuarantineRow(onReset: reset),
          ],
          if (controller.error case final String error) ...<Widget>[
            const SizedBox(height: 10),
            ErrorBanner(message: error),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: identity == null
                ? FilledButton.icon(
                    onPressed: controller.isBusy
                        ? null
                        : controller.signInWithGoogle,
                    icon: const Icon(Icons.login_rounded, size: 17),
                    label: Text(
                      controller.isBusy
                          ? 'OPENING GOOGLE…'
                          : 'CONTINUE WITH GOOGLE',
                    ),
                  )
                : TextButton.icon(
                    onPressed: controller.isBusy ? null : controller.signOut,
                    icon: const Icon(Icons.logout_rounded, size: 17),
                    label: Text(
                      controller.isBusy ? 'SIGNING OUT…' : 'SIGN OUT',
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// ENCRYPTION row plus its actions. Set-up and unlock open the same dialog
/// the Queue's banner does; LOCK drops the key from memory for this session;
/// FORGET KEY removes it from this device's keyring as well, after a
/// confirmation that says the passphrase is the only way back in.
class _EncryptionRows extends StatelessWidget {
  _EncryptionRows({required this.e2ee, required this.ownerId});

  final E2eeService e2ee;
  final String ownerId;

  static const String forgetWarning =
      'The encryption key is removed from this device only. Cloud sync stays '
      'paused until you unlock again with your passphrase; without it, the '
      'encrypted notes and recordings cannot be read on this device.';

  @override
  Widget build(BuildContext context) {
    final bool settled = e2ee.hasIdentity && !e2ee.isRestoring;
    final (String value, Color color) = switch (e2ee) {
      E2eeService(isUnlocked: true) => ('END-TO-END, UNLOCKED', Console.green),
      _ when !settled => ('CHECKING…', Console.muted),
      E2eeService(isLocked: true, keyOnServer: null) => (
        'LOCKED, SERVER NOT REACHED',
        Console.red,
      ),
      E2eeService(isLocked: true) => ('LOCKED ON THIS DEVICE', Console.red),
      E2eeService(isPlaintextUnconfirmed: true) => (
        'NOT SET UP, SYNC PAUSED',
        Console.red,
      ),
      _ => ('NOT SET UP', Console.red),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InfoRow(label: 'ENCRYPTION', value: value, valueColor: color),
        if (settled)
          Wrap(
            spacing: 4,
            children: <Widget>[
              if (e2ee.isUnlocked)
                TextButton.icon(
                  onPressed: e2ee.lock,
                  icon: const Icon(Icons.lock_outline_rounded, size: 16),
                  label: const Text('LOCK'),
                )
              else
                TextButton.icon(
                  onPressed: () => showE2eePassphraseDialog(context, e2ee),
                  icon: Icon(
                    e2ee.isLocked
                        ? Icons.lock_open_rounded
                        : Icons.enhanced_encryption_rounded,
                    size: 16,
                  ),
                  label: Text(e2ee.isLocked ? 'UNLOCK' : 'SET UP ENCRYPTION'),
                ),
              if (e2ee.isUnlocked || e2ee.keyOnServer == true)
                TextButton.icon(
                  onPressed: () => _forget(context),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('FORGET KEY'),
                  style: TextButton.styleFrom(foregroundColor: Console.red),
                ),
            ],
          ),
      ],
    );
  }

  Future<void> _forget(BuildContext context) async {
    final bool confirmed = await confirmDestructive(
      context,
      title: 'Forget the encryption key on this device?',
      message: forgetWarning,
      confirmLabel: 'FORGET KEY',
    );
    if (!confirmed) return;
    try {
      await e2ee.forgetKey(userId: ownerId);
    } catch (_) {
      // `forgetKey` locks before it touches the keyring, so the device is
      // locked either way; a keyring that refuses the delete is the next
      // launch's problem, and this card has no error slot of its own.
    }
  }
}

/// QUARANTINE row (#528): media this device could not decrypt is skipped
/// by every later sync until the key or the file changes. RESET makes the
/// next sync try each one again; it never touches the objects themselves.
class _QuarantineRow extends StatefulWidget {
  _QuarantineRow({required this.onReset});

  final Future<int> Function() onReset;

  @override
  State<_QuarantineRow> createState() => _QuarantineRowState();
}

class _QuarantineRowState extends State<_QuarantineRow> {
  String _status = 'undecryptable files are skipped';
  bool _busy = false;

  Future<void> _reset() async {
    setState(() => _busy = true);
    String status;
    try {
      final int cleared = await widget.onReset();
      status = cleared == 0
          ? 'nothing quarantined'
          : '$cleared file${cleared == 1 ? '' : 's'} retried on the next sync';
    } catch (_) {
      status = 'reset failed';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = status;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InfoRow(label: 'QUARANTINE', value: _status),
        TextButton.icon(
          onPressed: _busy ? null : _reset,
          icon: const Icon(Icons.restart_alt_rounded, size: 16),
          label: const Text('RESET QUARANTINE'),
        ),
      ],
    );
  }
}

/// LIBRARY row (#206): which account this device's library syncs with.
/// UPLOAD THIS LIBRARY binds an unbound device to the signed-in account;
/// UNBIND THIS DEVICE forgets the binding and the sync ledger. Both ask
/// first, and neither touches a local capture.
class _LibraryRows extends StatelessWidget {
  _LibraryRows({required this.binding, required this.identity});

  final SyncBindingController binding;
  final AuthIdentity identity;

  static const String unbindWarning =
      'This device forgets which account its library syncs with, and what it '
      'has already pushed and pulled. Recordings, projects, clipboard items '
      'and files stay on this device. The next sync asks which account to '
      'upload the library to.';

  @override
  Widget build(BuildContext context) {
    final SyncBindingState state = binding.state;
    final (String value, Color color) = switch (state.status) {
      SyncBindingStatus.bound => ('BOUND TO THIS ACCOUNT', Console.green),
      SyncBindingStatus.unbound => ('NOT BOUND', Console.amber),
      SyncBindingStatus.awaitingConfirmation => (
        'NOT BOUND, SYNC PAUSED',
        Console.red,
      ),
      SyncBindingStatus.mismatch => (
        'BOUND TO ${state.boundEmail?.isNotEmpty == true ? state.boundEmail : 'ANOTHER ACCOUNT'}, SYNC PAUSED',
        Console.red,
      ),
      SyncBindingStatus.unreadable => (
        'BINDING UNREADABLE, SYNC PAUSED',
        Console.red,
      ),
      SyncBindingStatus.signedOut => ('CHECKING…', Console.muted),
    };
    final bool canUpload =
        state.status == SyncBindingStatus.unbound ||
        state.status == SyncBindingStatus.awaitingConfirmation;
    final bool canUnbind =
        state.status == SyncBindingStatus.bound ||
        state.status == SyncBindingStatus.mismatch ||
        state.status == SyncBindingStatus.unreadable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InfoRow(label: 'LIBRARY', value: value, valueColor: color),
        if (canUpload || canUnbind)
          Wrap(
            spacing: 4,
            children: <Widget>[
              if (canUpload)
                TextButton.icon(
                  onPressed: () => _upload(context),
                  icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                  label: const Text('UPLOAD THIS LIBRARY'),
                ),
              if (canUnbind)
                TextButton.icon(
                  onPressed: () => _unbind(context),
                  icon: const Icon(Icons.link_off_rounded, size: 16),
                  label: const Text('UNBIND THIS DEVICE'),
                  style: TextButton.styleFrom(foregroundColor: Console.red),
                ),
            ],
          ),
      ],
    );
  }

  Future<void> _upload(BuildContext context) async {
    final bool confirmed = await confirmDestructive(
      context,
      title: 'Upload this library to ${identity.email}?',
      message:
          "Every capture, project and revision on this device will sync to "
          '${identity.email}, and this device will only sync with that '
          'account from now on.',
      confirmLabel: 'UPLOAD THIS LIBRARY',
    );
    if (!confirmed) return;
    await binding.confirmUpload();
  }

  Future<void> _unbind(BuildContext context) async {
    final bool confirmed = await confirmDestructive(
      context,
      title: 'Unbind this device?',
      message: unbindWarning,
      confirmLabel: 'UNBIND THIS DEVICE',
    );
    if (!confirmed) return;
    await binding.unbind();
  }
}

class _UnavailableCard extends StatelessWidget {
  _UnavailableCard({this.issue});

  final String? issue;

  @override
  Widget build(BuildContext context) {
    return ConsoleCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InfoRow(
            label: 'STATUS',
            value: 'CLOUD ACCOUNT UNAVAILABLE',
            valueColor: Console.muted,
          ),
          const SizedBox(height: 8),
          Text(
            'This build has no valid Supabase public configuration. '
            'Local capture remains available.',
            style: ConsoleText.body.copyWith(color: Console.mutedSoft),
          ),
          if (issue case final String reason) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              'Refused: $reason',
              style: ConsoleText.body.copyWith(color: Console.amber),
            ),
          ],
        ],
      ),
    );
  }
}
