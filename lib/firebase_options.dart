// iOS Firebase configuration derived from GoogleService-Info.plist.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      return ios;
    }
    throw UnsupportedError(
      'Firebase is configured only for iOS. Register other platforms before use.',
    );
  }

  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: "AIzaSyAE28lorvJ770Ahkpeir5Uk7P4gY0E-oCI",
    appId: "1:10748796950:ios:21089cb490331e22c99537",
    messagingSenderId: "10748796950",
    projectId: "mateo-tracker",
    storageBucket: "mateo-tracker.firebasestorage.app",
    iosBundleId: "com.example.mateoApp",
  );
}
