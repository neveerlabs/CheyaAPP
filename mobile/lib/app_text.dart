import 'package:flutter/widgets.dart';

bool isIndonesian(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'id';

String appText(BuildContext context, String english, String indonesian) =>
    isIndonesian(context) ? indonesian : english;
