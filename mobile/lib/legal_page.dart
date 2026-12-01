import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_text.dart';

const _contactEmail = 'neverlabs4@gmail.com';
typedef UriLauncher = Future<bool> Function(Uri uri);

typedef _LegalSection = ({
  String titleEnglish,
  String titleIndonesian,
  List<String> paragraphsEnglish,
  List<String> paragraphsIndonesian,
});

const _privacySections = <_LegalSection>[
  (
    titleEnglish: 'Private storage',
    titleIndonesian: 'Penyimpanan pribadi',
    paragraphsEnglish: [
      'CheyaVerse is designed to keep your personal content in a private, user-specific database associated with your account. Your content is not intended to be publicly accessible or visible to other users.',
      'Information you choose to provide may include account details, conversations, preferences, and content you submit through app features. Only information needed to provide and maintain those features should be processed.',
    ],
    paragraphsIndonesian: [
      'CheyaVerse dirancang untuk menyimpan konten pribadimu dalam basis data privat khusus akunmu. Kontenmu tidak dimaksudkan untuk diakses publik atau dilihat pengguna lain.',
      'Informasi yang kamu berikan dapat mencakup detail akun, percakapan, preferensi, dan konten yang dikirim melalui fitur aplikasi. Hanya informasi yang diperlukan untuk menyediakan dan memelihara fitur tersebut yang seharusnya diproses.',
    ],
  ),
  (
    titleEnglish: 'Your choices',
    titleIndonesian: 'Pilihanmu',
    paragraphsEnglish: [
      'You remain responsible for protecting access to your device and account. Use the controls provided by the app to manage or remove information where available. You may contact us with questions or requests concerning your privacy.',
      'Some features may rely on services you choose to use. Information necessary to provide those features may be processed by those services under their own privacy practices.',
    ],
    paragraphsIndonesian: [
      'Kamu bertanggung jawab melindungi akses ke perangkat dan akunmu. Gunakan kontrol yang tersedia di aplikasi untuk mengelola atau menghapus informasi. Hubungi kami jika ada pertanyaan atau permintaan terkait privasimu.',
      'Beberapa fitur mungkin bergantung pada layanan yang kamu pilih. Layanan tersebut dapat memproses informasi yang diperlukan sesuai kebijakan privasinya sendiri.',
    ],
  ),
  (
    titleEnglish: 'Security and updates',
    titleIndonesian: 'Keamanan dan pembaruan',
    paragraphsEnglish: [
      'We take reasonable steps to protect personal information. No electronic storage or transmission method can be guaranteed completely secure.',
      'This policy may be updated as CheyaVerse changes. The current version will be made available on this page.',
    ],
    paragraphsIndonesian: [
      'Kami mengambil langkah yang wajar untuk melindungi informasi pribadi. Tidak ada metode penyimpanan atau pengiriman elektronik yang dapat dijamin sepenuhnya aman.',
      'Kebijakan ini dapat diperbarui seiring perubahan CheyaVerse. Versi terbaru akan tersedia di halaman ini.',
    ],
  ),
];

Future<void> launchContactEmail(
  BuildContext context,
  UriLauncher uriLauncher,
) async {
  final uri = Uri(scheme: 'mailto', path: _contactEmail);
  try {
    final launched = await uriLauncher(uri);
    if (!context.mounted || launched) return;
    _showContactError(context);
  } on PlatformException {
    if (context.mounted) _showContactError(context);
  }
}

void _showContactError(BuildContext context) {
  final isId = isIndonesian(context);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          isId
              ? 'Tidak dapat membuka aplikasi email. Kirim email ke neverlabs4@gmail.com.'
              : 'Could not open an email app. Email neverlabs4@gmail.com.',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
}

class LegalPageScreen extends StatelessWidget {
  const LegalPageScreen({super.key, required this.uriLauncher});

  final UriLauncher uriLauncher;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final title = appText(context, 'Privacy Policy', 'Kebijakan Privasi');
    return Scaffold(
      backgroundColor: colors.surfaceContainerLowest,
      appBar: CupertinoNavigationBar(
        backgroundColor: colors.surfaceContainerLowest,
        border: null,
        leading: Transform.translate(
          offset: const Offset(-13, 0),
          child: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Icon(
              CupertinoIcons.back,
              color: Color(0xFF007AFF),
              size: 27,
            ),
          ),
        ),
        middle: Text(
          title,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 32),
        children: [PrivacyPolicyContent(uriLauncher: uriLauncher)],
      ),
    );
  }
}

class PrivacyPolicyContent extends StatelessWidget {
  const PrivacyPolicyContent({super.key, required this.uriLauncher});

  final UriLauncher uriLauncher;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isId = isIndonesian(context);
    void onContact() => launchContactEmail(context, uriLauncher);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _LegalIntroCard(isIndonesian: isId, onContact: onContact),
        const SizedBox(height: 24),
        for (final section in _privacySections) ...[
          _LegalSectionCard(section: section, isIndonesian: isId),
          Divider(height: 1, color: colors.outlineVariant),
        ],
        const SizedBox(height: 20),
        _LegalContactCard(isIndonesian: isId, onContact: onContact),
        const SizedBox(height: 16),
        Text(
          appText(
            context,
            'Effective October 22, 2026',
            'Berlaku sejak 22 Oktober 2026',
          ),
          textAlign: TextAlign.center,
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
        ),
      ],
    );
  }
}

class _LegalIntroCard extends StatelessWidget {
  const _LegalIntroCard({required this.isIndonesian, required this.onContact});

  final bool isIndonesian;
  final VoidCallback onContact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isIndonesian ? 'Privasi kamu penting.' : 'Your privacy matters.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 25,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          isIndonesian
              ? 'Konten pribadimu disimpan secara privat untuk akunmu dan digunakan untuk menyediakan fitur CheyaVerse.'
              : 'Your personal content is intended to remain in private, account-specific storage and is used to provide CheyaVerse features.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 15,
            height: 1.55,
          ),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: onContact,
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(0, 38),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: const Color(0xFF007AFF),
          ),
          child: Text(appText(context, 'Contact support', 'Hubungi dukungan')),
        ),
      ],
    );
  }
}

class _LegalSectionCard extends StatelessWidget {
  const _LegalSectionCard({required this.section, required this.isIndonesian});

  final _LegalSection section;
  final bool isIndonesian;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isIndonesian ? section.titleIndonesian : section.titleEnglish,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          for (final paragraph
              in isIndonesian
                  ? section.paragraphsIndonesian
                  : section.paragraphsEnglish) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                paragraph,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 14,
                  height: 1.6,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _LegalContactCard extends StatelessWidget {
  const _LegalContactCard({
    required this.isIndonesian,
    required this.onContact,
  });

  final bool isIndonesian;
  final VoidCallback onContact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isIndonesian ? 'Ada pertanyaan?' : 'Questions?',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: onContact,
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(0, 38),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: const Color(0xFF007AFF),
          ),
          child: const Text(_contactEmail),
        ),
      ],
    );
  }
}
