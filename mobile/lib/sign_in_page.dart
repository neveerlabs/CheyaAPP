import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart'
    show LocalAuthentication, LocalAuthException;
import 'package:local_auth_android/local_auth_android.dart'
    show AndroidAuthMessages;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'app_text.dart';

const _authBlue = Color(0xFF438CAF);

typedef AccessCodeVerifier = Future<void> Function(String code);
typedef BiometricAvailabilityChecker = Future<bool> Function();
typedef BiometricAuthenticator = Future<bool> Function();

Future<bool> deviceHasBiometrics() async {
  final auth = LocalAuthentication();
  return await auth.isDeviceSupported() &&
      await auth.canCheckBiometrics &&
      (await auth.getAvailableBiometrics()).isNotEmpty;
}

Future<bool> authenticateWithBiometrics() {
  return LocalAuthentication().authenticate(
    localizedReason: ' ',
    biometricOnly: true,
    persistAcrossBackgrounding: true,
    authMessages: const [
      AndroidAuthMessages(
        signInTitle: 'Unlock to use Cheya',
        signInHint: '',
        cancelButton: 'Use PIN',
      ),
    ],
  );
}

class SignInPage extends StatefulWidget {
  const SignInPage({
    super.key,
    required this.verifyAccessCode,
    required this.onPinAccepted,
    this.isBiometricsAvailable = deviceHasBiometrics,
    this.authenticateBiometrics = authenticateWithBiometrics,
  });

  final AccessCodeVerifier verifyAccessCode;
  final VoidCallback onPinAccepted;
  final BiometricAvailabilityChecker isBiometricsAvailable;
  final BiometricAuthenticator authenticateBiometrics;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  String _code = '';
  bool _isVerifyingCode = false;
  bool _showPinEntry = false;
  bool _biometricsAvailable = false;
  String? _errorMessage;
  OverlayEntry? _pinErrorEntry;
  Timer? _pinErrorTimer;

  @override
  void initState() {
    super.initState();
    _checkBiometrics();
  }

