import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../product.dart';
import 'terminal_session.dart';

/// How Studio starts a shell: the profile's program with Studio's prompt,
/// command markers, typing colours, suggestions and aliases added. The
/// user's own profile files are read as usual and never changed.
class ShellLaunch {
  const ShellLaunch(
    this.executable,
    this.arguments, {
    this.environment = const {},
  });

  final String executable;
  final List<String> arguments;

  /// Added to the shell's environment.
  final Map<String, String> environment;
}

enum ShellKind { powershell, cmd, bash, other }

ShellKind shellKind(ShellProfile profile) {
  final name = p.basename(profile.executable.replaceAll('\\', '/'));
  return switch (name.toLowerCase()) {
    'powershell.exe' ||
    'powershell' ||
    'pwsh.exe' ||
    'pwsh' => ShellKind.powershell,
    'cmd.exe' || 'cmd' => ShellKind.cmd,
    'bash.exe' || 'bash' => ShellKind.bash,
    _ => ShellKind.other,
  };
}

/// Marks every Studio shell (scripts and tools can check it).
final studioShellEnvironment = {
  'TERM_PROGRAM': productName.replaceAll(' ', ''),
};

/// [profile] started with Studio's shell setup; `null` when the shell is
/// not one Studio knows (it then starts plain). [scriptDirectory] holds the
/// files bash and cmd need (PowerShell takes its setup on the command line).
ShellLaunch? integrateShell(
  ShellProfile profile, {
  required String scriptDirectory,
}) {
  switch (shellKind(profile)) {
    case ShellKind.powershell:
      return ShellLaunch(profile.executable, [
        '-NoLogo',
        '-NoExit',
        // The setup is ASCII base64, so it survives flutter_pty's unquoted,
        // byte-per-character command line; and an encoded command is not
        // subject to the script execution policy.
        '-EncodedCommand',
        encodePowerShell(powershellIntegration),
      ], environment: studioShellEnvironment);
    case ShellKind.bash:
      final rc = _writeScript(
        scriptDirectory,
        'studio-bashrc.sh',
        bashIntegration,
      );
      if (rc == null) return null;
      return ShellLaunch(profile.executable, [
        '--rcfile',
        '"${rc.replaceAll('\\', '/')}"',
        '-i',
      ], environment: studioShellEnvironment);
    case ShellKind.cmd:
      // flutter_pty passes the environment one byte per character too, so
      // the prompt's box characters are set by a UTF-8 script, not PROMPT.
      final macros = _writeScript(
        scriptDirectory,
        'studio-cmd-macros.txt',
        cmdMacros,
      );
      final init = _writeScript(
        scriptDirectory,
        'studio-cmd-init.cmd',
        cmdInit,
      );
      if (macros == null || init == null) return null;
      return ShellLaunch(profile.executable, [
        '/K',
        '"$init"',
      ], environment: studioShellEnvironment);
    case ShellKind.other:
      return null;
  }
}

/// `-EncodedCommand` text: UTF-16LE, base64.
String encodePowerShell(String script) {
  final units = script.codeUnits;
  final bytes = ByteData(units.length * 2);
  for (var i = 0; i < units.length; i++) {
    bytes.setUint16(i * 2, units[i], Endian.little);
  }
  return base64Encode(bytes.buffer.asUint8List());
}

/// Writes [content] to [directory]/[name] and returns its path; `null` when
/// it cannot, or when the path is not plain ASCII (flutter_pty passes the
/// command line one byte per character).
String? _writeScript(String directory, String name, String content) {
  final path = p.join(directory, name);
  if (path.codeUnits.any((c) => c > 0x7E) || path.contains('"')) return null;
  try {
    Directory(directory).createSync(recursive: true);
    final file = File(path);
    var text = content.replaceAll('\r\n', '\n');
    // Batch files want CRLF; bash wants LF.
    if (name.endsWith('.cmd')) text = text.replaceAll('\n', '\r\n');
    final bytes = utf8.encode(text);
    if (!file.existsSync() || file.readAsStringSync() != utf8.decode(bytes)) {
      file.writeAsBytesSync(bytes);
    }
    return path;
  } on FileSystemException {
    return null;
  }
}

