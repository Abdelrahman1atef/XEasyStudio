# XEasyStudio

XEasyStudio is a desktop app for preparing Flutter projects and building, signing, installing, and debugging iOS apps with XCross.

## Requirements

- Flutter stable and Dart
- Windows 10/11 or a supported Linux desktop
- XCross CLI, installed separately
- An iPhone and Apple signing credentials for device builds

## Run

```sh
flutter pub get
flutter run -d windows
```

Use `flutter run -d linux` on Linux. In Studio, configure the installed `xcross` executable in Settings.

## Analyze and test

```sh
flutter analyze
flutter test
```

## License

XEasyStudio is licensed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE).