  Future<void> _checkBiometrics() async {
    try {
      final available = await widget.isBiometricsAvailable();
      if (!mounted) return;
      if (available) {
        setState(() {
          _biometricsAvailable = true;
          _isVerifyingCode = true;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_verifyBiometrics());
        });
      } else {
        setState(() => _showPinEntry = true);
      }
    } on LocalAuthException catch (error) {
      if (mounted) {
        setState(() {
          _showPinEntry = true;
          _errorMessage = _biometricError(error);
        });
      }
    } on PlatformException {
      if (mounted) {
        setState(() {
          _showPinEntry = true;
          _errorMessage = appText(
            context,
            'Fingerprint authentication is unavailable.',
            'Autentikasi sidik jari tidak tersedia.',
          );
        });
      }
    }
  }

  Future<void> _verifyCode() async {
    if (_code.length != 6 || _isVerifyingCode) return;
    setState(() {
      _isVerifyingCode = true;
      _errorMessage = null;
    });
    try {
      await widget.verifyAccessCode(_code);
      if (!mounted) return;
      widget.onPinAccepted();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _code = '';
        _errorMessage = null;
        _isVerifyingCode = false;
      });
      final message = error.toString().replaceFirst('Exception: ', '');
      _showPinError(
        message == 'Incorrect access PIN.'
            ? appText(context, message, 'PIN akses salah.')
            : message,
      );
    }
  }

  void _showPinError(String message) {
    final theme = TextStyle(
      color: Theme.of(context).colorScheme.onSurface,
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );
    final painter = TextPainter(
      text: TextSpan(text: message, style: theme),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final toastWidth = (painter.width + 30).clamp(
      120.0,
      (screenWidth - 40).clamp(120.0, 280.0),
    );
    _hidePinError();
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        left: 0,
        right: 0,
        bottom: MediaQuery.paddingOf(context).bottom + 24,
        child: IgnorePointer(
          child: Center(
            child: Material(
              key: const ValueKey('pin-error-toast'),
              color: Theme.of(context).colorScheme.surface,
              elevation: 3,
              shape: StadiumBorder(
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              child: SizedBox(
                width: toastWidth,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 8,
                  ),
                  child: Text(
                    message,
                    maxLines: 1,
                    softWrap: false,
                    textAlign: TextAlign.center,
                    style: theme,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    _pinErrorEntry = entry;
    Overlay.of(context).insert(entry);
    _pinErrorTimer = Timer(const Duration(seconds: 2), _hidePinError);
  }

  void _hidePinError() {
    _pinErrorTimer?.cancel();
    _pinErrorTimer = null;
    final entry = _pinErrorEntry;
    _pinErrorEntry = null;
    entry?.remove();
    entry?.dispose();
  }

  Future<void> _verifyBiometrics() async {
    if (_isVerifyingCode && !_biometricsAvailable) return;
    setState(() {
      _isVerifyingCode = true;
      _errorMessage = null;
    });
    try {
      final authenticated = await widget.authenticateBiometrics();
      if (!mounted) return;
      if (authenticated) {
        widget.onPinAccepted();
      } else {
        setState(() => _showPinEntry = true);
      }
    } on LocalAuthException catch (error) {
      if (mounted && error.code.name != 'userCanceled') {
        setState(() {
          _showPinEntry = true;
          _errorMessage = _biometricError(error);
        });
      } else if (mounted) {
        setState(() => _showPinEntry = true);
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _showPinEntry = true;
          _errorMessage =
              error.message ??
              appText(
                context,
                'Fingerprint authentication is unavailable.',
                'Autentikasi sidik jari tidak tersedia.',
              );
        });
      }
    } finally {
      if (mounted) setState(() => _isVerifyingCode = false);
    }
  }

  String _biometricError(LocalAuthException error) {
    final description = error.description;
    if (description != null && description.isNotEmpty) return description;
    return switch (error.code.name) {
      'noBiometricsEnrolled' => appText(
        context,
        'Set up a fingerprint in your device settings first.',
        'Daftarkan sidik jari terlebih dahulu di pengaturan perangkat.',
      ),
      'noBiometricHardware' => appText(
        context,
        'This device does not support fingerprint authentication.',
        'Perangkat ini tidak mendukung autentikasi sidik jari.',
      ),
      'temporaryLockout' || 'biometricLockout' => appText(
        context,
        'Fingerprint is temporarily locked. Try again later.',
        'Sidik jari dikunci sementara. Coba lagi nanti.',
      ),
      'userCanceled' => appText(
        context,
        'Fingerprint verification was cancelled.',
        'Verifikasi sidik jari dibatalkan.',
      ),
      _ => appText(
        context,
        'Fingerprint authentication is unavailable.',
        'Autentikasi sidik jari tidak tersedia.',
      ),
    };
  }

  void _appendDigit(String digit) {
    if (_isVerifyingCode || _code.length == 6) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _code += digit;
      _errorMessage = null;
    });
    if (_code.length == 6) unawaited(_verifyCode());
  }

  void _removeDigit() {
    if (_isVerifyingCode || _code.isEmpty) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _code = _code.substring(0, _code.length - 1);
      _errorMessage = null;
    });
  }

  @override
  void dispose() {
    _hidePinError();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isId = isIndonesian(context);
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: colors.surface,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipOval(
                      child: Image.asset(
                        'assets/cheya.jpg',
                        key: const ValueKey('pin-page-logo'),
                        width: 84,
                        height: 84,
                        fit: BoxFit.cover,
                        semanticLabel: 'CheyaVerse avatar',
                      ),
                    ),
                    const SizedBox(height: 22),
                    Text(
                      _showPinEntry
                          ? isId
                                ? 'Masukkan PIN'
                                : 'Enter your PIN'
                          : isId
                          ? 'Autentikasi diperlukan'
                          : 'Authentication required',
                      key: const ValueKey('pin-page-title'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.6,
                      ),
                    ),
                    if (_showPinEntry) ...[
                      const SizedBox(height: 9),
                      Text(
                        isId
                            ? 'Masukkan PIN enam digit untuk membuka chat.'
                            : 'Enter your six-digit PIN to open your chat.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 15,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 26),
                      _PinCodeDisplay(codeLength: _code.length),
                      const SizedBox(height: 22),
                      _NumberPad(
                        enabled: !_isVerifyingCode,
                        onDigit: _appendDigit,
                        onDelete: _removeDigit,
                      ),
                      if (_biometricsAvailable) ...[
                        const SizedBox(height: 12),
                        TextButton.icon(
                          key: const ValueKey('pin-fingerprint-button'),
                          onPressed: _isVerifyingCode
                              ? null
                              : () => unawaited(_verifyBiometrics()),
                          icon: const Icon(LucideIcons.fingerprint, size: 20),
                          label: Text(
                            _isVerifyingCode
                                ? (isId ? 'Memeriksa…' : 'Checking…')
                                : (isId
                                      ? 'Gunakan sidik jari'
                                      : 'Use fingerprint'),
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: _authBlue,
                            textStyle: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ] else if (_isVerifyingCode) ...[
                      const SizedBox(height: 28),
                      const SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ],
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 14),
                      Text(
                        _errorMessage!,
                        key: const ValueKey('pin-error-message'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFFB5443D),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PinCodeDisplay extends StatelessWidget {
  const _PinCodeDisplay({required this.codeLength});

  final int codeLength;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      key: const ValueKey('pin-code-display'),
      label: appText(context, 'Six-digit access PIN', 'PIN akses enam digit'),
      child: SizedBox(
        height: 58,
        child: Row(
          children: [
            for (var index = 0; index < 6; index++) ...[
              if (index > 0) const SizedBox(width: 8),
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: index == codeLength
                          ? _authBlue
                          : colors.outlineVariant,
                      width: index == codeLength ? 1.6 : 1,
                    ),
                  ),
                  child: codeLength > index
                      ? Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.onSurface,
                              shape: BoxShape.circle,
                            ),
                            child: const SizedBox.square(dimension: 9),
                          ),
                        )
                      : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NumberPad extends StatelessWidget {
  const _NumberPad({
    required this.enabled,
    required this.onDigit,
    required this.onDelete,
  });

  final bool enabled;
  final ValueChanged<String> onDigit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 300,
      child: Column(
        children: [
          for (var row = 0; row < 3; row++)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (var column = 1; column <= 3; column++)
                  _DigitButton(
                    digit: '${row * 3 + column}',
                    enabled: enabled,
                    onTap: onDigit,
                  ),
              ],
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              const SizedBox.square(dimension: 68),
              _DigitButton(digit: '0', enabled: enabled, onTap: onDigit),
              SizedBox.square(
                dimension: 68,
                child: IconButton(
                  key: const ValueKey('pin-delete-button'),
                  onPressed: enabled ? onDelete : null,
                  icon: const Icon(LucideIcons.delete, size: 23),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DigitButton extends StatelessWidget {
  const _DigitButton({
    required this.digit,
    required this.enabled,
    required this.onTap,
  });

  final String digit;
  final bool enabled;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final foregroundColor = Theme.of(context).colorScheme.onSurface;
    void activate() => onTap(digit);

    return SizedBox.square(
      dimension: 68,
      child: Semantics(
        key: ValueKey('pin-digit-$digit'),
        button: true,
        label: digit,
        enabled: enabled,
        onTap: enabled ? activate : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? activate : null,
          child: Center(
            child: Text(
              digit,
              style: TextStyle(
                color: foregroundColor,
                fontSize: 24,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