/// PowerShell 5.1 and 7: two-line prompt (folder, git branch, last result
/// and time), OSC 133 command markers, typing colours, history suggestions
/// (PSReadLine 2.1+), Tab menu and short aliases.
const powershellIntegration = r'''
# XEasy Studio terminal setup. Only in Studio's terminal; your profile is untouched.
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
try { Import-Module PSReadLine -ErrorAction Stop } catch {}
$global:__xs = @{
  Esc = [string][char]27; Bel = [string][char]7; Start = $null; Last = $null
  Git = (Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}

function global:__xs_Time([double]$ms) {
  if ($ms -lt 1000) { return ('{0}ms' -f [int]$ms) }
  if ($ms -lt 60000) { return ('{0:0.0}s' -f ($ms / 1000)) }
  $s = [int]($ms / 1000)
  return ('{0}m {1:00}s' -f [int][Math]::Floor($s / 60), ($s % 60))
}

function global:__xs_Branch {
  $loc = Get-Location
  if ($loc.Provider.Name -ne 'FileSystem') { return $null }
  $dir = $loc.ProviderPath; $head = $null
  while ($dir) {
    $git = Join-Path $dir '.git'
    if (Test-Path -LiteralPath $git -PathType Container) { $head = Join-Path $git 'HEAD'; break }
    if (Test-Path -LiteralPath $git -PathType Leaf) {
      $line = Get-Content -LiteralPath $git -TotalCount 1
      if ($line -match '^gitdir:\s*(.+)$') {
        $g = $Matches[1]
        if (-not [IO.Path]::IsPathRooted($g)) { $g = Join-Path $dir $g }
        $head = Join-Path $g 'HEAD'
      }
      break
    }
    $parent = Split-Path -Parent $dir
    if (-not $parent -or $parent -eq $dir) { break }
    $dir = $parent
  }
  if (-not $head -or -not (Test-Path -LiteralPath $head)) { return $null }
  $ref = Get-Content -LiteralPath $head -TotalCount 1
  if ($ref -match '^ref:\s*refs/heads/(.+)$') { $name = $Matches[1] }
  elseif ($ref) { $name = $ref.Substring(0, [Math]::Min(7, $ref.Length)) }
  else { return $null }
  if ($global:__xs.Git) {
    $changed = & $global:__xs.Git --no-optional-locks status --porcelain -uno 2>$null | Select-Object -First 1
    if ($changed) { $name += '*' }
  }
  return $name
}

function global:prompt {
  $ok = $?
  $code = $global:LASTEXITCODE
  $x = $global:__xs; $e = $x.Esc; $b = $x.Bel
  $out = ''
  if ($x.Start) {
    $ms = ([DateTime]::UtcNow - $x.Start).TotalMilliseconds
    if ($ok) { $exit = 0 }
    elseif ($code -is [int] -and $code -ne 0) { $exit = $code }
    else { $exit = 1 }
    $x.Start = $null
    $x.Last = @{ Exit = $exit; Ms = $ms }
    $out += "$e]133;D;$exit$b"
  }
  $out += "$e]133;A$b"
  $path = (Get-Location).ProviderPath
  $folder = Split-Path -Leaf $path
  if (-not $folder) { $folder = $path }
  $parts = @("$e[1;32m$folder$e[0m")
  try { $branch = __xs_Branch } catch { $branch = $null }
  if ($branch) { $parts += "$e[36m$([char]0x2387) $branch$e[0m" }
  $arrow = "$e[32m"
  if ($x.Last) {
    $t = __xs_Time $x.Last.Ms
    if ($x.Last.Exit -eq 0) { $parts += "$e[32m$([char]0x2713) $t$e[0m" }
    else {
      $parts += "$e[31m$([char]0x2717) exit $($x.Last.Exit)$e[0m $e[90m$t$e[0m"
      $arrow = "$e[31m"
    }
  }
  $sep = " $e[90m$([char]0x2502)$e[0m "
  $top = "$e[90m$([char]0x256D)$([char]0x2500)$e[0m "
  $bottom = "$e[90m$([char]0x2570)$([char]0x2500)$arrow$([char]0x276F)$e[0m "
  $out += $top + ($parts -join $sep) + "`n" + $bottom + "$e]133;B$b"
  $global:LASTEXITCODE = $code
  return $out
}

if (Get-Command PSConsoleHostReadLine -ErrorAction SilentlyContinue) {
  $global:__xs.ReadLine = $function:PSConsoleHostReadLine
  function global:PSConsoleHostReadLine {
    $line = & $global:__xs.ReadLine
    if ($line -and $line.Trim().Length -gt 0) {
      $global:__xs.Start = [DateTime]::UtcNow
      [Console]::Write("$($global:__xs.Esc)]133;C$($global:__xs.Bel)")
    }
    return $line
  }
}

if (Get-Module PSReadLine) {
  $e = $global:__xs.Esc
  try { Set-PSReadLineOption -ExtraPromptLineCount 1 } catch {}
  $colours = @{
    Command = "$e[92m"; Parameter = "$e[36m"; String = "$e[33m"; Operator = "$e[90m"
    Variable = "$e[96m"; Number = "$e[95m"; Comment = "$e[90m"; Keyword = "$e[94m"
    Type = "$e[34m"; Member = "$e[37m"; Default = "$e[37m"
  }
  foreach ($k in $colours.Keys) {
    try { Set-PSReadLineOption -Colors @{ $k = $colours[$k] } } catch {}
  }
  $v = (Get-Module PSReadLine).Version
  if ($v -ge [version]'2.1.0') {
    try { Set-PSReadLineOption -PredictionSource History } catch {}
    try { Set-PSReadLineOption -Colors @{ InlinePrediction = "$e[90m" } } catch {}
  }
  if ($v -ge [version]'2.2.0') {
    try { Set-PSReadLineOption -PredictionViewStyle InlineView } catch {}
  }
  try { Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete } catch {}
  Remove-Variable e, colours, k, v -ErrorAction SilentlyContinue
}

$__xsAliases = @{
  fpg = { flutter pub get @args }
  fr = { flutter run @args }
  xc = { xcross @args }
  ll = { Get-ChildItem @args }
  '..' = { Set-Location .. }
}
foreach ($n in $__xsAliases.Keys) {
  if (-not (Get-Command $n -ErrorAction SilentlyContinue)) {
    Set-Item -Path "function:global:$n" -Value $__xsAliases[$n]
  }
}
Remove-Variable __xsAliases, n -ErrorAction SilentlyContinue
''';

