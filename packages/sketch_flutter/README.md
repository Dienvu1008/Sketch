# sketch_flutter

Flutter renderer, pointer adapter and PNG export for `sketch_engine`. See docs/sketch in the repository.

## Localization

Every user-facing string comes from `SketchLocalizations`. Without a delegate the widgets use English (`SketchLocalizationsEn`). A host supplies its own translations:

```dart
class MyAdapter extends SketchLocalizationsEn {
  const MyAdapter();
  @override
  String get undo => 'Hoàn tác';
  // Members not overridden stay in English.
}

MaterialApp(
  localizationsDelegates: [SketchLocalizationsDelegate((locale) => const MyAdapter()), ...],
);
```

Engine errors and notices reach the UI as typed codes with structured details (`RejectionCode`, `ImportRefusal`, `AssetProblemCodes`, `EditorNoticeCode`). `SketchLocalizations.notice` turns an `EditorNotice` into text.
