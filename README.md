# XEasyStudio

XEasyStudio is a desktop app for preparing Flutter projects and building, signing, installing, and debugging iOS apps with XCross.

Website: [xeasystudio.vercel.app](https://xeasystudio.vercel.app/)

## XCross CLI

XEasyStudio uses the separately distributed `xcross` command-line program. It launches the CLI as a child process; the CLI executable is not bundled with this repository. Install XCross from its [official installation guide](https://xcross.sh/docs/installation/) or download a release from [the XCross GitHub repository](https://github.com/arxdeus/xcross/releases), then select the installed executable in Studio Settings.

XCross is an independent upstream project maintained at [arxdeus/xcross](https://github.com/arxdeus/xcross). Its source and binary releases are licensed separately under AGPL-3.0. XEasyStudio's own source is also licensed under AGPL-3.0; see [LICENSE](LICENSE).

## Requirements

- Flutter stable and Dart
- Windows 10/11 or a supported Linux desktop
- [XCross CLI](https://xcross.sh/docs/installation/), installed separately
- An iPhone and Apple signing credentials for device builds

## Run

```sh
flutter pub get
flutter run -d windows
```

Use `flutter run -d linux` on Linux. Install the XCross CLI using its official guide, then configure the installed `xcross` executable in Studio Settings.

## Analyze and test

```sh
flutter analyze
flutter test
```

## License

XEasyStudio is licensed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE).
