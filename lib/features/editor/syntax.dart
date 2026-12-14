import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/cmake.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/dos.dart';
import 'package:re_highlight/languages/gradle.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/makefile.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/objectivec.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/properties.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';

import '../../design_system/design_system.dart';

/// Highlight grammars by language id (`languageOf`), spec 044 §3.1.
final Map<String, Mode> _modes = {
  'dart': langDart,
  'yaml': langYaml,
  'json': langJson,
  'swift': langSwift,
  'objectivec': langObjectivec,
  'kotlin': langKotlin,
  'java': langJava,
  'xml': langXml,
  'gradle': langGradle,
  'ruby': langRuby,
  'markdown': langMarkdown,
  'bash': langBash,
  'powershell': langPowershell,
  'dos': langDos,
  'javascript': langJavascript,
  'typescript': langTypescript,
  'css': langCss,
  'cpp': langCpp,
  'cmake': langCmake,
  'properties': langProperties,
  'sql': langSql,
  'makefile': langMakefile,
  'dockerfile': langDockerfile,
};

/// The highlight theme for [language] in the app's syntax palette.
CodeHighlightTheme? highlightThemeFor(
  String language,
  XSyntaxColors s,
  XColors c,
) {
  final mode = _modes[language];
  if (mode == null) return null;
  final keyword = TextStyle(color: s.keyword);
  final type = TextStyle(color: s.type);
  final string = TextStyle(color: s.string);
  final fn = TextStyle(color: s.function);
  final number = TextStyle(color: s.number);
  final comment = TextStyle(color: s.comment, fontStyle: FontStyle.italic);
  final meta = TextStyle(color: c.info);
  return CodeHighlightTheme(
    languages: {language: CodeHighlightThemeMode(mode: mode)},
    theme: {
      'root': TextStyle(color: c.textPrimary),
      'comment': comment,
      'quote': comment,
      'doctag': keyword,
      'keyword': keyword,
      'selector-tag': keyword,
      'literal': keyword,
      'built_in': type,
      'type': type,
      'title.class_': type,
      'class-title': type,
      'title.class_.inherited__': type,
      'title': fn,
      'title.function_': fn,
      'function': fn,
      'string': string,
      'regexp': string,
      'symbol': string,
      'template-variable': string,
      'number': number,
      'meta': meta,
      'meta-string': string,
      'attr': type,
      'attribute': fn,
      'name': keyword,
      'tag': c.textSecondary == c.textPrimary
          ? keyword
          : TextStyle(color: c.textSecondary),
      'variable': TextStyle(color: c.textPrimary),
      'params': TextStyle(color: c.textPrimary),
      'section': fn,
      'bullet': number,
      'link': TextStyle(color: c.info, decoration: TextDecoration.underline),
      'addition': TextStyle(color: c.success),
      'deletion': TextStyle(color: c.error),
      'emphasis': const TextStyle(fontStyle: FontStyle.italic),
      'strong': const TextStyle(fontWeight: FontWeight.w600),
    },
  );
}