/// Git Bash and Linux bash: the login files a `--login` shell reads, then
/// the same prompt and markers as PowerShell, history-prefix search on
/// Up/Down (bash has no inline suggestions) and the aliases.
const bashIntegration = r'''
# XEasy Studio terminal setup. Only in Studio's terminal; your files are untouched.
[ -f /etc/profile ] && . /etc/profile
if [ -f ~/.bash_profile ]; then . ~/.bash_profile
elif [ -f ~/.bash_login ]; then . ~/.bash_login
elif [ -f ~/.profile ]; then . ~/.profile
fi

__xs_now() {
  if [ -n "$EPOCHREALTIME" ]; then
    local t=${EPOCHREALTIME/[.,]/}
    echo $(( 10#$t / 1000 ))
  else
    echo $(( SECONDS * 1000 ))
  fi
}

__xs_time() {
  local ms=$1
  if (( ms < 1000 )); then printf '%dms' "$ms"
  elif (( ms < 60000 )); then printf '%d.%ds' $(( ms / 1000 )) $(( ms % 1000 / 100 ))
  else printf '%dm %02ds' $(( ms / 60000 )) $(( ms / 1000 % 60 ))
  fi
}

__xs_branch() {
  local d=$PWD head= ref
  while [ -n "$d" ]; do
    if [ -d "$d/.git" ]; then head="$d/.git/HEAD"; break; fi
    if [ -f "$d/.git" ]; then
      read -r ref < "$d/.git"; ref=${ref#gitdir: }
      case $ref in /*|[A-Za-z]:*) ;; *) ref="$d/$ref" ;; esac
      head="$ref/HEAD"; break
    fi
    [ "$d" = / ] && break
    d=${d%/*}; [ -z "$d" ] && d=/
  done
  [ -n "$head" ] && [ -f "$head" ] || return
  read -r ref < "$head"
  case $ref in
    "ref: refs/heads/"*) ref=${ref#ref: refs/heads/} ;;
    *) ref=${ref:0:7} ;;
  esac
  if command -v git >/dev/null 2>&1 &&
     git --no-optional-locks status --porcelain -uno 2>/dev/null | read -r _; then
    ref+='*'
  fi
  printf '%s' "$ref"
}

__xs_start=; __xs_armed=; __xs_last_exit=; __xs_last_ms=
__xs_preexec() {
  [ -z "$__xs_armed" ] && return
  __xs_armed=
  [ "$BASH_COMMAND" = "__xs_prompt" ] && return
  __xs_start=$(__xs_now)
  printf '\e]133;C\a'
}

__xs_prompt() {
  local code=$? out='' seg='' arrow='\[\e[32m\]'
  if [ -n "$__xs_start" ]; then
    __xs_last_ms=$(( $(__xs_now) - __xs_start ))
    __xs_last_exit=$code
    __xs_start=
    out+="\[\e]133;D;$code\a\]"
  fi
  out+='\[\e]133;A\a\]'
  local branch; branch=$(__xs_branch)
  [ -n "$branch" ] && seg+=" \[\e[90m\]│\[\e[0m\] \[\e[36m\]⎇ $branch\[\e[0m\]"
  if [ -n "$__xs_last_exit" ]; then
    local t; t=$(__xs_time "$__xs_last_ms")
    if [ "$__xs_last_exit" = 0 ]; then
      seg+=" \[\e[90m\]│\[\e[0m\] \[\e[32m\]✓ $t\[\e[0m\]"
    else
      seg+=" \[\e[90m\]│\[\e[0m\] \[\e[31m\]✗ exit $__xs_last_exit\[\e[0m\] \[\e[90m\]$t\[\e[0m\]"
      arrow='\[\e[31m\]'
    fi
  fi
  PS1="$out\[\e[90m\]╭─\[\e[0m\] \[\e[1;32m\]\W\[\e[0m\]$seg\n\[\e[90m\]╰─$arrow❯\[\e[0m\] \[\e]133;B\a\]"
  __xs_armed=1
}

PROMPT_COMMAND="__xs_prompt${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
trap '__xs_preexec' DEBUG

bind 'set colored-stats on' 2>/dev/null
bind 'set colored-completion-prefix on' 2>/dev/null
bind 'set show-all-if-ambiguous on' 2>/dev/null
bind '"\e[A": history-search-backward' 2>/dev/null
bind '"\e[B": history-search-forward' 2>/dev/null

type fpg >/dev/null 2>&1 || alias fpg='flutter pub get'
type fr >/dev/null 2>&1 || alias fr='flutter run'
type xc >/dev/null 2>&1 || alias xc='xcross'
type ll >/dev/null 2>&1 || alias ll='ls -la --color=auto'
type .. >/dev/null 2>&1 || alias ..='cd ..'
''';

/// Command Prompt cannot report when a command starts or how it ended, so
/// it gets the two-line prompt (full path) and the aliases only. Each line
/// starts with `@`: `echo off` would also hide the interactive prompt.
/// `chcp 65001` first, so the rest of the file is read as UTF-8.
const cmdInit = '''
@chcp 65001 >nul
@doskey /macrofile="%~dp0studio-cmd-macros.txt"
@prompt \$E[90m╭─\$E[0m \$E[1;32m\$P\$E[0m\$_\$E[90m╰─\$E[32m❯\$E[0m\$S
''';

const cmdMacros = r'''
fpg=flutter pub get $*
fr=flutter run $*
xc=xcross $*
ll=dir $*
..=cd ..
''';
