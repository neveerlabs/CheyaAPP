import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_text.dart';
import 'legal_page.dart' show UriLauncher, launchContactEmail;

typedef _AboutSection = ({
  String titleEnglish,
  String titleIndonesian,
  List<String> paragraphsEnglish,
  List<String> paragraphsIndonesian,
});

const _aboutSections = <_AboutSection>[
  (
    titleEnglish: 'A space for your conversations',
    titleIndonesian: 'Ruang untuk percakapanmu',
    paragraphsEnglish: [
      'CheyaVerse brings your conversations and shared media together in a simple, personal chat experience.',
      'The app includes photo and video previews, file attachments, and camera capture, with controls designed for mobile use.',
    ],
    paragraphsIndonesian: [
      'CheyaVerse menyatukan percakapan dan media yang kamu bagikan dalam pengalaman chat yang sederhana dan personal.',
      'Aplikasi ini menyediakan pratinjau foto dan video, lampiran file, serta pengambilan foto dengan kontrol yang dirancang untuk perangkat seluler.',
    ],
  ),
  (
    titleEnglish: 'Made to feel like yours',
    titleIndonesian: 'Dibuat agar terasa milikmu',
    paragraphsEnglish: [
      'Choose English or Bahasa Indonesia, switch between light and dark appearance, and save a personal display name on your device.',
      'Use your device PIN or available fingerprint authentication to protect access to the app.',
    ],
    paragraphsIndonesian: [
      'Pilih Bahasa Inggris atau Bahasa Indonesia, gunakan tampilan terang atau gelap, dan simpan nama profil pribadi di perangkatmu.',
      'Gunakan PIN perangkat atau autentikasi sidik jari yang tersedia untuk melindungi akses ke aplikasi.',
    ],
  ),
];

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.uriLauncher});

  final UriLauncher uriLauncher;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isId = isIndonesian(context);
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
          appText(context, 'About', 'Tentang'),
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 32),
        children: [
          Text(
            'CheyaVerse',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 25,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.6,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            appText(
              context,
              'A personal space for conversations, photos, videos, and the moments you choose to share.',
              'Ruang personal untuk percakapan, foto, video, dan momen yang ingin kamu bagikan.',
            ),
            style: TextStyle(
              color: colors.onSurfaceVariant,
              fontSize: 15,
              height: 1.55,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            appText(context, 'Version 1.0.0', 'Versi 1.0.0'),
            style: const TextStyle(
              color: Color(0xFF007AFF),
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 24),
          for (final section in _aboutSections) ...[
            _AboutSectionContent(section: section, isIndonesian: isId),
            Divider(height: 1, color: colors.outlineVariant),
          ],
          const SizedBox(height: 20),
          _AboutContactSection(
            isIndonesian: isId,
            onContact: () => launchContactEmail(context, uriLauncher),
          ),
          const SizedBox(height: 16),
          Text(
            appText(
              context,
              'Made with care by Neverlabs',
              'Dibuat dengan sepenuh hati oleh Neverlabs',
            ),
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _AboutSectionContent extends StatelessWidget {
  const _AboutSectionContent({
    required this.section,
    required this.isIndonesian,
  });

  final _AboutSection section;
  final bool isIndonesian;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final paragraphs = isIndonesian
        ? section.paragraphsIndonesian
        : section.paragraphsEnglish;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isIndonesian ? section.titleIndonesian : section.titleEnglish,
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          for (final paragraph in paragraphs)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                paragraph,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 14,
                  height: 1.6,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AboutContactSection extends StatelessWidget {
  const _AboutContactSection({
    required this.isIndonesian,
    required this.onContact,
  });

  final bool isIndonesian;
  final VoidCallback onContact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isIndonesian ? 'Ada pertanyaan?' : 'Questions?',
          style: TextStyle(
            color: colors.onSurface,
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
          child: const Text('neverlabs4@gmail.com'),
        ),
      ],
    );
  }
}
