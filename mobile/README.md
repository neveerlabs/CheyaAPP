# CheyaVerse Android

This is the separate Flutter application. A cold launch requests fingerprint authentication first.
Cancel the Android prompt to enter the local PIN `221208`; the PIN is submitted automatically when
all six digits are entered. The PIN page also offers a fingerprint button after the keypad appears.
A successful check opens the room chat. Returning to the chat during the same app session does not
ask for authentication again.

The PIN is hardcoded in the app as requested. It is not secure: anyone with the APK may be able to
extract or bypass it. Do not use this PIN as protection for sensitive data. Text chat history is
stored in a local SQLite database. Gemini API keys are stored with Android encrypted storage.
Successful text conversations are sent directly from the app to Google Gemini; no Cheya chat
backend, prompt, or RAG is used. Failed messages and unsaved replies remain in memory and disappear
when the app is closed. Settings > Data can delete all locally stored messages.

Gemini API keys are encrypted locally and can be added in multiples. If one key fails, the app
tries the next configured key before reporting an error.

Voice notes are recorded as AAC-LC/M4A and sent directly to Gemini as `audio/mp4`, together with
the previous saved conversation. Gemini returns both the recognized speech and its reply. The
recognized speech is saved as a `voice_note` message; the audio itself stays in a temporary
app-cache file and is never stored in SQLite. While the app remains open, that audio can be
played. After an app restart, the old message appears as a non-playable skeleton while its
transcript remains in the conversation history. Cancelling a recording discards its temporary
file. Media and file attachments are not sent to Gemini.

## Requirements

- Flutter stable and Dart from the Flutter SDK
- Android SDK and Android platform tools
- JDK 17 or newer, compatible with the Android Gradle Plugin

## Run and validate

From this directory:

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

The mobile app does not use push notifications or Google/GitHub sign-in. No Supabase project or
Cheya server configuration is required for this milestone. Add one or more Gemini API keys in
Settings > Configure to enable AI replies.
